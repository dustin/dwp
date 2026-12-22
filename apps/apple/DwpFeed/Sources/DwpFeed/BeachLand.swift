import Foundation

/// The land at each beach (#141), for asking a rider who has come ashore
/// whether to stop recording. Publish makes runs/beach-land.json from the
/// beaches and the detailed coastline (db/beach_land.py, which has the same
/// classify for tests): per beach a box, and the coast edges near it with
/// the land on their left. Fetched like the site's other files (SiteFiles),
/// so the last copy works offline. Keep in step with the Android BeachLand.kt.
public struct BeachLand: Codable, Sendable, Equatable {
    public struct Beach: Codable, Sendable, Equatable {
        public var name: String
        /// south, west, north, east
        public var box: [Double]
        /// lat1, lon1, lat2, lon2 per edge, land on the left.
        public var edges: [Double]

        public init(name: String, box: [Double], edges: [Double]) {
            self.name = name
            self.box = box
            self.edges = edges
        }

        func holds(_ lat: Double, _ lon: Double) -> Bool {
            box.count == 4 && box[0] <= lat && lat <= box[2] && box[1] <= lon && lon <= box[3]
        }
    }

    public var v: Int
    public var beaches: [Beach]

    public init(beaches: [Beach]) {
        self.v = 1
        self.beaches = beaches
    }

    public static let path = "beach-land.json"
    /// Within this of the coast it's neither land nor water: a fix on the
    /// sand, or GPS wobble.
    public static let shore = 25.0
    static let mPerDeg = 111195.0

    public enum Place: Equatable, Sendable {
        /// More than `shore` up on land at this beach.
        case land(String)
        /// More than `shore` out on the water at this beach.
        case water(String)
        /// At the water's edge at this beach.
        case shore(String)
        /// Not at any beach: out on a run, or somewhere else.
        case away
    }

    /// Where a point is: the nearest coast edge of the beaches whose box
    /// holds it says how far from the shore, and its side says which.
    public func place(lat: Double, lon: Double) -> Place {
        var best: (d: Double, facing: Double, left: Bool, name: String)?
        let k = cos(lat * .pi / 180)
        for b in beaches where b.holds(lat, lon) {
            let e = b.edges
            var found = false
            var i = 0
            while i + 3 < e.count {
                let ax = (e[i + 1] - lon) * k, ay = e[i] - lat
                let bx = (e[i + 3] - lon) * k, by = e[i + 2] - lat
                i += 4
                let dx = bx - ax, dy = by - ay
                let l = dx * dx + dy * dy
                let t = l == 0 ? 0 : max(0, min(1, -(ax * dx + ay * dy) / l))
                let px = ax + t * dx, py = ay + t * dy
                let d = (px * px + py * py).squareRoot() * Self.mPerDeg
                let cross = dx * -ay - dy * -ax
                // Of edges equally near (a shared corner), the one facing the point most.
                let facing = l == 0 ? 0 : abs(cross) / l.squareRoot()
                let dr = (d * 1000).rounded() / 1000
                if best == nil || dr < best!.d || (dr == best!.d && facing > best!.facing) {
                    best = (dr, facing, cross > 0, b.name)
                }
                found = true
            }
            if !found, best == nil { best = (.infinity, 0, false, b.name) }
        }
        guard let best else { return .away }
        if best.d <= Self.shore { return .shore(best.name) }
        return best.left ? .land(best.name) : .water(best.name)
    }

    public static func decode(_ data: Data) -> BeachLand? {
        try? JSONDecoder().decode(BeachLand.self, from: data)
    }

    /// The last copy fetched, if any (nothing to ask about without one).
    public static func cached(_ files: SiteFiles = SiteFiles()) -> BeachLand? {
        files.cached(path).flatMap { decode($0.data) }
    }

    /// The cached copy, refreshed from the CDN when it's over a day old.
    public static func load(_ files: SiteFiles = SiteFiles(), maxAge: TimeInterval = 86400) async -> BeachLand? {
        let old = files.cached(path)
        if let old, Date().timeIntervalSince(old.fetched) < maxAge { return decode(old.data) }
        if let new = await files.refresh(path), let l = decode(new.data) { return l }
        return old.flatMap { decode($0.data) }
    }
}

/// When to ask "Landed at Ka'a. Stop recording?" during a run (#141): once
/// the run has been out on the water, and the rider has then been up on
/// land at a beach for `wait` seconds. Asks once; it can ask again only
/// after the run is back on the water, so "Keep going" (walking over a
/// point, a break on the beach) needs nothing else. It never stops a run.
public struct LandAsk: Sendable, Equatable {
    /// On land this long before asking.
    public static let wait = 60.0
    /// Out of every beach's box this long counts as out on the water too
    /// (a run that started somewhere not in the beaches list).
    public static let awayArms = 300.0
    /// Fixes rougher than this say nothing.
    public static let maxAccuracy = 25.0

    public private(set) var armed = false
    private var awaySince: Double?
    private var landSince: Double?

    public init() {}

    /// Takes a fix's place; the beach to ask about, once, when it's time.
    public mutating func take(t: Double, accuracy: Double?, place: BeachLand.Place) -> String? {
        if let a = accuracy, a > Self.maxAccuracy { return nil }
        switch place {
        case .water:
            armed = true
            awaySince = nil
            landSince = nil
        case .away:
            landSince = nil
            if !armed {
                let s = awaySince ?? t
                awaySince = s
                if t - s >= Self.awayArms { armed = true }
            }
        case .shore:
            landSince = nil
            awaySince = nil
        case .land(let beach):
            awaySince = nil
            guard armed else { return nil }
            let s = landSince ?? t
            landSince = s
            if t - s >= Self.wait {
                armed = false
                landSince = nil
                return beach
            }
        }
        return nil
    }
}
