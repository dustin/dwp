import Foundation

// Escorts (dwp #68): someone not riding, on a support boat say, sharing
// their position from the phone app (live/app_live.py). GET /v1/live and a
// live batch's `near` reply list them apart from riders, under `escorts`.
// Shown with an icon and a short tail: never a rider's colour or numbers.
// For now everyone sees every escort; `for` (the riders they're with) is
// shown, and is there for filtering by crews later. Keep in step with
// web/lib/components/live-map.js.

public enum EscortKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case boat, jetski, shore

    public var id: String { rawValue }
    public var icon: String {
        switch self {
        case .boat: return "🛥️"
        case .jetski: return "🚤"
        case .shore: return "🚩"
        }
    }
    public var name: String {
        switch self {
        case .boat: return "Boat"
        case .jetski: return "Jet ski"
        case .shore: return "Shore spotter"
        }
    }
}

extension LiveFeed {
    public struct Escort: Codable, Sendable, Equatable {
        /// Who's sharing it: a rider's name, or a device's made-up guest name.
        public var name: String
        public var session: String
        public var kind: String
        public var label: String?
        /// The riders they're with ("for" in the feed).
        public var riders: [String]?
        public var last: Double?
        /// [t, lat, lon, spd], oldest first. Emptied once taken in (trimmed).
        public var points: [[Double?]]

        enum CodingKeys: String, CodingKey { case name, session, kind, label, riders = "for", last, points }

        public var icon: String { EscortKind(rawValue: kind)?.icon ?? "⚓" }
        /// "Walter's boat", else the kind and who's sharing it: "Boat · Swift-honu".
        public var title: String { label ?? "\(EscortKind(rawValue: kind)?.name ?? "Escort") · \(name.capitalized)" }
        /// "with Dustin, Walter", or nil.
        public var with: String? {
            guard let r = riders, !r.isEmpty else { return nil }
            return "with " + r.map(\.capitalized).joined(separator: ", ")
        }

        public var pts: [OutRider.Pt] {
            points.compactMap { p in
                guard p.count >= 3, let t = p[0], let lat = p[1], let lon = p[2] else { return nil }
                return OutRider.Pt(t: t, lat: lat, lon: lon, spd: p.count > 3 ? p[3] : nil, hr: nil)
            }
        }
        public var latest: OutRider.Pt? { pts.last }
        /// Without its points, to keep.
        public var trimmed: Escort {
            var e = self
            e.points = []
            return e
        }
    }
}

/// An escort as Who's out and the radar keep it: where it was last.
public struct OutEscort: Codable, Sendable, Equatable, Identifiable {
    public var escort: LiveFeed.Escort
    public var at: OutRider.Pt
    public var id: String { escort.session }
}

/// An escort as seen from here.
public struct EscortRow: Sendable, Equatable, Identifiable {
    public var escort: LiveFeed.Escort
    public var meters: Double?
    /// From here to it, degrees from north.
    public var bearing: Double?
    public var age: Double
    /// Along the coast: "at Ka'a", "1.2 km SW of Ka'a".
    public var place: String?
    public var id: String { escort.session }

    public init(escort: LiveFeed.Escort, meters: Double?, bearing: Double?, age: Double, place: String? = nil) {
        self.escort = escort
        self.meters = meters
        self.bearing = bearing
        self.age = age
        self.place = place
    }
}

extension OutBoard {
    /// Escorts from here, nearest first (by title with no position).
    public func escortRows(from here: (lat: Double, lon: Double)?, now: Double,
                           beaches: [Beach] = Beach.all) -> [EscortRow] {
        escorts.map { e in
            let p = Beach.describe(lat: e.at.lat, lon: e.at.lon, course: nil, moving: false, beaches: beaches).here
            return EscortRow(escort: e.escort, meters: here.map { Geo.meters($0.lat, $0.lon, e.at.lat, e.at.lon) },
                             bearing: here.map { Geo.bearing($0.lat, $0.lon, e.at.lat, e.at.lon) },
                             age: max(0, now - e.at.t), place: p.isEmpty ? nil : p)
        }
        .sorted { ($0.meters ?? .infinity, $0.escort.title) < ($1.meters ?? .infinity, $1.escort.title) }
    }
}

extension LiveTrails {
    /// An escort on the phone's live map.
    public struct EscortTrail: Codable, Sendable, Identifiable {
        public var escort: LiveFeed.Escort
        /// The last `tail` seconds, oldest first.
        public var points: [OutRider.Pt] = []
        public static let tail = 600.0

        public var id: String { escort.session }

        public init(escort: LiveFeed.Escort) { self.escort = escort }

        /// The tail as line pieces, broken at gaps like a rider's trail.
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
    }

    /// Escorts with points, by title.
    public var escortsShown: [EscortTrail] {
        escorts.values.filter { !$0.points.isEmpty }.sorted { $0.escort.title < $1.escort.title }
    }
}

/// What an escort's batch says about it (POST /v1/live `escort`).
public struct EscortInfo: Codable, Sendable, Equatable {
    public var kind: String
    public var label: String?
    public var riders: [String]

    enum CodingKeys: String, CodingKey { case kind, label, riders = "for" }

    public init(kind: EscortKind, label: String?, riders: [String]) {
        self.kind = kind.rawValue
        let l = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.label = l.isEmpty ? nil : String(l.prefix(40))
        self.riders = riders
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(label, forKey: .label)  // null, not left out
        try c.encode(riders, forKey: .riders)
    }
}

/// A batch from an escort: points as a run's (hr null), and `escort`.
public struct EscortBody: Encodable, Sendable {
    public var key: String
    public var session: String
    public var started: String
    public var points: [LivePoint]
    public var ended: Bool?
    public var escort: EscortInfo

    public init(key: String, session: String, started: Double, points: [LivePoint], ended: Bool, escort: EscortInfo) {
        self.key = key
        self.session = session
        self.started = Live.iso(started)
        self.points = points
        self.ended = ended ? true : nil
        self.escort = escort
    }
}

extension LivePoint {
    /// A point with no heart rate (an escort's).
    public static func escort(t: Int, lat: Double, lon: Double, spd: Double?) -> LivePoint {
        LivePoint(t: t, lat: lat, lon: lon, spd: spd, hr: nil)
    }
}
