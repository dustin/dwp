import Foundation

// Riders nearby during a run (mockup "Nearby riders during a run",
// Dustin 2026-12-05): the radar page and the Near field. Turned by the
// device's compass, so a rider on the right of the screen is to your right
// as you look. Everyone live nearby counts, guests too.

public enum Radar {
    /// Ring distances to pick from (metres): the outer ring is the smallest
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

    /// The outer ring for these riders (metres).
    public static func outer(_ rows: [OutRow]) -> Double {
        let near = rows.compactMap(\.meters).sorted().prefix(3)
        guard let far = near.last else { return rings[1] }
        return rings.first { $0 >= far } ?? rings.last!
    }

    /// The inner ring: half the outer.
    public static func inner(_ outer: Double) -> Double { outer / 2 }

    /// Degrees to turn something at `bearing` (from north) on a screen that
    /// faces `heading`: 0 straight up, 90 to the right. North-up without a
    /// compass.
    public static func turn(_ bearing: Double, heading: Double?) -> Double {
        let d = (bearing - (heading ?? 0)).truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// Where a rider sits on a radar of radius 1 centred on (0, 0), y down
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

/// What the Near complication shows, written by the app while a run hears
/// about riders nearby and read by the complication (it never fetches).
public struct NearSnapshot: Codable, Sendable, Equatable {
    public var rider: String?
    public var meters: Double?
    /// From you to them, degrees from north (a complication can't follow
    /// the compass, so it says NNE).
    public var bearing: Double?
    /// When their position is from (epoch seconds).
    public var t: Double?
    /// How many others are out nearby.
    public var more: Int
    /// When this was written (epoch seconds).
    public var at: Double
    /// A run is going: without one the complication shows a dash.
    public var running: Bool

    public init(rider: String?, meters: Double?, bearing: Double?, t: Double?, more: Int, at: Double, running: Bool) {
        self.rider = rider
        self.meters = meters
        self.bearing = bearing
        self.t = t
        self.more = more
        self.at = at
        self.running = running
    }

    public static func of(_ rows: [OutRow], now: Double, running: Bool) -> NearSnapshot {
        let rs = Radar.riders(rows)
        let r = rs.first
        return NearSnapshot(rider: r?.rider, meters: r?.meters, bearing: r?.bearing, t: r.map { now - $0.age },
                            more: max(0, rs.count - 1), at: now, running: running)
    }

    /// Worth showing at `now`: a run going and a rider heard from within
    /// Radar.goneAfter.
    public func shown(now: Double) -> Bool {
        running && rider != nil && now - (t ?? 0) <= Radar.goneAfter
    }

    /// The shared file the app writes and the complication reads.
    public static let group = "group.pro.downwind.app"
    public static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("near.json")
    }

    public static func load() -> NearSnapshot? {
        guard let f = file, let d = try? Data(contentsOf: f) else { return nil }
        return try? JSONDecoder().decode(NearSnapshot.self, from: d)
    }

    public func save() {
        guard let f = Self.file, let d = try? JSONEncoder().encode(self) else { return }
        try? d.write(to: f, options: .atomic)
    }
}
