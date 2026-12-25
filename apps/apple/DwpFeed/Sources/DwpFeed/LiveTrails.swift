import Foundation

// The phone's live map (Phone/LiveMap.swift), like downwind.pro/live.html
// (web/lib/components/live-map.js): every rider live now with their whole
// trail, kept up to date from GET /public/live polls. This part is the data:
// merging polls, the trail's line pieces and a rider's numbers. Keep it in
// step with live-map.js.

public struct LiveTrails: Codable, Sendable {
    public var riders: [String: Trail] = [:]
    /// Escorts live now (#68) by session: a short tail each, no numbers.
    public var escorts: [String: EscortTrail] = [:]
    /// The newest point seen: the next small poll's `after`.
    public var after: Double = 0
    /// Server time of the last poll.
    public var asOf: Double?

    /// A longer gap in a trail is left as a gap.
    public static let gap = 60.0
    /// No point for this long: "no signal".
    public static let quiet = 60.0

    public init() {}

    public struct Trail: Codable, Sendable, Identifiable {
        public var rider: String
        public var session: String
        public var spot: String?
        public var started: Double?
        public var ended: Double?
        /// A replay of a run that started then (nil: a real run).
        public var replayOf: Double?
        public var isReplay: Bool
        /// Their latest quick message from the run.
        public var message: LiveMessage?
        /// "live", "ended" or "quiet" (#59).
        public var state: String?
        public var foil: String?
        /// Their map emoji (MapEmoji).
        public var emoji: String?
        /// Where they're going as this phone sees it: the rider's own, or
        /// this phone's private pick (`picked`, #136, DestinationOverride.swift).
        public var destination: Destination?
        public var eta: LiveFeed.Eta?
        /// The rider's own destination and the feed's ETA for it.
        public var ridersDestination: Destination?
        public var ridersEta: LiveFeed.Eta?
        /// true: `destination` is this phone's pick, not the rider's.
        public var picked: Bool?
        /// Their guidance on the route they picked, while live (#170).
        public var route: LiveRoute?
        /// Off the route they picked: flagged on the map.
        public var offCourse: Bool { state == "live" && route?.state == "off" }
        /// Oldest first, one per t.
        public var points: [OutRider.Pt] = []

        public var id: String { rider }

        /// The trail as line pieces (each at least two points), broken where
        /// the device had no fix for `LiveTrails.gap`.
        public var lines: [[OutRider.Pt]] {
            var out: [[OutRider.Pt]] = []
            var cur: [OutRider.Pt] = []
            for p in points {
                if let l = cur.last, p.t - l.t > LiveTrails.gap {
                    if cur.count > 1 { out.append(cur) }
                    cur = []
                }
                cur.append(p)
            }
            if cur.count > 1 { out.append(cur) }
            return out
        }

        /// A point's speed (m/s): the GPS speed it came with, else from
        /// positions over the ~3 s before it.
        func speed(at i: Int) -> Double? {
            if let s = points[i].spd { return s }
            var j = i
            while j > 0 && points[i].t - points[j].t < 3 { j -= 1 }
            let dt = points[i].t - points[j].t
            guard dt >= 2, dt <= 15 else { return nil }
            var d = 0.0
            for k in (j + 1)...i { d += Geo.meters(points[k - 1].lat, points[k - 1].lon, points[k].lat, points[k].lon) }
            return d / dt
        }

        /// Speed (m/s) through the run so far, averaged over `step` seconds:
        /// the live run page's chart. GPS jumps (over 60 m/s) are left out.
        public func speedSeries(step: Double = 10) -> [(t: Double, v: Double)] {
            guard let first = points.first else { return [] }
            var out: [(t: Double, v: Double)] = []
            var bucket = -1.0, sum = 0.0, n = 0
            for i in points.indices {
                guard let v = speed(at: i), v <= 60 else { continue }
                let b = ((points[i].t - first.t) / step).rounded(.down)
                if b != bucket {
                    if n > 0 { out.append((first.t + bucket * step, sum / Double(n))) }
                    bucket = b; sum = 0; n = 0
                }
                sum += v; n += 1
            }
            if n > 0 { out.append((first.t + bucket * step, sum / Double(n))) }
            return out
        }

        /// Ended or gone quiet (#59).
        public var finished: Bool { (state ?? (ended != nil ? "ended" : "live")) != "live" }

        /// "→ Kanahā · 3.2 km · 25 min" while live with a destination (#62).
        /// "→ Ka'a (your guess) · …" when it's this phone's pick (#136).
        public var heading: String? {
            guard !finished else { return nil }
            let d = picked == true ? destination.map { Destination(name: $0.name + " (your guess)", lat: $0.lat, lon: $0.lon) } : destination
            return LiveFeed.Eta.text(d, eta)
        }

        /// Where along the coast: "passing Ka'a, toward Kanaha", "1.2 km SW
        /// of Ka'a"; finished: "Landed at Kanaha", "Last seen 2 km N of Ka'a"
        /// (Beach.describe and .finished, like the Out now list).
        public func place(speed: Double?, beaches: [Beach] = Beach.all) -> String? {
            guard let b = points.last else { return nil }
            if finished {
                return beaches.isEmpty ? nil : Beach.finished(lat: b.lat, lon: b.lon, quiet: state == "quiet", beaches: beaches)
            }
            let moving = (speed ?? 0) >= 1
            var course: Double?
            if moving, let a = points.last(where: { b.t - $0.t >= 8 }) ?? points.first,
               Geo.meters(a.lat, a.lon, b.lat, b.lon) > 15 {
                course = Geo.bearing(a.lat, a.lon, b.lat, b.lon)
            }
            let p = Beach.describe(lat: b.lat, lon: b.lon, course: course, moving: moving, beaches: beaches)
            guard !p.here.isEmpty else { return nil }
            return ([p.here] + [p.toward.map { "toward \($0)" }].compactMap { $0 })
                .joined(separator: ", ")
        }

        public func stats(now: Double) -> Stats? {
            guard let last = points.last, let first = points.first else { return nil }
            var meters = 0.0
            for i in points.indices.dropFirst() {
                meters += Geo.meters(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            }
            var speed: Double?
            var i = points.count - 1
            while i >= 0 && points[i].t >= last.t - 10 {
                if let v = self.speed(at: i) { speed = v; break }
                i -= 1
            }
            var max5: Double?
            i = points.count - 1
            while i >= 0 && points[i].t >= last.t - 300 {
                // Over 60 m/s is a GPS jump, not a rider.
                if let v = self.speed(at: i), v <= 60 { max5 = max(max5 ?? 0, v) }
                i -= 1
            }
            let hr = points.last { $0.hr != nil && $0.t >= last.t - 30 }?.hr
            return Stats(last: last, age: now - last.t, speed: speed, max5: max5, hr: hr, meters: meters,
                         seconds: last.t - first.t)
        }
    }

    /// m/s for speeds.
    public struct Stats: Sendable, Equatable {
        public var last: OutRider.Pt
        public var age: Double
        public var speed: Double?
        public var max5: Double?
        public var hr: Int?
        public var meters: Double
        public var seconds: Double
    }

    /// Merge a poll. A full poll (after=0) also drops riders no longer in
    /// it; a rider's new session starts a new trail. Follow it with
    /// `apply` for this phone's own destination picks (#136).
    public mutating func take(_ feed: LiveFeed, full: Bool) {
        asOf = feed.now
        var seen = Set<String>()
        for s in feed.riders {
            seen.insert(s.rider)
            var t = riders[s.rider]
            if t?.session != s.session {
                t = Trail(rider: s.rider, session: s.session, isReplay: false)
            }
            guard var t else { continue }
            t.spot = s.spot
            t.started = s.started ?? t.started
            t.ended = s.ended
            t.isReplay = s.replay != nil
            t.replayOf = s.replay?.started
            t.message = s.message
            t.state = s.state ?? (s.ended != nil ? "ended" : "live")
            t.foil = s.foil
            t.emoji = s.emoji
            t.destination = s.destination
            t.eta = s.eta
            t.ridersDestination = s.destination
            t.ridersEta = s.eta
            t.picked = nil
            t.route = s.route
            var byT = Dictionary(t.points.map { ($0.t, $0) }, uniquingKeysWith: { a, _ in a })
            for p in s.points where p.count >= 3 {
                guard let pt = p[0], let lat = p[1], let lon = p[2] else { continue }
                byT[pt] = .init(t: pt, lat: lat, lon: lon, spd: p.count > 3 ? p[3] : nil,
                                hr: p.count > 4 ? p[4].map { Int($0) } : nil)
                after = max(after, pt)
            }
            t.points = byT.values.sorted { $0.t < $1.t }
            riders[s.rider] = t
        }
        if full { riders = riders.filter { seen.contains($0.key) } }
        if let es = feed.escorts {
            // Every poll lists every live escort: gone from it, gone here.
            var next: [String: EscortTrail] = [:]
            for e in es {
                var t = escorts[e.session] ?? EscortTrail(escort: e.trimmed)
                t.escort = e.trimmed
                var byT = Dictionary(t.points.map { ($0.t, $0) }, uniquingKeysWith: { a, _ in a })
                for p in e.pts { byT[p.t] = p; after = max(after, p.t) }
                let newest = byT.keys.max() ?? 0
                t.points = byT.values.filter { newest - $0.t <= EscortTrail.tail }.sorted { $0.t < $1.t }
                if !t.points.isEmpty { next[e.session] = t }
            }
            escorts = next
        }
    }

    /// Riders with points, anyone asking for help first, then by name.
    public var shown: [Trail] {
        riders.values.filter { !$0.points.isEmpty }.sorted {
            // Help first, finished runs last (#59).
            ($0.message?.urgent == true ? 0 : $0.finished ? 2 : 1, $0.rider)
                < ($1.message?.urgent == true ? 0 : $1.finished ? 2 : 1, $1.rider)
        }
    }
}
