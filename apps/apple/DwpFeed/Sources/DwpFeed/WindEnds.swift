import Foundation

/// Which wind station is a run's top (where it starts) and which its end, for
/// the Wind top and Wind end fields. Hard-coded per spot for now: Kīhei runs
/// go from the Kīhei station to Wailea, Maliko runs from Hoʻokipa to Kanaha,
/// and a run going the other way swaps them. Which way: toward the destination
/// when there is one, else from the station the run started nearer. Mirrors
/// apps/android/shared/.../feed/WindEnds.kt.
public enum WindEnds {
    public struct Site: Sendable, Equatable {
        public var site: String
        public var label: String
        public var lat: Double
        public var lon: Double
    }

    /// Each spot's stations in the usual run's order: top, then end.
    public static let sites: [Spot: (Site, Site)] = [
        .kihei: (Site(site: "kihei", label: "Kīhei", lat: 20.785, lon: -156.466),
                 Site(site: "wailea", label: "Wailea", lat: 20.686, lon: -156.443)),
        .maliko: (Site(site: "hookipa", label: "Hoʻokipa", lat: 20.933, lon: -156.357),
                  Site(site: "kanaha", label: "Kanaha", lat: 20.898, lon: -156.437)),
    ]

    /// Top and end for a run at `spot` that started at `start`, heading to `dest`.
    public static func of(_ spot: Spot, start: (Double, Double)?, dest: (Double, Double)?) -> (top: Site, end: Site)? {
        guard let pair = sites[spot] else { return nil }
        let (a, b) = pair
        return reversed(a, b, start: start, dest: dest) ? (b, a) : (a, b)
    }

    /// Going from b's end toward a's. Positions along the a→b line, flat (fine over a few km).
    static func reversed(_ a: Site, _ b: Site, start: (Double, Double)?, dest: (Double, Double)?) -> Bool {
        guard let start else { return false }
        let k = cos(a.lat * .pi / 180)
        let dx = (b.lon - a.lon) * k, dy = b.lat - a.lat
        func along(_ p: (Double, Double)) -> Double {
            ((p.1 - a.lon) * k * dx + (p.0 - a.lat) * dy) / (dx * dx + dy * dy)
        }
        let s = along(start)
        if let dest {
            let d = along(dest)
            if abs(d - s) > 0.1 { return d < s }
        }
        return s > 0.5
    }

    /// Both ends with their readings from the spot's feed; a station not
    /// reporting shows a dash.
    public static func winds(spot: Spot?, feed: SpotFeed?, start: (Double, Double)?,
                             dest: (Double, Double)?) -> (top: WindAt?, end: WindAt?) {
        guard let spot, let ends = of(spot, start: start, dest: dest) else { return (nil, nil) }
        func at(_ s: Site) -> WindAt {
            let st = feed?.stations.first { $0.site == s.site }
            return WindAt(s.label, avg: st?.avg, dir: st?.dir, age: st.map { TimeInterval($0.age) })
        }
        return (at(ends.top), at(ends.end))
    }
}
