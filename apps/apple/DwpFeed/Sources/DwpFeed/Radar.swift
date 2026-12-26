import Foundation

// Riders nearby during a run (mockup "Nearby riders during a run",
// Dustin 2026-12-05): the radar page and the Near field. Turned by the
// device's compass, so a rider on the right of the screen is to your right
// as you look. Everyone live nearby counts, guests too.

public enum Radar {
    /// Ring distances to pick from (meters): the outer ring is the smallest
    /// that holds the nearest three.
    public static let rings: [Double] = [250, 500, 1000, 2000, 5000, 10_000]
    /// A position older than this draws dim; older than hollowAfter, hollow
    /// with its age; older than goneAfter, not at all.
    public static let dimAfter: Double = 60
    public static let hollowAfter: Double = 120
    public static let goneAfter: Double = 15 * 60

    /// Who goes on the radar and in the Near field: live and fresh enough,
    /// or asking for help (however old), with a known distance; nearest
    /// first, anyone asking for help first of all.
    public static func riders(_ rows: [OutRow]) -> [OutRow] {
        rows.filter { r in
            r.meters != nil && (r.needsHelp || (!r.ended && r.age <= goneAfter))
        }
        .sorted { a, b in
            if a.needsHelp != b.needsHelp { return a.needsHelp }
            return (a.meters ?? .infinity) < (b.meters ?? .infinity)
        }
    }

    /// The outer ring for these riders (meters).
    public static func outer(_ rows: [OutRow]) -> Double {
        let near = rows.compactMap(\.meters).sorted().prefix(3)
        guard let far = near.last else { return rings[1] }
        return rings.first { $0 >= far } ?? rings.last!
    }

    /// The inner ring: half the outer.
    public static func inner(_ outer: Double) -> Double { outer / 2 }

    /// Moving faster than this (m/s, about 6 km/h), up is the way you're
    /// going; slower than stopAt (about 4 km/h), the compass again (Dustin
    /// 2026-12-11: the watch's top points along the forearm, not where you
    /// look, so at speed the GPS course is the better "ahead").
    public static let moveAt = 1.7
    public static let stopAt = 1.1

    /// Which way is up on the radar: the GPS course while moving, else the
    /// compass. `moving` is the last answer's, so it doesn't flicker
    /// between the two around one speed.
    public static func up(speed: Double?, course: Double?, compass: Double?, moving: Bool) -> (up: Double?, moving: Bool) {
        let s = speed ?? 0
        let now = course != nil && (moving ? s >= stopAt : s >= moveAt)
        return (now ? course : compass, now)
    }

    /// Degrees to turn something at `bearing` (from north) on a screen that
    /// faces `heading`: 0 straight up, 90 to the right. North-up without a
    /// compass.
    public static func turn(_ bearing: Double, heading: Double?) -> Double {
        let d = (bearing - (heading ?? 0)).truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// Where a rider sits on a radar of radius 1 centered on (0, 0), y down
    /// as on screen; `edge` when they're past the outer ring (drawn on it).
    public struct Dot: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var edge: Bool
    }

    public static func dot(meters: Double, bearing: Double, heading: Double?, outer: Double) -> Dot {
        let a = turn(bearing, heading: heading) * .pi / 180
        let r = min(1, meters / outer)
        return Dot(x: r * sin(a), y: -r * cos(a), edge: meters > outer)
    }

    /// "250 m", "1 km", "10 km" for a ring's label.
    public static func label(_ m: Double) -> String {
        m < 1000 ? "\(Int(m)) m" : "\(Int(m / 1000)) km"
    }
}

/// A pin dropped this run (the Action button) where the track was then,
/// for the radar and the Last pin field (dwp #216). `n` counts pins from 1.
public struct DroppedPin: Sendable, Equatable, Identifiable {
    public var n: Int
    public var t: Double
    public var lat: Double
    public var lon: Double
    /// From the last fix; nil before one.
    public var meters: Double?
    public var bearing: Double?
    public var id: Int { n }

    public init(n: Int, t: Double, lat: Double, lon: Double, meters: Double? = nil, bearing: Double? = nil) {
        self.n = n
        self.t = t
        self.lat = lat
        self.lon = lon
        self.meters = meters
        self.bearing = bearing
    }

    /// Pins over this far (seconds) from any fix aren't placed.
    public static let within: Double = 60

    /// The pressed pins (not escort messages, which have names) at the fix
    /// nearest each in time, as the GPX places them, with how far and which
    /// way from the last fix. `fixes` in time order.
    public static func placed(_ pins: [Pin], fixes: [Fix]) -> [DroppedPin] {
        guard let here = fixes.last else { return [] }
        var out: [DroppedPin] = []
        for p in pins where p.name == nil {
            // The first fix at or after the pin, then the nearer of it and the one before.
            var lo = 0, hi = fixes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if fixes[mid].t < p.t { lo = mid + 1 } else { hi = mid }
            }
            let near = [lo - 1, lo].filter { fixes.indices.contains($0) }
                .min { abs(fixes[$0].t - p.t) < abs(fixes[$1].t - p.t) }!
            let f = fixes[near]
            guard abs(f.t - p.t) <= within else { continue }
            out.append(DroppedPin(n: out.count + 1, t: p.t, lat: f.lat, lon: f.lon,
                                  meters: Geo.meters(here.lat, here.lon, f.lat, f.lon),
                                  bearing: Geo.bearing(here.lat, here.lon, f.lat, f.lon)))
        }
        return out
    }
}
