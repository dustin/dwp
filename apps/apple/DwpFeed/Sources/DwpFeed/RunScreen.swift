import Foundation

// The run screen works like watch faces and complications: each page is a
// layout with slots, and each slot shows a field from the catalog. The
// phone app edits it (Phone/RunScreenEditor.swift) and sends it to the
// watch. A new number is a new Field case plus its value below; no screen
// changes.

public enum Field: String, Codable, CaseIterable, Identifiable, Sendable {
    case duration, clock, heartRate, speed, maxSpeed5, bestSpeed, distance, wind, live, gps
    /// The nearest other rider out: arrow, distance, name, age (Nearby).
    case near

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .duration: return "Duration"
        case .clock: return "Time"
        case .heartRate: return "Heart rate"
        case .speed: return "Speed"
        case .maxSpeed5: return "Max speed, 5 min"
        case .bestSpeed: return "Top speed"
        case .distance: return "Distance"
        case .wind: return "Wind now"
        case .live: return "Live"
        case .gps: return "GPS"
        case .near: return "Nearest rider"
        }
    }

    /// The few letters over the number on the watch.
    public var short: String {
        switch self {
        case .duration: return "TIME"
        case .clock: return "CLOCK"
        case .heartRate: return "HR"
        case .speed: return "SPEED"
        case .maxSpeed5: return "MAX 5′"
        case .bestSpeed: return "TOP"
        case .distance: return "DIST"
        case .wind: return "WIND"
        case .live: return "LIVE"
        case .gps: return "GPS"
        case .near: return "NEAR"
        }
    }

    public var isSpeed: Bool { self == .speed || self == .maxSpeed5 || self == .bestSpeed }
}

public enum SpeedUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case kmh, knots, mph, ms

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .kmh: return "km/h"
        case .knots: return "kn"
        case .mph: return "mph"
        case .ms: return "m/s"
        }
    }

    public func from(ms v: Double) -> Double {
        switch self {
        case .kmh: return v * 3.6
        case .knots: return v * 3600 / 1852
        case .mph: return v * 3600 / 1609.344
        case .ms: return v
        }
    }
}

public enum DistanceUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case km, nm, mi

    public var id: String { rawValue }
    public var label: String { rawValue }

    public func from(m: Double) -> Double {
        switch self {
        case .km: return m / 1000
        case .nm: return m / 1852
        case .mi: return m / 1609.344
        }
    }
}

public struct Slot: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var field: Field
    /// nil: the default (km/h, km).
    public var speed: SpeedUnit?
    public var distance: DistanceUnit?

    public init(_ field: Field, speed: SpeedUnit? = nil, distance: DistanceUnit? = nil) {
        self.field = field
        self.speed = speed
        self.distance = distance
    }
}

public enum PageLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    /// One big number; two stacked; one big over two; a 2×2 grid; the
    /// radar of riders nearby (no slots), with who's out under it; one big
    /// over a pair over two small (hero: five numbers, no boxes).
    case one, two, three, four, radar, hero

    public var id: String { rawValue }
    public var slots: Int {
        switch self {
        case .one: return 1
        case .two: return 2
        case .three: return 3
        case .four: return 4
        case .radar: return 0
        case .hero: return 5
        }
    }

    public var label: String {
        switch self {
        case .one: return "One big"
        case .two: return "Two"
        case .three: return "One big, two small"
        case .four: return "Four"
        case .radar: return "Radar of riders nearby"
        case .hero: return "One big, four small"
        }
    }
}

public struct RunPage: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var layout: PageLayout
    public var slots: [Slot]

    public init(_ layout: PageLayout, _ fields: [Field]) {
        self.layout = layout
        self.slots = fields.map { Slot($0) }
        fit()
    }

    enum CodingKeys: String, CodingKey { case id, layout, slots }

    /// A saved page always comes back with as many slots as its layout
    /// (one saved mid-change may not have them).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        layout = try c.decode(PageLayout.self, forKey: .layout)
        slots = try c.decode([Slot].self, forKey: .slots)
        fit()
    }

    /// Exactly as many slots as the layout has (new ones show duration).
    public mutating func fit() {
        if slots.count > layout.slots { slots = Array(slots.prefix(layout.slots)) }
        while slots.count < layout.slots { slots.append(Slot(.duration)) }
    }
}

public struct RunScreen: Codable, Sendable, Equatable {
    public var pages: [RunPage]
    /// Unused: watchOS shows the time at the top anyway (kept so saved setups decode).
    public var clockOnTop: Bool
    /// A tap on the wrist for each new 5-minute max.
    public var maxHaptic: Bool
    /// km/h, bpm and the like beside the numbers; off makes the numbers bigger.
    public var showUnits: Bool

    public init(pages: [RunPage], clockOnTop: Bool = true, maxHaptic: Bool = false, showUnits: Bool = true) {
        self.pages = pages
        self.clockOnTop = clockOnTop
        self.maxHaptic = maxHaptic
        self.showUnits = showUnits
    }

    enum CodingKeys: String, CodingKey { case pages, clockOnTop, maxHaptic, showUnits }

    /// Setups saved before a setting existed get its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = try c.decode([RunPage].self, forKey: .pages)
        clockOnTop = try c.decodeIfPresent(Bool.self, forKey: .clockOnTop) ?? true
        maxHaptic = try c.decodeIfPresent(Bool.self, forKey: .maxHaptic) ?? false
        showUnits = try c.decodeIfPresent(Bool.self, forKey: .showUnits) ?? true
    }

    public static let standard = RunScreen(pages: [
        // Dustin's own pages (2026-12-05): time first with four more under
        // it, then the radar.
        RunPage(.hero, [.duration, .speed, .maxSpeed5, .heartRate, .distance]),
        RunPage(.radar, []),
    ])
}

/// Everything a field can show, read at one moment.
public struct RunNow: Sendable {
    public var now: Date
    public var started: Date
    public var heartRate: Double?
    public var heartRateAt: Date?
    public var speed: Double?      // m/s
    public var max5: Double?
    public var best: Double?
    public var meters: Double
    public var windAvg: Double?    // kn
    public var windDir: Int?
    public var windAge: TimeInterval?
    public var sharing: Bool
    public var liveSentAt: Date?
    public var lastFixAt: Date?
    public var accuracy: Double?
    /// Other riders out, nearest first (OutBoard.rows), and which way the
    /// device faces (compass, degrees from true north), for the Near field
    /// and the radar.
    public var nearby: [OutRow] = []
    /// Escorts nearby (#68), nearest first: on the radar, not in the Near field.
    public var escorts: [EscortRow] = []
    public var heading: Double?
    /// When riders nearby last came in, and whether the last try failed.
    public var nearbyAt: Date?
    public var nearbyFailing = false

    public init(now: Date, started: Date, heartRate: Double? = nil, heartRateAt: Date? = nil, speed: Double? = nil,
                max5: Double? = nil, best: Double? = nil, meters: Double = 0, windAvg: Double? = nil,
                windDir: Int? = nil, windAge: TimeInterval? = nil, sharing: Bool = true, liveSentAt: Date? = nil,
                lastFixAt: Date? = nil, accuracy: Double? = nil) {
        self.now = now
        self.started = started
        self.heartRate = heartRate
        self.heartRateAt = heartRateAt
        self.speed = speed
        self.max5 = max5
        self.best = best
        self.meters = meters
        self.windAvg = windAvg
        self.windDir = windDir
        self.windAge = windAge
        self.sharing = sharing
        self.liveSentAt = liveSentAt
        self.lastFixAt = lastFixAt
        self.accuracy = accuracy
    }
}

/// A field ready to draw: the number, its unit, and whether it's stale or
/// a warning.
public struct FieldShown: Sendable, Equatable {
    public var value: String
    public var unit: String
    public var dim: Bool
    public var warn: Bool
    /// Degrees to turn an arrow drawn before the value (0: straight up).
    public var arrow: Double?
    /// A small line under the value ("Walter · 12s").
    public var note: String?

    public init(_ value: String, _ unit: String = "", dim: Bool = false, warn: Bool = false,
                arrow: Double? = nil, note: String? = nil) {
        self.value = value
        self.unit = unit
        self.dim = dim
        self.warn = warn
        self.arrow = arrow
        self.note = note
    }
}

extension Slot {
    public func shown(_ n: RunNow) -> FieldShown {
        let su = speed ?? .kmh, du = distance ?? .km
        func spd(_ v: Double?) -> FieldShown {
            guard let v else { return FieldShown("--", su.label, dim: true) }
            return FieldShown(String(format: "%.1f", su.from(ms: v)), su.label)
        }
        switch field {
        case .duration:
            return FieldShown(Self.clock(n.now.timeIntervalSince(n.started)))
        case .clock:
            let c = Calendar.current.dateComponents([.hour, .minute], from: n.now)
            return FieldShown(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
        case .heartRate:
            guard let hr = n.heartRate, let at = n.heartRateAt else { return FieldShown("--", "bpm", dim: true) }
            return FieldShown("\(Int(hr.rounded()))", "bpm", dim: n.now.timeIntervalSince(at) > 15)
        case .speed: return spd(n.speed)
        case .maxSpeed5: return spd(n.max5)
        case .bestSpeed: return spd(n.best)
        case .distance:
            return FieldShown(String(format: du == .km && n.meters < 10_000 ? "%.2f" : "%.1f", du.from(m: n.meters)),
                              du.label)
        case .wind:
            guard let avg = n.windAvg, (n.windAge ?? 0) < 3600 else { return FieldShown("--", "kn", dim: true) }
            let dir = n.windDir.map { " \($0)°" } ?? ""
            return FieldShown("\(Int(avg.rounded()))", "kn\(dir)", dim: (n.windAge ?? 0) > 900)
        case .live:
            guard n.sharing else { return FieldShown("Off", "") }
            guard let at = n.liveSentAt else { return FieldShown("…", "not yet", dim: true) }
            let age = n.now.timeIntervalSince(at)
            return FieldShown(Self.age(age), "ago", dim: age > 30, warn: age > 120)
        case .gps:
            guard let at = n.lastFixAt else { return FieldShown("No fix", "", warn: true) }
            let age = n.now.timeIntervalSince(at)
            if age > 5 { return FieldShown("Lost", Self.age(age), warn: true) }
            let acc = n.accuracy ?? 0
            return FieldShown("±\(Int(acc.rounded()))", "m", warn: acc > RunStats.goodAccuracy)
        case .near:
            guard let r = Radar.riders(n.nearby).first, let m = r.meters else {
                return FieldShown("--", "", dim: true, note: n.nearbyAt == nil ? "Looking…" : "Nobody near")
            }
            let (v, u) = Geo.distance(m)
            return FieldShown(v, u, dim: r.age > Radar.dimAfter, warn: r.needsHelp,
                              arrow: r.bearing.map { Radar.turn($0, heading: n.heading) },
                              note: "\(r.rider.capitalized) · \(Self.age(r.age))")
        }
    }

    /// 1:02:03, or 12:03 under an hour.
    public static func clockText(_ s: TimeInterval) -> String { clock(s) }

    static func clock(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func age(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60)m" : "\(t / 3600)h"
    }
}
