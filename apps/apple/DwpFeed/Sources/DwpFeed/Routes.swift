import Foundation

/// Routes (dwp #160): corridors between a left and a right edge (as seen
/// going start to finish) that the apps guide riders to stay inside (#163).
/// Publish makes runs/routes.json (db/route_geom.py routes_json, which
/// has the same guide and picks_up for tests: testcases/route-guide.json).
/// Fetched like the site's other files, so the last copy works offline.
/// Keep in step with the Android RouteGuide.kt.
public struct Routes: Codable, Sendable, Equatable {
    public struct Spot: Codable, Sendable, Equatable {
        public var lat: Double
        public var lon: Double
        /// Meters around it.
        public var r: Double
        public var name: String?

        public init(lat: Double, lon: Double, r: Double, name: String? = nil) {
            self.lat = lat
            self.lon = lon
            self.r = r
            self.name = name
        }
    }

    public struct Route: Codable, Sendable, Equatable, Identifiable {
        public var route: String
        public var name: String
        public var start: Spot
        public var finish: Spot
        public var warn_m: Double
        public var pickup_m: Double
        /// [lat, lon] from start to finish.
        public var center: [[Double]]
        public var left: [[Double]]
        public var right: [[Double]]

        public var id: String { route }

        public init(route: String, name: String, start: Spot, finish: Spot, warn_m: Double = 100,
                    pickup_m: Double = 2000, center: [[Double]], left: [[Double]], right: [[Double]]) {
            self.route = route
            self.name = name
            self.start = start
            self.finish = finish
            self.warn_m = warn_m
            self.pickup_m = pickup_m
            self.center = center
            self.left = left
            self.right = right
        }
    }

    public var v: Int
    public var routes: [Route]

    public init(routes: [Route]) {
        self.v = 1
        self.routes = routes
    }

    public static let path = "routes.json"

    public static func decode(_ data: Data) -> Routes? {
        try? JSONDecoder().decode(Routes.self, from: data)
    }

    public static func cached(_ files: SiteFiles = SiteFiles()) -> Routes? {
        let r = files.cached(path).flatMap { decode($0.data) }
        if let r { known.set(r) }
        return r
    }

    /// The last copy read or fetched, kept in memory for the start screen's
    /// destinations (no disk read while drawing); nil before any.
    public static var last: Routes? { known.get() }

    final class Known: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Routes?
        func get() -> Routes? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ r: Routes) { lock.lock(); value = r; lock.unlock() }
    }

    static let known = Known()

    /// The cached copy, refreshed from the CDN when it's over a day old.
    public static func load(_ files: SiteFiles = SiteFiles(), maxAge: TimeInterval = 86400) async -> Routes? {
        let old = files.cached(path)
        if let old, Date().timeIntervalSince(old.fetched) < maxAge, let r = decode(old.data) {
            known.set(r)
            return r
        }
        if let new = await files.refresh(path), let r = decode(new.data) {
            known.set(r)
            return r
        }
        let r = old.flatMap { decode($0.data) }
        if let r { known.set(r) }
        return r
    }
}

/// Where a fix is on a route (RouteGuide.guide).
public struct Guidance: Sendable, Equatable {
    public enum State: String, Sendable { case on, near, off }
    public enum Side: String, Sendable { case left, right }

    public var state: State
    /// The edge nearest, or the one crossed when off.
    public var side: Side
    /// Meters to that edge; past it when off.
    public var edgeMeters: Double
    /// Across the corridor: left edge -1, right edge 1, beyond them when off.
    public var pos: Double
    /// 0...1 along the centerline.
    public var along: Double
    /// Bearing (degrees true) toward the corridor's middle, a little ahead.
    public var back: Double

    public init(state: State, side: Side, edgeMeters: Double, pos: Double, along: Double, back: Double) {
        self.state = state
        self.side = side
        self.edgeMeters = edgeMeters
        self.pos = pos
        self.along = along
        self.back = back
    }
}

public enum RouteGuide {
    static let mPerDeg = 111195.0
    /// Heading this near the finish's bearing picks a route up.
    public static let headingDeg = 60.0
    public static let defaultWarn = 100.0
    public static let defaultPickup = 2000.0

    struct Frame {
        let lat0: Double, lon0: Double, k: Double
        init(_ lat: Double, _ lon: Double) {
            lat0 = lat
            lon0 = lon
            k = cos(lat * .pi / 180)
        }
        func xy(_ lat: Double, _ lon: Double) -> (Double, Double) {
            ((lon - lon0) * RouteGuide.mPerDeg * k, (lat - lat0) * RouteGuide.mPerDeg)
        }
    }

    public static func distance(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let k = cos((a.0 + b.0) / 2 * .pi / 180)
        let dy = (a.0 - b.0) * mPerDeg, dx = (a.1 - b.1) * mPerDeg * k
        return (dx * dx + dy * dy).squareRoot()
    }

    /// (s along, d to the left, segment) of p on line, s running on past
    /// the ends along the end segments, as route_geom.project.
    static func project(_ line: [(Double, Double)], _ p: (Double, Double)) -> (s: Double, d: Double, i: Int) {
        var best: (gap: Double, s: Double, d: Double, i: Int)?
        var cum = 0.0
        let n = line.count
        for i in 0..<(n - 1) {
            let a = line[i], b = line[i + 1]
            let dx = b.0 - a.0, dy = b.1 - a.1
            let l = (dx * dx + dy * dy).squareRoot()
            if l == 0 { continue }
            var t = ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / (l * l)
            if i > 0 { t = max(t, 0) }
            if i < n - 2 { t = min(t, 1) }
            let qx = a.0 + t * dx, qy = a.1 + t * dy
            let gap = ((p.0 - qx) * (p.0 - qx) + (p.1 - qy) * (p.1 - qy)).squareRoot()
            let side = (dx * (p.1 - a.1) - dy * (p.0 - a.0)) / l
            if best == nil || gap < best!.gap { best = (gap, cum + t * l, side, i) }
            cum += l
        }
        guard let best else { return (0, 0, 0) }
        return (best.s, best.d, best.i)
    }

    /// What to tell a rider at (lat, lon) on route: as route_geom.guide.
    public static func guide(_ route: Routes.Route, lat: Double, lon: Double, warn: Double? = nil) -> Guidance? {
        guard route.center.count >= 2, route.left.count >= 2, route.right.count >= 2 else { return nil }
        let w = warn ?? route.warn_m
        let f = Frame(lat, lon)
        func pts(_ l: [[Double]]) -> [(Double, Double)] { l.map { f.xy($0[0], $0[1]) } }
        let center = pts(route.center), left = pts(route.left), right = pts(route.right)
        let me = (0.0, 0.0)
        let (s, d, i) = project(center, me)
        var total = 0.0
        for j in 0..<(center.count - 1) {
            let a = center[j], b = center[j + 1]
            total += ((b.0 - a.0) * (b.0 - a.0) + (b.1 - a.1) * (b.1 - a.1)).squareRoot()
        }
        let dl = project(left, me).d   // > 0: outside, left
        let dr = project(right, me).d  // < 0: outside, right
        let wl = d - dl, wr = d - dr
        let mid = (wl + wr) / 2
        let half = max(1, (wl - wr) / 2)
        let pos = -(d - mid) / half
        var state = Guidance.State.off
        var side = Guidance.Side.left
        var edge = dl
        if dl > 0 {
            // past the left edge: as set
        } else if dr < 0 {
            side = .right
            edge = -dr
        } else {
            if -dl <= dr {
                edge = -dl
            } else {
                side = .right
                edge = dr
            }
            state = edge <= w ? .near : .on
        }
        let a = center[min(i, center.count - 2)], b = center[min(i + 1, center.count - 1)]
        var tx = b.0 - a.0, ty = b.1 - a.1
        let tl = max((tx * tx + ty * ty).squareRoot(), 1e-9)
        tx /= tl
        ty /= tl
        let nx = -ty, ny = tx
        let ahead = max(50, abs(d - mid))
        let gx = tx * ahead + nx * (mid - d), gy = ty * ahead + ny * (mid - d)
        var back = atan2(gx, gy) * 180 / .pi
        if back < 0 { back += 360 }
        return Guidance(state: state, side: side, edgeMeters: edge, pos: pos,
                        along: total > 0 ? max(0, min(1, s / total)) : 0, back: back)
    }

    /// Whether a run at (lat, lon) going course (degrees true; nil when
    /// not moving) takes route up: as route_geom.picks_up.
    public static func picksUp(_ route: Routes.Route, lat: Double, lon: Double, course: Double?) -> Bool {
        let reach = route.pickup_m + route.start.r
        if distance((lat, lon), (route.start.lat, route.start.lon)) > reach { return false }
        guard let course else { return true }
        let f = Frame(lat, lon)
        let (x, y) = f.xy(route.finish.lat, route.finish.lon)
        var to = atan2(x, y) * 180 / .pi
        if to < 0 { to += 360 }
        var diff = (course - to + 180).truncatingRemainder(dividingBy: 360)
        if diff < 0 { diff += 360 }
        return abs(diff - 180) <= headingDeg
    }
}

/// Follows a run along whichever route it picks up (#163) and says when to
/// tell the rider something. The watch and phone recorders feed it every
/// fix; it never stops anything.
public struct RouteTracker: Sendable {
    /// The last course over ground: the fix's own, else from the fix before (#163).
    public private(set) var course: Double?
    public enum Cue: Equatable, Sendable {
        /// Picked up a route (one tap).
        case picked(String)
        /// Came within warn of an edge.
        case warn(Guidance.Side)
        /// Went past an edge, and again every `repeatOff` while still off.
        case off(Guidance.Side)
        /// Off, but closing on the course well enough to be back in about
        /// this many seconds: keep going, no need to turn (Dustin 2026-12-23).
        /// Again every `repeatReturning` while it holds.
        case returning(Double)
        /// Back between the edges, clear of the warning.
        case back
        /// Reached the finish.
        case finished(String)
    }

    /// Fixes rougher than this say nothing.
    public static let maxAccuracy = 25.0
    /// Off course: cue again this often.
    public static let repeatOff = 10.0
    /// No two cues closer than this (Dustin: "It should not alert more than
    /// once every ten seconds"). A cue held back is said once the gap is up,
    /// as fits the state then.
    public var quiet = 10.0
    /// Back to On only this far clear of the warning distance, so riding
    /// along it doesn't buzz every few seconds.
    public static let clear = 20.0
    /// Beyond this from the corridor the run has left the route: it's dropped.
    public static let leave = 5000.0
    /// Slower than this (m/s) the course says nothing about where they're going.
    public static let moving = 1.5
    /// Off course and closing on it at least this fast (m/s), and at least
    /// this share of their speed (about 15° toward it), counts as making
    /// progress: a shallower line is too slow and they're told to turn.
    public static let closingMin = 0.3
    public static let closingShare = 0.25
    /// Making progress, but more than this many seconds out: turn.
    public static let returningMax = 600.0
    /// Making progress: say so again this often.
    public static let repeatReturning = 60.0
    /// How fast it closes is measured over this many seconds (at least
    /// `closingSpan` of them).
    public static let closingOver = 10.0
    public static let closingSpan = 4.0
    /// Once making progress, it holds until closing drops below this share
    /// of the bar, so a wobble doesn't flip Keep going and Turn back and forth.
    public static let closingHold = 0.5

    public private(set) var route: Routes.Route?
    public private(set) var guidance: Guidance?
    /// When the run last came back on route: the screen shows Back on
    /// route for a few seconds after.
    public private(set) var backAt: Double?
    private var offCueAt: Double?
    private var said: (t: Double, cue: Cue)?
    private var owed = false
    /// Off course: the distance past the edge crossed over the last
    /// `closingOver` seconds, for how fast the run closes on it. Over a
    /// window, not fix to fix: simulated and real fixes come unevenly.
    private var pastLog: [(t: Double, past: Double, side: Guidance.Side)] = []
    private var returning = false
    /// Off course but making progress: about how many seconds until back on.
    public private(set) var backIn: Double?
    private var done: Set<String> = []
    /// The last fix taken, for a speed and course when a fix has none
    /// (simulated locations; some devices now and then).
    private var prev: (t: Double, lat: Double, lon: Double)?

    public init() {}

    /// Follow this route from now on (picked by hand).
    public mutating func pick(_ r: Routes.Route) {
        route = r
        guidance = nil
        offCueAt = nil
        done.remove(r.route)
    }

    public mutating func drop() {
        if let r = route { done.insert(r.route) }
        route = nil
        guidance = nil
        offCueAt = nil
    }

    /// Takes a fix; what to tell the rider, if anything.
    public mutating func take(t: Double, lat: Double, lon: Double, accuracy: Double?, speed: Double?,
                              course: Double?, routes: Routes?) -> Cue? {
        let cue = decide(t: t, lat: lat, lon: lon, accuracy: accuracy, speed: speed, course: course, routes: routes)
        switch cue {
        case .picked?, .finished?:
            said = (t, cue!)
            owed = false
            return cue
        default: break
        }
        if let s = said, t - s.t < quiet {
            if cue != nil { owed = true }
            return nil
        }
        var out = cue
        if out == nil, owed, let now = stateCue(), now != said?.cue { out = now }
        owed = false
        if let out { said = (t, out) }
        return out
    }

    /// The cue that fits where the rider is now, for one held back.
    private func stateCue() -> Cue? {
        guard route != nil, let g = guidance else { return nil }
        switch g.state {
        case .near:
            switch said?.cue {
            case .off?, .returning?: return nil   // coming back in
            default: return .warn(g.side)
            }
        case .on: return .back
        case .off: return backIn.map { .returning($0) } ?? .off(g.side)
        }
    }

    private mutating func decide(t: Double, lat: Double, lon: Double, accuracy: Double?, speed: Double?,
                                 course: Double?, routes: Routes?) -> Cue? {
        if let a = accuracy, a > Self.maxAccuracy { return nil }
        var speed = speed, course = course
        if let p = prev, t > p.t, t - p.t <= 30, speed == nil || course == nil {
            let m = RouteGuide.distance((p.lat, p.lon), (lat, lon))
            if speed == nil { speed = m / (t - p.t) }
            if course == nil, m >= 5 { course = Geo.bearing(p.lat, p.lon, lat, lon) }
        }
        prev = (t, lat, lon)
        if let course { self.course = course }
        guard let r = route else {
            guard let routes, let s = speed, s >= Self.moving, let c = course else { return nil }
            guard let r = routes.routes.first(where: {
                !done.contains($0.route) && RouteGuide.picksUp($0, lat: lat, lon: lon, course: c)
            }) else { return nil }
            pick(r)
            guidance = RouteGuide.guide(r, lat: lat, lon: lon)
            return .picked(r.name)
        }
        if RouteGuide.distance((lat, lon), (r.finish.lat, r.finish.lon)) <= r.finish.r {
            drop()
            return .finished(r.name)
        }
        guard var g = RouteGuide.guide(r, lat: lat, lon: lon) else { return nil }
        if g.state == .off, g.edgeMeters > Self.leave {
            drop()
            return nil
        }
        let was = guidance?.state
        if g.state == .on, was == .near || was == .off, g.edgeMeters < r.warn_m + Self.clear {
            g.state = .near
        }
        guidance = g
        track(g, t: t, speed: speed)
        switch (was, g.state) {
        case (_, .off):
            if let eta = backIn {
                if !returning || t - (offCueAt ?? 0) >= Self.repeatReturning {
                    offCueAt = t
                    returning = true
                    return .returning(eta)
                }
            } else if was != .off || returning || t - (offCueAt ?? 0) >= Self.repeatOff {
                offCueAt = t
                returning = false
                return .off(g.side)
            }
        case (.on?, .near), (nil, .near):
            return .warn(g.side)
        case (.near?, .on), (.off?, .on):
            backAt = t
            return .back
        case (.off?, .near):
            // Coming back in: already headed the right way, so no warning.
            offCueAt = nil
        default: break
        }
        return nil
    }

    /// Off course: how fast the run closes on the edge, and whether that's
    /// progress enough to keep going (backIn) rather than turn.
    private mutating func track(_ g: Guidance, t: Double, speed: Double?) {
        guard g.state == .off else {
            pastLog = []
            backIn = nil
            returning = false
            return
        }
        if pastLog.last.map({ $0.side != g.side || t <= $0.t || t - $0.t > 30 }) == true { pastLog = [] }
        pastLog.append((t, g.edgeMeters, g.side))
        pastLog.removeAll { t - $0.t > Self.closingOver }
        guard let first = pastLog.first, t - first.t >= Self.closingSpan else {
            if !returning { backIn = nil }
            return
        }
        let c = (first.past - g.edgeMeters) / (t - first.t)
        let bar = max(Self.closingMin, Self.closingShare * (speed ?? 0)) * (returning ? Self.closingHold : 1)
        let limit = Self.returningMax * (returning ? 1.5 : 1)
        if c >= bar, g.edgeMeters / c <= limit {
            backIn = g.edgeMeters / c
        } else {
            backIn = nil
        }
    }
}

/// The route as a run field and the guidance screens show it.
public struct RouteNow: Sendable, Equatable {
    public var name: String
    public var guidance: Guidance?
    /// When the run last came back on route (Back on course shows a few seconds).
    public var backAt: Double?
    /// Off course but making progress: about how many seconds until back on.
    public var backIn: Double?
    /// The run's course over ground (degrees true) when moving: arrows turn
    /// by it, else by the compass.
    public var course: Double?

    public init(name: String, guidance: Guidance?, backAt: Double? = nil, course: Double? = nil, backIn: Double? = nil) {
        self.backIn = backIn
        self.name = name
        self.guidance = guidance
        self.backAt = backAt
        self.course = course
    }

    /// Degrees to turn an arrow pointing the way back (0: straight ahead).
    /// With no course or heading to turn it by, it leans the way to steer:
    /// a bearing drawn north-up reads as a turn, the wrong one half the time.
    public func turn(heading: Double?) -> Double? {
        guard let g = guidance else { return nil }
        if g.state == .off, backIn != nil { return 0 }  // keep going: straight ahead
        guard let by = course ?? heading else {
            let lean: Double = g.state == .off ? 90 : 45
            return steer == .right ? lean : 360 - lean
        }
        return Radar.turn(g.back, heading: by)
    }

    /// The way to steer: away from the nearest edge, back across the one crossed.
    public var steer: Guidance.Side? {
        guidance.map { $0.side == .left ? .right : .left }
    }

    /// What the guidance screen says in big letters: "Veer right", "Turn right".
    public var headline: String {
        guard let g = guidance, g.state != .on, let s = steer else { return "Back on course" }
        if g.state == .off, backIn != nil { return "Keep going" }
        return (g.state == .off ? "Turn " : "Veer ") + s.rawValue
    }

    /// How long Back on course stays on screen.
    public static let backShows = 3.0

    /// What the full-screen guidance shows at t: near, off, or just back.
    public func screen(at t: Double) -> Guidance.State? {
        if let g = guidance, g.state != .on { return g.state }
        if let b = backAt, t - b < Self.backShows { return .on }
        return nil
    }

    /// The short line shown: "Veer right · 80 m" (to the edge), "Turn right · 140 m out".
    public var words: String {
        guard let g = guidance else { return name }
        let (v, u) = Geo.distance(g.edgeMeters)
        switch g.state {
        case .on: return "On course"
        case .near: return "\(headline) · \(v) \(u)"
        case .off: return backIn.map { "Keep going · back in \(Self.minutes($0))" } ?? "\(headline) · \(v) \(u) out"
        }
    }

    /// Hawaiian place names the voices say badly, spelled the way they
    /// should sound (Dustin 2026-12-23: Pailolo came out poorly).
    public static let sayAs: [(String, String)] = [
        ("Pailolo", "Pie-lo-lo"), ("Kaunakakai", "Cow-na-ka-kai"), ("Honolua", "Ho-no-loo-ah"),
        ("Kīhei", "Kee-hay"), ("Kihei", "Kee-hay"), ("Maliko", "Mah-lee-ko"), ("Hoʻokipa", "Ho-oh-kee-pa"),
    ]

    /// "2 min" ("2 minutes" said aloud), "under a minute".
    public static func minutes(_ seconds: Double, long: Bool = false) -> String {
        if seconds < 60 { return long ? "under a minute" : "<1 min" }
        let m = Int((seconds / 60).rounded())
        return long ? "\(m) minute\(m == 1 ? "" : "s")" : "\(m) min"
    }

    /// Words to hand a voice: the names in `sayAs` respelled.
    public static func forVoice(_ words: String) -> String {
        sayAs.reduce(words) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .caseInsensitive) }
    }

    /// What to say aloud for a cue (the phone, #163).
    public static func spoken(_ cue: RouteTracker.Cue, _ g: Guidance?) -> String {
        switch cue {
        case .picked(let n): return "Guiding on \(n)"
        case .finished(let n): return "\(n) finished"
        case .back: return "Back on course"
        case .returning(let eta): return "Keep going, back on course in \(minutes(eta, long: true))"
        case .warn(let s):
            let m = g.map { Int(($0.edgeMeters / 10).rounded() * 10) } ?? 0
            return "Approaching edge, \(m) meters, veer \(s == .left ? "right" : "left")"
        case .off(let s):
            return "Off course, turn \(s == .left ? "right" : "left")"
        }
    }
}
