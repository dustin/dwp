import CoreLocation
import DwpFeed
import SwiftUI

/// Riders nearby during a run (mockup "Nearby riders during a run", Dustin
/// 2026-12-05), for the radar page and the Near field. Nothing is fetched
/// unless one of them wants it:
///
/// - The run page on screen has the radar or a Near field, with the screen
///   awake (RunView calls `show`).
/// - During a Live run there are no requests of its own: LiveSender's batch
///   (every 10 s anyway) asks for `near` and the reply carries everyone
///   live within 10 km (live/app_live.py).
/// - Without Live, it reads GET /public/live every 15 s, only while the radar
///   or Near field is on screen.
/// - Wrist down, or the run over: nothing.
///
/// Trusting an escort (#164, RunScreen.trustedEscorts) makes every Live
/// batch ask too, for its hints (HintTracker); without Live, hints come
/// only while the radar or a Near field is on screen.
@MainActor
final class Nearby: NSObject, ObservableObject {
    static let shared = Nearby()
    static let every: Duration = .seconds(15)

    @Published private(set) var board = OutBoard()
    /// Which way the device faces (degrees from true north), while showing.
    @Published private(set) var heading: Double?
    /// When riders nearby last came in.
    @Published private(set) var at: Date?
    /// The last try to hear about them failed.
    @Published private(set) var failing = false

    private var showing = false
    private var running = false
    private let compass = CLLocationManager()
    private var loop: Task<Void, Never>?

    override init() {
        super.init()
        compass.delegate = self
        compass.headingFilter = 5
    }

    /// A trusted escort's message to cue now (#164, #171): when it comes,
    /// then every 15 s while it shows, or every 5 s saying to look while it
    /// waits for an acknowledgement (HintNow.reminder). The recorder taps and says it.
    var hinted: ((HintNow) -> Void)?
    /// An escort's place to cue now on the guidance page (#160, PlaceGuide.cue): the recorder taps and says it.
    var placed: ((PlaceGuide) -> Void)?
    /// The escorts' places on the guidance page, as of the last second (HintTracker.guide).
    private(set) var place: PlaceGuide?
    private var hints = HintTracker()
    private var ticking: Task<Void, Never>?

    /// A run started: start over.
    func begin() {
        running = true
        hints = HintTracker()
        place = nil
        #if DEBUG
        fake = FakeEscort()
        #endif
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
        board = OutBoard()
        at = nil
        failing = false
    }

    /// The run ended: nothing more.
    func end() {
        running = false
        ticking?.cancel()
        ticking = nil
        place = nil
        show(false)
        board = OutBoard()
        at = nil
    }

    /// Whether the radar or a Near field is on screen with the screen awake.
    func show(_ on: Bool) {
        guard on != showing else { return }
        showing = on
        steer()
        loop?.cancel()
        loop = nil
        guard on else { return }
        if viaLive {
            LiveSender.shared.nudge()  // ask now, not at the next tick
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if let self, !self.viaLive { await self.poll() }
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    private var pointing = false

    /// Whether a Land or Beach field is on screen with the screen awake:
    /// their arrows want the compass too when standing still, but nothing
    /// asks about riders for them (#119).
    func point(_ on: Bool) {
        guard on != pointing else { return }
        pointing = on
        steer()
    }

    private func steer() {
        if showing || pointing, CLLocationManager.headingAvailable() { compass.startUpdatingHeading() } else { compass.stopUpdatingHeading() }
    }

    /// The run sends live, so its batches can carry the question.
    private var viaLive: Bool {
        guard let rec = Recorder.shared.record, rec.header.live, LiveSender.shared.refused == nil else { return false }
        #if os(iOS)
        if Pairing.watchLive { return false }  // the phone isn't sending
        #endif
        return true
    }

    /// For LiveSender's next batch: ask for riders nearby (`near`), or nil.
    var ask: Double? {
        running && (showing || !trusted.isEmpty) ? board.after : nil
    }

    /// Escorts whose hints show (#164).
    var trusted: [String] {
        #if os(watchOS)
        WatchPrefs.shared.trusted
        #else
        let s = RunScreenStore.shared.screen
        return Trust.effective(s.trustedEscorts, crewRiders: LiveAlerts.shared.crewRiders, crews: s.trustCrews)
        #endif
    }

    /// A batch's reply (or a poll) brought riders nearby.
    func took(_ feed: LiveFeed) {
        board.take(feed)
        at = Date()
        failing = false
        guard running, let es = feed.escorts else { return }
        let now = Date().timeIntervalSince1970
        hints.take(es, me: WhosOut.me, trusted: trusted, now: now)
        // each message received is pinned on the run, like an Action button press
        for a in hints.arrived {
            Recorder.shared.pinMessage("\(a.hint.symbol) \(a.from): \(a.hint.title)", at: now)
        }
        tick()
    }

    /// Cue what's due (each second while running).
    private func tick() {
        guard running else { return }
        let now = Date()
        let f = Recorder.shared.lastFix.flatMap { now.timeIntervalSince1970 - $0.t < 30 ? $0 : nil }
        #if DEBUG
        takeFake(now.timeIntervalSince1970)
        #endif
        if let n = hints.due(t: now.timeIntervalSince1970, lat: f?.lat, lon: f?.lon, accuracy: f?.acc) {
            hinted?(n)
            objectWillChange.send()
        }
        let p = hints.guide(t: now.timeIntervalSince1970, lat: f?.lat, lon: f?.lon, course: Recorder.shared.course, accuracy: f?.acc)
        if p != place {
            place = p
            objectWillChange.send()
        }
        if let s = hints.say { placed?(s) }
    }

    #if DEBUG
    /// Debug builds' Fake escort (FakeEscort): hints put straight into the tracker, never sent anywhere.
    private(set) var fake = FakeEscort()

    /// Add a fake escort's hint, placed from where the run is now and the way it's going.
    func fakeAdd(_ p: FakeEscort.Pick) {
        guard running, let f = Recorder.shared.lastFix else { return }
        let now = Date().timeIntervalSince1970
        fake.add(p, t: now, lat: f.lat, lon: f.lon, course: Recorder.shared.course ?? f.crs ?? heading)
        tick()
    }

    private func takeFake(_ now: Double) {
        let me = WhosOut.me ?? "rider"
        guard let e = fake.escort(t: now, me: me) else { return }
        hints.take([e], me: me, trusted: [FakeEscort.name], now: now)
        for a in hints.arrived {
            Recorder.shared.pinMessage("\(a.hint.symbol) \(a.from): \(a.hint.title)", at: now)
        }
        hints.told(fake.ids)  // nothing about them goes to dwp-api
    }
    #endif

    /// Acknowledged messages the escort hasn't been told of yet (LiveSender sends them).
    var acks: [String] { hints.acks }

    /// Messages taken to show that the escort hasn't been told of yet (#171 receipts).
    var got: [String] { hints.got }

    /// A batch told the escort of these.
    func told(_ ids: [String]) {
        hints.told(ids)
    }

    /// The hint to show now from where the run is (#164).
    func hint(now: Date) -> HintNow? {
        let f = Recorder.shared.lastFix.flatMap { now.timeIntervalSince1970 - $0.t < 30 ? $0 : nil }
        return hints.now(t: now.timeIntervalSince1970, lat: f?.lat, lon: f?.lon, accuracy: f?.acc)
    }

    /// Put the hint showing away (a tap, the crown): acknowledged when it asked to be.
    func dismissHint(_ id: String) {
        hints.dismiss(id)
        objectWillChange.send()
        if !hints.acks.isEmpty { LiveSender.shared.nudge() }  // tell the escort now, not at the next tick
    }

    private var moving = false

    /// Which way is up on the radar and for the Near arrow: the run's GPS
    /// course while moving (fix under 5 s old), else the compass (Radar.up).
    func up(now: Date) -> Double? {
        let f = Recorder.shared.lastFix.flatMap { now.timeIntervalSince1970 - $0.t < 5 ? $0 : nil }
        let u = Radar.up(speed: f?.spd, course: f?.crs, compass: heading, moving: moving)
        moving = u.moving
        return u.up
    }

    /// A batch that asked didn't get through.
    func missed() { failing = true }

    func rows(now: Date) -> [OutRow] {
        board.rows(from: WhosOut.shared.position, now: now.timeIntervalSince1970, me: WhosOut.me)
    }

    /// Escorts nearby (#68), for the radar.
    func escortRows(now: Date) -> [EscortRow] {
        board.escortRows(from: WhosOut.shared.position, now: now.timeIntervalSince1970)
            .filter { $0.age < Radar.goneAfter }
    }

    private func poll() async {
        var comps = URLComponents(url: WhosOut.api, resolvingAgainstBaseURL: false)!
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
        took(feed)
    }
}

extension Nearby: CLLocationManagerDelegate {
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

extension RunNow {
    /// Riders nearby and the compass, from Nearby.
    @MainActor
    func with(nearby: Nearby, now date: Date) -> RunNow {
        var n = self
        n.nearby = nearby.rows(now: date)
        n.escorts = nearby.escortRows(now: date)
        n.heading = nearby.up(now: date)
        n.nearbyAt = nearby.at
        n.nearbyFailing = nearby.failing
        n.hint = nearby.hint(now: date)
        return n
    }
}

/// The radar: you in the middle, each rider nearby where they are as you
/// look (turned by the compass), rings scaled to the nearest three. Old
/// positions dim, then go hollow with their age; riders past the outer
/// ring sit on it with their distance. Escorts (#68) show as their icon
/// (a boat), placed the same way, but don't set the rings.
struct RadarView: View {
    let now: RunNow
    /// Bigger type on the phone.
    var big = false

    var body: some View {
        let riders = Radar.riders(now.nearby)
        let outer = Radar.outer(riders)
        VStack(spacing: big ? 8 : 2) {
            GeometryReader { g in
                let s = min(g.size.width, g.size.height)
                let r = s / 2 - (big ? 14 : 8)
                let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
                ZStack {
                    Circle().stroke(Color.white.opacity(0.25), lineWidth: 1).frame(width: r * 2, height: r * 2)
                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 1).frame(width: r, height: r)
                    Text(Radar.label(outer)).font(.system(size: big ? 12 : 9)).foregroundStyle(.secondary)
                        .position(x: c.x + r * 0.72, y: c.y - r * 0.72)
                    Text(Radar.label(Radar.inner(outer))).font(.system(size: big ? 12 : 9)).foregroundStyle(.secondary)
                        .position(x: c.x + r * 0.36 + 10, y: c.y - r * 0.36)
                    // North: the N rides the ring to where north is as you look (the
                    // dots are turned the same way); at the top only without a compass.
                    let north = Radar.turn(0, heading: now.heading) * .pi / 180
                    let nr = r + (big ? 10 : 7)
                    Text("N").font(.system(size: big ? 13 : 10, weight: .bold)).foregroundStyle(.red)
                        .position(x: c.x + nr * sin(north), y: c.y - nr * cos(north))
                    // You, facing up the screen: up is straight ahead.
                    Arrow().fill(Color.white).frame(width: big ? 18 : 12, height: big ? 22 : 15)
                        .position(c)
                    ForEach(now.escorts) { e in
                        if let m = e.meters, let b = e.bearing {
                            let d = Radar.dot(meters: m, bearing: b, heading: now.heading, outer: outer)
                            VStack(spacing: 0) {
                                Text(e.escort.icon).font(.system(size: big ? 22 : 15))
                                if d.edge {
                                    let (v, u) = Geo.distance(m)
                                    Text("\(v) \(u)").font(.system(size: big ? 11 : 8)).foregroundStyle(.secondary).fixedSize()
                                }
                            }
                            .opacity(e.age > Radar.hollowAfter ? 0.5 : 1)
                            .accessibilityLabel("\(e.escort.title), \(Geo.distance(m).0) \(Geo.distance(m).1)")
                            .position(x: c.x + d.x * r, y: c.y + d.y * r)
                        }
                    }
                    // Pins dropped this run (#216), like escorts: placed, not setting the rings.
                    ForEach(now.pins) { p in
                        if let m = p.meters, let b = p.bearing {
                            let d = Radar.dot(meters: m, bearing: b, heading: now.heading, outer: outer)
                            VStack(spacing: 0) {
                                Text("📍").font(.system(size: big ? 18 : 12))
                                if d.edge || p.id == now.pins.last?.id {
                                    let (v, u) = Geo.distance(m)
                                    Text(d.edge ? "\(v) \(u)" : "\(p.n)").font(.system(size: big ? 11 : 8))
                                        .foregroundStyle(.secondary).fixedSize()
                                }
                            }
                            .accessibilityLabel("Pin \(p.n), \(Geo.distance(m).0) \(Geo.distance(m).1)")
                            .position(x: c.x + d.x * r, y: c.y + d.y * r)
                        }
                    }
                    ForEach(Array(riders.reversed())) { row in
                        if let m = row.meters, let b = row.bearing {
                            let d = Radar.dot(meters: m, bearing: b, heading: now.heading, outer: outer)
                            RadarDot(row: row, edge: d.edge, big: big)
                                .position(x: c.x + d.x * r, y: c.y + d.y * r)
                        }
                    }
                }
            }
            Text(footer).font(.system(size: big ? 16 : 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(now.nearbyFailing ? .yellow : .white)
        }
    }

    private var footer: String {
        let riders = Radar.riders(now.nearby)
        if now.nearbyFailing, let at = now.nearbyAt {
            return "Can't update · \(OutText.age(now.now.timeIntervalSince(at)))"
        }
        guard let r = riders.first, let m = r.meters else {
            return now.nearbyAt == nil ? (now.nearbyFailing ? "Can't update" : "Looking…") : "Nobody near"
        }
        let (v, u) = Geo.distance(m)
        return "\(r.rider) \(v) \(u) · \(OutText.age(r.age))"
    }
}

private struct RadarDot: View {
    let row: OutRow
    let edge: Bool
    let big: Bool

    var body: some View {
        let color = row.needsHelp ? Color.red : RiderColor.of(row.rider)
        let size: CGFloat = big ? 26 : 18
        let hollow = row.age > Radar.hollowAfter
        VStack(spacing: 0) {
            ZStack {
                if hollow {
                    Circle().stroke(color, lineWidth: 2)
                } else {
                    Circle().fill(color)
                }
                Text(String(row.rider.prefix(1)).uppercased())
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundStyle(hollow ? color : .white)
            }
            .frame(width: size, height: size)
            if edge, let m = row.meters {
                let (v, u) = Geo.distance(m)
                Text("\(v) \(u)").font(.system(size: big ? 11 : 8)).foregroundStyle(.secondary).fixedSize()
            } else if hollow {
                Text(OutText.age(row.age)).font(.system(size: big ? 11 : 8)).foregroundStyle(color).fixedSize()
            }
        }
        .opacity(row.age > Radar.dimAfter && !hollow ? 0.6 : 1)
        .accessibilityLabel("\(row.rider), \(row.meters.map { Geo.distance($0) }.map { "\($0.0) \($0.1)" } ?? "")")
    }
}
