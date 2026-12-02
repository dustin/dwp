import CoreLocation
import DwpFeed
import SwiftUI

/// Who's out (mockup: "Who's out on the watch" artifact): polls GET /v1/live
/// every 10 s while its page is on screen, keeps where this watch is and
/// which way it faces, and draws each rider's distance, direction and place.
/// The last poll is kept on disk, so the page opens with something (and its
/// age) at once.
@MainActor
final class WhosOut: NSObject, ObservableObject {
    static let shared = WhosOut()
    static let api = URL(string: "https://api.downwind.pro/v1/live")!

    @Published private(set) var board: OutBoard
    @Published private(set) var here: CLLocation?
    /// Which way the watch faces (degrees from true north), if it has a compass.
    @Published private(set) var heading: Double?
    @Published private(set) var failing = false
    @Published private(set) var polledAt: Date?

    private let location = CLLocationManager()
    private var loop: Task<Void, Never>?
    private let file: URL

    override init() {
        file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whos-out.json")
        board = (try? JSONDecoder().decode(OutBoard.self, from: Data(contentsOf: file))) ?? OutBoard()
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 5
    }

    /// The page came on screen.
    func start() {
        guard loop == nil else { return }
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
        // A cached board older than 30 min is stale; start over.
        if let t = board.asOf, Date().timeIntervalSince1970 - t > 1800 { board = OutBoard() }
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
    }

    private func poll() async {
        var comps = URLComponents(url: Self.api, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "after", value: String(Int(board.after)))]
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
        try? JSONEncoder().encode(board).write(to: file, options: .atomic)
    }

    /// Where this watch is: its own fix, or the recorder's during a run.
    var position: (lat: Double, lon: Double)? {
        if let f = Recorder.shared.lastFix, Date().timeIntervalSince1970 - f.t < 30 { return (f.lat, f.lon) }
        return here.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    func rows(now: Date) -> [OutRow] {
        board.rows(from: position, now: now.timeIntervalSince1970, me: Self.me)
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
            heading = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

// MARK: - Views

/// Everyone out, nearest first.
struct WhosOutPage: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let rows = out.rows(now: tl.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Out now").font(.headline)
                            Spacer()
                            if out.failing { Text("Can't update").font(.caption2).foregroundStyle(.yellow) }
                        }
                        if rows.isEmpty {
                            Text(out.polledAt == nil && out.board.asOf == nil ? "Updating…" : "Nobody's out.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if out.position == nil && !rows.isEmpty {
                            Text("Finding where you are…").font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(rows) { r in
                            NavigationLink(value: r.rider) { OutRowView(row: r, heading: out.heading) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
            .navigationDestination(for: String.self) { RiderView(rider: $0) }
        }
        .onAppear {
            visible = true
            out.start()
        }
        .onDisappear {
            visible = false
            out.stop()
        }
        .onChange(of: phase) { _, p in
            if p == .active, visible { out.start() }
        }
    }
}

private struct OutRowView: View {
    let row: OutRow
    let heading: Double?

    var body: some View {
        HStack(spacing: 8) {
            Pointer(bearing: row.bearing, heading: heading, color: RiderColor.of(row.rider))
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.rider.capitalized).font(.system(size: 15, weight: .bold))
                Text(OutText.line(row)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 2)
            if let m = row.meters {
                let d = Geo.distance(m)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(d.0).font(.system(size: 15, weight: .bold).monospacedDigit())
                    Text(d.1).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
        .opacity(row.ended ? 0.5 : 1)
    }
}

/// One rider, big: which way and how far, where, how fast.
struct RiderView: View {
    @ObservedObject private var out = WhosOut.shared
    let rider: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            if let r = out.rows(now: tl.date).first(where: { $0.rider == rider }) {
                ScrollView {
                    VStack(spacing: 4) {
                        HStack {
                            Text(rider.capitalized).font(.headline)
                            Spacer()
                            Text(OutText.age(r.age) + " ago").font(.caption2)
                                .foregroundStyle(r.age > 60 ? .yellow : .secondary)
                        }
                        Pointer(bearing: r.bearing, heading: out.heading, color: RiderColor.of(rider))
                            .frame(width: 96, height: 96)
                        if let m = r.meters {
                            let d = Geo.distance(m)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(d.0).font(.system(size: 30, weight: .bold).monospacedDigit())
                                Text(d.1).font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Finding where you are…").font(.footnote).foregroundStyle(.secondary)
                        }
                        Text((([r.ended ? "ended, \(r.place)" : r.place] as [String?]) + [r.toward.map { "toward \($0)" }])
                            .compactMap { $0 }.joined(separator: ", "))
                            .font(.footnote).multilineTextAlignment(.center)
                        Text(OutText.facts(r)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("\(rider.capitalized) isn't out any more.").font(.footnote)
            }
        }
    }
}

/// An arrow from here toward the rider, turned by the watch's heading when
/// it has a compass (else north-up, with an N mark).
private struct Pointer: View {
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

private struct Arrow: Shape {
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

    static func of(_ rider: String) -> Color {
        palette[(rider.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1009 }) % palette.count]
    }
}

enum OutText {
    static func age(_ s: Double) -> String {
        let t = Int(s)
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60) min" : "\(t / 3600) h"
    }

    /// "passing Ka'a · 24 km/h", or "ended at Kanaha · 6 min ago".
    static func line(_ r: OutRow) -> String {
        if r.ended { return "ended, \(r.place) · \(age(r.age)) ago" }
        var parts = [r.place]
        if let s = r.speed { parts.append(String(format: "%.0f km/h", s * 3.6)) }
        if r.age > 60 { parts.append("\(age(r.age)) ago") }
        return parts.joined(separator: " · ")
    }

    static func facts(_ r: OutRow) -> String {
        var out: [String] = []
        if let s = r.speed, !r.ended { out.append(String(format: "%.0f km/h", s * 3.6)) }
        if let hr = r.hr { out.append("HR \(hr)") }
        if let m = r.minutesOut { out.append("\(m) min out") }
        return out.joined(separator: " · ")
    }
}
