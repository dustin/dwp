import CoreLocation
import DwpFeed
import SwiftUI

/// Who's out (mockup: "Who's out on the watch" artifact; the phone's is the
/// live map, Phone/LiveMap.swift): polls GET /public/live
/// every 10 s while its page is on screen, keeps where this device is and
/// which way it faces, and draws each rider's distance, direction and place.
/// The last poll is kept on disk, so the page opens with something (and its
/// age) at once.
@MainActor
final class WhosOut: NSObject, ObservableObject {
    static let shared = WhosOut()
    static let api = AppAPI.everyone("live")

    @Published private(set) var board: OutBoard
    @Published private(set) var here: CLLocation?
    /// Which way the watch faces (degrees from true north), if it has a compass.
    @Published private(set) var heading: Double?
    @Published private(set) var failing = false
    @Published private(set) var polledAt: Date?
    /// This device's own guesses of where riders are going (#136), read
    /// off the main thread at start.
    @Published private(set) var picks: [String: DestinationOverride] = [:]
    #if os(iOS)
    /// Whole trails for the phone's live map (Phone/LiveMap.swift). Not on
    /// the watch: it only needs the last minute.
    @Published private(set) var trails = LiveTrails()
    private var polls = 0
    /// Every 2 min the whole trails again, to fill in batches that arrived late.
    static let fullEvery = 12
    /// Counts riders out now for the Live tab's badge (LiveCount). No
    /// polling (Dustin 2026-12-27: the least the app can do): asked when the
    /// app comes to the front, on each tab switch, and when a live
    /// notification arrives; the Live tab's own polls count too.
    private func counted(_ feed: LiveFeed) {
        // A session with no fix yet (only "alive") isn't on the map: not counted.
        LiveCount.shared.set(feed.riders.filter { !$0.finished && $0.replay == nil && $0.last != nil }.count)
    }

    /// Just who's live: GET /public/live with `after` in the future lists the
    /// sessions with no points, a few hundred bytes. Short timeout; a
    /// failure keeps the last count (cleared after 5 min).
    func count() async {
        if loop != nil { return }  // the map's polls count already
        var comps = URLComponents(url: Self.api, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "after", value: String(Int(Date().timeIntervalSince1970) + 86_400))]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = FeedClient.timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let feed = try? JSONDecoder().decode(LiveFeed.self, from: data) else {
            LiveCount.shared.failed()
            return
        }
        counted(feed)
    }


    private var trailsFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("live-trails.json")
    }
    #endif

    /// This device's own pick of where a rider is going on this run (nil:
    /// back to theirs), seen only here (#136). Shown at once. `session`
    /// says which run when the rider shows twice (a replay beside it).
    func pick(_ d: Destination?, for rider: String, session: String? = nil) {
        #if os(iOS)
        let known = trails.riders[rider]?.session
        #else
        let known: String? = nil
        #endif
        guard let session = session ?? known ?? board.riders.first(where: { $0.rider == rider && !$0.isReplay })?.session
        else { return }
        picks = DestinationOverrides.set(d, rider: rider, session: session)
        #if os(iOS)
        trails.applyPicks(picks)
        #endif
    }

    /// A rider's run by row id (rider/session).
    func rider(_ id: String) -> OutRider? {
        board.riders.first { $0.id == id }
    }

    private let location = CLLocationManager()
    private var loop: Task<Void, Never>?
    private let file: URL

    override init() {
        file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whos-out.json")
        board = OutBoard()
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 5
        location.headingFilter = 5  // the arrows don't need finer; each update redraws the page
        // The last poll (and on the phone the last map) from disk, off the
        // main thread: polls fill in from there. Never in the way of a frame.
        let file = file
        #if os(iOS)
        let trailsFile = trailsFile
        #endif
        Task.detached(priority: .userInitiated) { [weak self] in
            let b = try? JSONDecoder().decode(OutBoard.self, from: Data(contentsOf: file))
            let picks = DestinationOverrides.load()
            #if os(iOS)
            let t = try? JSONDecoder().decode(LiveTrails.self, from: Data(contentsOf: trailsFile))
            #endif
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let b, self.board.asOf == nil { self.board = b }
                if self.picks.isEmpty { self.picks = picks }
                #if os(iOS)
                if let t, self.trails.asOf == nil, Date().timeIntervalSince1970 - (t.asOf ?? 0) < 1800 { self.trails = t }
                self.trails.applyPicks(self.picks)
                #endif
            }
        }
    }

    /// The page came on screen.
    func start() {
        guard loop == nil else { return }
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
        // A cached board older than 30 min is stale; start over.
        if let t = board.asOf, Date().timeIntervalSince1970 - t > 1800 { board = OutBoard() }
        #if os(iOS)
        if Date().timeIntervalSince1970 - (trails.asOf ?? 0) > 1800 { trails = LiveTrails() }
        polls = 0  // the first poll back is a full one
        #endif
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// The page went away: no GPS or network for it.
    func stop() {
        loop?.cancel()
        loop = nil
        location.stopUpdatingLocation()
        location.stopUpdatingHeading()
        #if os(iOS)
        try? JSONEncoder().encode(trails).write(to: trailsFile, options: .atomic)
        #endif
    }

    private func poll() async {
        var after = board.after
        #if os(iOS)
        let full = polls % Self.fullEvery == 0
        polls += 1
        if full { after = 0 }
        #endif
        var comps = URLComponents(url: Self.api, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "after", value: String(Int(after)))]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = FeedClient.timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let feed = try? JSONDecoder().decode(LiveFeed.self, from: data) else {
            failing = true
            return
        }
        failing = false
        polledAt = Date()
        board.take(feed)
        #if os(iOS)
        trails.take(feed, full: full)
        trails.applyPicks(picks)
        counted(feed)
        #endif
        let board = board, file = file  // written off the main thread
        Task.detached(priority: .utility) { try? JSONEncoder().encode(board).write(to: file, options: .atomic) }
    }

    /// Where this watch is: its own fix, or the recorder's during a run.
    var position: (lat: Double, lon: Double)? {
        if let f = Recorder.shared.lastFix, Date().timeIntervalSince1970 - f.t < 30 { return (f.lat, f.lon) }
        return here.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    func rows(now: Date) -> [OutRow] {
        board.rows(from: position, now: now.timeIntervalSince1970, me: Self.me, picks: picks)
    }

    /// Escorts out (#68), nearest first.
    func escortRows(now: Date) -> [EscortRow] {
        board.escortRows(from: position, now: now.timeIntervalSince1970)
    }

    /// This device's rider, left out of the list.
    static var me: String? {
        guard let a = Runs.shared.log.account, a.status == "linked" else { return nil }
        return a.name
    }
}

extension WhosOut: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { if let l = locations.last, l.horizontalAccuracy >= 0 { here = l } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        MainActor.assumeIsolated {
            guard h.headingAccuracy >= 0 else { return }
            let new = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
            if let old = heading, abs((new - old + 540).truncatingRemainder(dividingBy: 360) - 180) < 5 { return }
            heading = new
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// An arrow from here toward the rider, turned by the device's heading when
/// it has a compass (else north-up, with an N mark).
struct Pointer: View {
    let bearing: Double?
    let heading: Double?
    let color: Color

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(Color.white.opacity(0.08))
                if let bearing {
                    Arrow().fill(color).frame(width: s * 0.5, height: s * 0.6)
                        .rotationEffect(.degrees(bearing - (heading ?? 0)))
                } else {
                    Circle().fill(color).frame(width: s * 0.3, height: s * 0.3)
                }
                if heading == nil, bearing != nil, s > 60 {
                    Text("N").font(.system(size: 9)).foregroundStyle(.secondary).offset(y: -s / 2 + 8)
                }
            }
            .frame(width: s, height: s)
        }
    }
}

struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.72))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

enum RiderColor {
    /// A color per rider, from the name, so they keep it.
    static let palette: [Color] = [.blue, Color(red: 0.91, green: 0.45, blue: 0.23), .green, .purple, .pink, .teal, .yellow]

    /// The color picked for them (Rider colors), else the one from the name.
    static func of(_ rider: String) -> Color {
        if let h = RiderHue.of(rider, in: UserDefaults.standard.dictionary(forKey: RiderHue.key) as? [String: String]) {
            return color(h)
        }
        return auto(rider)
    }

    /// The color from the name alone.
    static func auto(_ rider: String) -> Color {
        palette[(rider.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1009 }) % palette.count]
    }

    static func color(_ h: RiderHue) -> Color {
        let c = h.rgb
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

enum OutText {
    /// "passing Ka'a, toward Kahului Harbor", or "Landed at Kanaha".
    static func place(_ r: OutRow) -> String {
        guard let t = r.toward, !r.ended else { return replayed(r, r.place) }
        return replayed(r, "\(r.place), toward \(t)")
    }

    /// "Replay of 2026-12-02 14:05" (the original run's start, local time),
    /// or nil for a real run.
    static func replay(_ r: OutRow) -> String? {
        guard let t = r.replayOf else { return nil }
        guard t > 0 else { return "Replay" }
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute],
                                                from: Date(timeIntervalSince1970: t))
        return String(format: "Replay of %04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0)
    }

    private static func replayed(_ r: OutRow, _ s: String) -> String {
        replay(r).map { "\($0) · \(s)" } ?? s
    }

    /// A quick message, its emoji first, with when it was sent: "⏳ Going to be a while · 10:42".
    static func said(_ m: LiveMessage) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: m.t))
        return String(format: "%@ %@ · %02d:%02d", m.symbol, m.text, c.hour ?? 0, c.minute ?? 0)
    }

    static func age(_ s: Double) -> String {
        let t = Int(s)
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60) min" : "\(t / 3600) h"
    }

    /// "passing Ka'a · 24 km/h", or "Landed at Kanaha · 6 min ago".
    static func line(_ r: OutRow) -> String {
        if r.ended { return replayed(r, "\(r.place) · \(age(r.age)) ago") }
        var parts = [replay(r), r.place].compactMap { $0 }
        if let s = r.speed { parts.append(Units.current.speedWhole(s * 3.6)) }
        if r.age > 60 { parts.append("\(age(r.age)) ago") }
        return parts.joined(separator: " · ")
    }

    static func facts(_ r: OutRow) -> String {
        var out: [String] = []
        if let s = r.speed, !r.ended { out.append(Units.current.speedWhole(s * 3.6)) }
        if let hr = r.hr { out.append("HR \(hr)") }
        if let m = r.minutesOut { out.append("\(m) min out") }
        if let f = r.foil { out.append(f) }
        return out.joined(separator: " · ")
    }
}

#if os(iOS)
/// How many riders are out now, for the Live tab's badge: its own object,
/// so the tab view redraws only when the number changes (not on WhosOut's
/// GPS and heading updates). nil until known, or when the last count is
/// over 5 min old and asking again failed.
@MainActor
final class LiveCount: ObservableObject {
    static let shared = LiveCount()
    @Published private(set) var n: Int?
    private var at: Date?

    func set(_ count: Int) {
        if count != n { n = count }
        at = Date()
    }

    func failed() {
        if n != nil, Date().timeIntervalSince(at ?? .distantPast) > 300 { n = nil }
    }
}
#endif
