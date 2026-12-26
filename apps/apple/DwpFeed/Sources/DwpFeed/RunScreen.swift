import Foundation

// The run screen works like watch faces and complications: each page is a
// layout with slots, and each slot shows a field from the catalog. The
// phone app edits it (Phone/RunScreenEditor.swift) and sends it to the
// watch. A new number is a new Field case plus its value below; no screen
// changes.

public enum Field: String, Codable, CaseIterable, Identifiable, Sendable {
    case duration, heartRate, speed, maxSpeed5, bestSpeed, distance
    /// The wind station where the run starts, and the one where it ends
    /// (WindEnds). "wind" was Wind now, so saved setups keep it as Wind top.
    case windTop = "wind", windEnd
    /// Minutes to the destination at the speed they're closing on it,
    /// worked out on the device (Eta).
    case eta
    case live, gps
    /// The nearest other rider out: arrow, distance, name, age (Nearby).
    case near
    /// One rider picked for the slot (Slot.rider), wherever they are within
    /// reach of Nearby: arrow, distance, age, in their color.
    case rider
    /// The run's share of distance on foil, its paddle ups (both as
    /// db/run-stats.sql counts them, RunStats.foil), its average pace and
    /// average speed (distance over time, #102).
    case onFoil, paddleUps, pace, avgSpeed
    /// The nearest coast of any island and the nearest beach in the beaches
    /// list, from the device's own last fix (Whereabouts, #119): arrow,
    /// distance, bearing in degrees.
    case land, beach
    /// Where the run is on the route it picked up (#163, RouteTracker):
    /// a band between the route's edges, and the way back when near or off.
    case route
    /// The last pin dropped this run (the Action button, dwp #216), as A
    /// rider shows a rider: arrow, distance, how long ago, to find it again.
    case pin

    public var id: String { rawValue }

    /// A field this app doesn't know (a newer phone's) shows the duration
    /// rather than losing the whole setup.
    public init(from decoder: Decoder) throws {
        self = Field(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .duration
    }

    /// Whether it means anything for a run of this kind: On foil only with
    /// a foil, Paddle ups only on a foil downwind (#102).
    public func fits(foil: Bool, downwind: Bool) -> Bool {
        switch self {
        case .onFoil: return foil
        case .paddleUps: return foil && downwind
        default: return true
        }
    }

    /// What a slot shows in its place when it doesn't fit, so the Default
    /// pages work for every activity with no blank slots.
    public var standIn: Field {
        switch self {
        case .onFoil: return .avgSpeed
        case .paddleUps: return .distance
        default: return self
        }
    }

    public var label: String {
        switch self {
        case .duration: return "Duration"
        case .heartRate: return "Heart rate"
        case .speed: return "Speed"
        case .maxSpeed5: return "Max speed, 5 min"
        case .bestSpeed: return "Top speed"
        case .distance: return "Distance"
        case .windTop: return "Wind top"
        case .windEnd: return "Wind end"
        case .eta: return "Arrival"
        case .live: return "Live"
        case .gps: return "GPS"
        case .near: return "Nearest rider"
        case .rider: return "A rider"
        case .onFoil: return "On foil"
        case .paddleUps: return "Paddle ups"
        case .pace: return "Pace"
        case .avgSpeed: return "Avg speed"
        case .land: return "Land"
        case .beach: return "Beach"
        case .route: return "Route"
        case .pin: return "Last pin"
        }
    }

    /// The few letters over the number on the watch.
    public var short: String {
        switch self {
        case .duration: return "TIME"
        case .heartRate: return "HR"
        case .speed: return "SPEED"
        case .maxSpeed5: return "MAX 5′"
        case .bestSpeed: return "TOP"
        case .distance: return "DIST"
        case .windTop: return "WIND TOP"
        case .windEnd: return "WIND END"
        case .eta: return "ETA"
        case .live: return "LIVE"
        case .gps: return "GPS"
        case .near: return "NEAR"
        case .rider: return "RIDER"
        case .onFoil: return "ON FOIL"
        case .paddleUps: return "PADDLE UPS"
        case .pace: return "PACE"
        case .avgSpeed: return "AVG SPEED"
        case .land: return "LAND"
        case .beach: return "BEACH"
        case .route: return "ROUTE"
        case .pin: return "PIN"
        }
    }

    public var isSpeed: Bool { self == .speed || self == .maxSpeed5 || self == .bestSpeed || self == .avgSpeed }
    /// Takes a distance unit (pace is per one of it).
    public var isDistance: Bool { self == .distance || self == .pace }
    /// Needs riders nearby (Nearby) while on screen.
    public var nearby: Bool { self == .near || self == .rider }
    /// Where the rider is relative to the shore (Land, Beach).
    public var place: Bool { self == .land || self == .beach }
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

    public func from(m: Double) -> Double { m / meters }

    /// One of it, in meters.
    public var meters: Double {
        switch self {
        case .km: return 1000
        case .nm: return 1852
        case .mi: return 1609.344
        }
    }
}

public struct Slot: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var field: Field
    /// nil: the default (km/h, km).
    public var speed: SpeedUnit?
    public var distance: DistanceUnit?
    /// Field.rider: who (as the live feed names them).
    public var rider: String?

    public init(_ field: Field, speed: SpeedUnit? = nil, distance: DistanceUnit? = nil, rider: String? = nil) {
        self.field = field
        self.speed = speed
        self.distance = distance
        self.rider = rider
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

    /// The page for a run of this kind: each slot whose field doesn't fit
    /// shows its stand-in (Field.standIn). Same ids, so pages stay put.
    public func fitted(foil: Bool, downwind: Bool) -> RunPage {
        var p = self
        for i in p.slots.indices where !p.slots[i].field.fits(foil: foil, downwind: downwind) {
            p.slots[i].field = p.slots[i].field.standIn
        }
        return p
    }

    /// Exactly as many slots as the layout has (new ones show duration).
    public mutating func fit() {
        if slots.count > layout.slots { slots = Array(slots.prefix(layout.slots)) }
        while slots.count < layout.slots { slots.append(Slot(.duration)) }
    }
}

public struct RunScreen: Codable, Sendable, Equatable {
    /// The Default pages: every activity uses them until it has its own.
    public var pages: [RunPage]
    /// An activity's own pages (#102), by activity slug. Units, haptics and
    /// the rest below stay shared.
    public var byActivity: [String: [RunPage]]
    /// Unused: watchOS shows the time at the top anyway (kept so saved setups decode).
    public var clockOnTop: Bool
    /// A tap on the wrist for each new 5-minute max.
    public var maxHaptic: Bool
    /// km/h, bpm and the like beside the numbers; off makes the numbers bigger.
    public var showUnits: Bool
    /// The heart rate drawn in its zone's color (HRZone) instead of red.
    public var hrZoneColors: Bool
    /// Ask whether to stop once ashore at a beach after being out (#141, LandAsk).
    public var askOnLand: Bool
    /// Guide along a route the run picks up (#163, RouteTracker): screens,
    /// haptics, and on the phone, sounds.
    public var guideRoute: Bool
    /// The phone says the route cues aloud (to earbuds, or its speaker).
    public var routeSpoken: Bool
    /// Escorts whose hints show (#164, HintTracker), by who shares them
    /// (LiveFeed.Escort.name); anyone else's are passed over.
    public var trustedEscorts: [String]
    /// Trust every escort shared by someone in the rider's crews, on top of
    /// trustedEscorts (Dustin 2026-12-24). Off until the rider turns it on.
    public var trustCrews: Bool

    public init(pages: [RunPage], byActivity: [String: [RunPage]] = [:], clockOnTop: Bool = true,
                maxHaptic: Bool = false, showUnits: Bool = true, hrZoneColors: Bool = false, askOnLand: Bool = true,
                guideRoute: Bool = true, routeSpoken: Bool = true, trustedEscorts: [String] = [], trustCrews: Bool = false) {
        self.pages = pages
        self.byActivity = byActivity
        self.clockOnTop = clockOnTop
        self.maxHaptic = maxHaptic
        self.showUnits = showUnits
        self.hrZoneColors = hrZoneColors
        self.askOnLand = askOnLand
        self.guideRoute = guideRoute
        self.routeSpoken = routeSpoken
        self.trustedEscorts = trustedEscorts
        self.trustCrews = trustCrews
    }

    enum CodingKeys: String, CodingKey {
        case pages, byActivity, clockOnTop, maxHaptic, showUnits, hrZoneColors, askOnLand, guideRoute, routeSpoken, trustedEscorts, trustCrews
    }

    /// Setups saved before a setting existed get its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = try c.decode([RunPage].self, forKey: .pages)
        byActivity = try c.decodeIfPresent([String: [RunPage]].self, forKey: .byActivity) ?? [:]
        clockOnTop = try c.decodeIfPresent(Bool.self, forKey: .clockOnTop) ?? true
        maxHaptic = try c.decodeIfPresent(Bool.self, forKey: .maxHaptic) ?? false
        showUnits = try c.decodeIfPresent(Bool.self, forKey: .showUnits) ?? true
        hrZoneColors = try c.decodeIfPresent(Bool.self, forKey: .hrZoneColors) ?? false
        askOnLand = try c.decodeIfPresent(Bool.self, forKey: .askOnLand) ?? true
        guideRoute = try c.decodeIfPresent(Bool.self, forKey: .guideRoute) ?? true
        routeSpoken = try c.decodeIfPresent(Bool.self, forKey: .routeSpoken) ?? true
        trustedEscorts = try c.decodeIfPresent([String].self, forKey: .trustedEscorts) ?? []
        trustCrews = try c.decodeIfPresent(Bool.self, forKey: .trustCrews) ?? false
    }

    /// The pages a run of this activity shows: its own, else Default,
    /// with fields that don't fit it swapped for their stand-ins.
    public func pages(for activity: Activity, downwind: Bool) -> [RunPage] {
        let foil = activity.kinds.contains("foil")
        let ps = byActivity[activity.slug].flatMap { $0.isEmpty ? nil : $0 } ?? pages
        return ps.map { $0.fitted(foil: foil, downwind: downwind) }
    }

    /// The pages for a recording's header (nil activity: a SUP foil; nil
    /// downwind: a downwind, as before there was a choice).
    public func pages(activity slug: String?, downwind: Bool?, in list: [Activity]) -> [RunPage] {
        pages(for: Activity.find(slug, in: list), downwind: downwind ?? true)
    }

    /// The fields the editor offers on pages for this activity (nil: the
    /// Default pages, which offer everything and stand in where needed).
    public static func fields(for activity: Activity?) -> [Field] {
        guard let activity else { return Field.allCases }
        let foil = activity.kinds.contains("foil")
        // Paddle ups need Downwind on, which is picked at the start: offer
        // it on a foil activity's pages and let it stand in when off.
        return Field.allCases.filter { $0.fits(foil: foil, downwind: true) }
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
    /// The lower edges of heart rate zones 2 and up (bpm), from Health's
    /// zones for the rider; nil when unknown.
    public var hrZones: [Double]?
    public var speed: Double?      // m/s
    public var max5: Double?
    public var best: Double?
    public var meters: Double
    /// Meters on foil and paddle ups so far (RunStats.foil); nil when not
    /// counted.
    public var onFoilMeters: Double?
    public var paddleUps: Int?
    /// The wind at the run's top and end stations (WindEnds.winds).
    public var windTop: WindAt?
    public var windEnd: WindAt?
    /// To the destination (Eta.of); nil with no destination.
    public var eta: Eta?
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
    /// The nearest coast and beach from the last fix (Land, Beach fields);
    /// nil before a fix.
    public var whereabouts: Whereabouts?
    /// The route the run is on (Route field); nil when none.
    public var route: RouteNow?
    /// A trusted escort's hint showing (#164): in the Route field as an arrow.
    public var hint: HintNow?
    /// When riders nearby last came in, and whether the last try failed.
    public var nearbyAt: Date?
    public var nearbyFailing = false
    /// Pins dropped this run, placed on the track (DroppedPin.placed): on
    /// the radar, and the last one in the Last pin field (#216).
    public var pins: [DroppedPin] = []

    public init(now: Date, started: Date, heartRate: Double? = nil, heartRateAt: Date? = nil, speed: Double? = nil,
                max5: Double? = nil, best: Double? = nil, meters: Double = 0, windTop: WindAt? = nil,
                windEnd: WindAt? = nil, sharing: Bool = true, liveSentAt: Date? = nil,
                lastFixAt: Date? = nil, accuracy: Double? = nil) {
        self.now = now
        self.started = started
        self.heartRate = heartRate
        self.heartRateAt = heartRateAt
        self.speed = speed
        self.max5 = max5
        self.best = best
        self.meters = meters
        self.windTop = windTop
        self.windEnd = windEnd
        self.sharing = sharing
        self.liveSentAt = liveSentAt
        self.lastFixAt = lastFixAt
        self.accuracy = accuracy
    }
}

extension RunNow {
    /// The run's average speed (m/s): distance over time, nil before
    /// there's any of either.
    public var average: Double? {
        let s = now.timeIntervalSince(started)
        return s >= 1 && meters > 0 ? meters / s : nil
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
    /// Said in place of the field's own short label ("WAILEA").
    public var label: String?
    /// The heart rate's zone, 0 for zone 1, when the zones are known.
    public var zone: Int?
    /// Who the value is about (the Near field), for their color.
    public var rider: String?
    /// Across a route's corridor (the Route field): left edge -1, right
    /// edge 1, drawn as a band in place of the note.
    public var band: Double?

    public init(_ value: String, _ unit: String = "", dim: Bool = false, warn: Bool = false,
                arrow: Double? = nil, note: String? = nil, label: String? = nil) {
        self.value = value
        self.unit = unit
        self.dim = dim
        self.warn = warn
        self.arrow = arrow
        self.note = note
        self.label = label
    }
}

/// A wind station as a run field shows it. `age` in seconds.
public struct WindAt: Sendable, Equatable {
    public var label: String
    public var avg: Double?
    public var dir: Int?
    public var age: TimeInterval?

    public init(_ label: String, avg: Double?, dir: Int?, age: TimeInterval?) {
        self.label = label
        self.avg = avg
        self.dir = dir
        self.age = age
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
        case .heartRate:
            guard let hr = n.heartRate, let at = n.heartRateAt else { return FieldShown("--", "bpm", dim: true) }
            var f = FieldShown("\(Int(hr.rounded()))", "bpm", dim: n.now.timeIntervalSince(at) > 15)
            f.zone = n.hrZones.map { HRZone.of(hr, lowers: $0) }
            return f
        case .speed: return spd(n.speed)
        case .maxSpeed5: return spd(n.max5)
        case .bestSpeed: return spd(n.best)
        case .distance:
            return FieldShown(String(format: du == .km && n.meters < 10_000 ? "%.2f" : "%.1f", du.from(m: n.meters)),
                              du.label)
        case .onFoil:
            guard let f = n.onFoilMeters, n.meters >= 50 else { return FieldShown("--", "%", dim: true) }
            return FieldShown("\(Int((100 * min(f, n.meters) / n.meters).rounded()))", "%")
        case .paddleUps:
            guard let p = n.paddleUps else { return FieldShown("--", "", dim: true) }
            return FieldShown("\(p)")
        case .avgSpeed: return spd(n.average)
        case .pace:
            // Slower than an hour a unit is standing about, not a pace.
            guard let v = n.average, v > 0, du.meters / v < 3600 else { return FieldShown("--", "/\(du.label)", dim: true) }
            return FieldShown(Self.clock(du.meters / v), "/\(du.label)")
        case .windTop: return Self.wind(n.windTop)
        case .windEnd: return Self.wind(n.windEnd)
        case .eta:
            guard let e = n.eta else { return FieldShown("--", "", dim: true, note: "No destination") }
            let (v, u) = Geo.distance(e.meters)
            let note = "\(v) \(u) · \(e.name)"
            guard let m = e.minutes else { return FieldShown("--", "min", dim: true, note: note) }
            if m >= 60 { return FieldShown(String(format: "%d:%02d", m / 60, m % 60), "h", note: note) }
            return FieldShown("\(m)", "min", note: note)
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
            var f = FieldShown(v, u, dim: r.age > Radar.dimAfter, warn: r.needsHelp,
                               arrow: r.bearing.map { Radar.turn($0, heading: n.heading) },
                               note: "\(r.rider) · \(Self.age(r.age))")
            f.rider = r.rider
            return f
        case .land:
            guard let w = n.whereabouts, let at = n.lastFixAt else { return FieldShown("--", "", dim: true, note: "No GPS fix") }
            guard let l = w.land else { return FieldShown("--", "", dim: true, note: "Loading…") }
            let old = n.now.timeIntervalSince(at) > 30
            guard let b = l.bearing else { return FieldShown("0", "m", dim: old, note: "On land") }
            let (v, u) = Geo.distance(l.meters)
            return FieldShown(v, u, dim: old, arrow: Radar.turn(b, heading: n.heading), note: Self.degrees(b))
        case .beach:
            guard let w = n.whereabouts, let at = n.lastFixAt else { return FieldShown("--", "", dim: true, note: "No GPS fix") }
            guard let name = w.beach, let m = w.beachMeters, let b = w.beachBearing else {
                return FieldShown("--", "", dim: true, note: "No beaches")
            }
            let (v, u) = Geo.distance(m)
            return FieldShown(v, u, dim: n.now.timeIntervalSince(at) > 30, arrow: Radar.turn(b, heading: n.heading),
                              note: Self.degrees(b), label: name.uppercased())
        case .route:
            if let h = n.hint, h.hint.arrow, let m = h.meters, let b = h.bearing {
                let (v, u) = Geo.distance(m)
                return FieldShown(v, u, arrow: Radar.turn(b, heading: n.route?.course ?? n.heading),
                                  note: "\(h.hint.symbol) \(h.from)", label: h.hint.isHazard ? "HAZARD" : "ESCORT")
            }
            guard let r = n.route else { return FieldShown("--", "", dim: true, note: "No route") }
            guard let g = r.guidance else { return FieldShown("--", "", dim: true, note: r.name) }
            let (v, u) = Geo.distance(g.edgeMeters)
            var f = FieldShown(v, u, warn: g.state != .on,
                               arrow: g.state == .on ? nil : r.turn(heading: n.heading),
                               note: r.words, label: g.state == .off ? "OFF ROUTE" : "ROUTE")
            f.band = g.pos
            return f
        case .pin:
            guard let p = n.pins.last else { return FieldShown("--", "", dim: true, note: "No pins yet") }
            let note = "Pin \(p.n) · \(Self.age(n.now.timeIntervalSince1970 - p.t))"
            guard let m = p.meters, let at = n.lastFixAt else { return FieldShown("--", "", dim: true, note: note) }
            let (v, u) = Geo.distance(m)
            return FieldShown(v, u, dim: n.now.timeIntervalSince(at) > 30,
                              arrow: m < 5 ? nil : p.bearing.map { Radar.turn($0, heading: n.heading) }, note: note)
        case .rider:
            let who = (rider ?? "").lowercased()
            guard !who.isEmpty else { return FieldShown("--", "", dim: true, note: "Pick a rider") }
            guard let r = Radar.riders(n.nearby).first(where: { $0.rider.lowercased() == who }), let m = r.meters else {
                var f = FieldShown("--", "", dim: true, note: n.nearbyAt == nil ? "Looking…" : "Not near",
                                   label: who.uppercased())
                f.rider = who
                return f
            }
            let (v, u) = Geo.distance(m)
            var f = FieldShown(v, u, dim: r.age > Radar.dimAfter, warn: r.needsHelp,
                               arrow: r.bearing.map { Radar.turn($0, heading: n.heading) },
                               note: Self.age(r.age), label: who.uppercased())
            f.rider = who
            return f
        }
    }

    /// The station's average, labeled with its site, and an arrow the way the
    /// wind blows (north up), so 345° points down and a little right. Over 15
    /// minutes old is dim; over an hour is a dash.
    static func wind(_ w: WindAt?) -> FieldShown {
        let label = w?.label.uppercased()
        let age = w?.age ?? 0
        guard let w, let avg = w.avg, age < 3600 else { return FieldShown("--", "kn", dim: true, label: label) }
        return FieldShown("\(Int(avg.rounded()))", "kn", dim: age > 900,
                          arrow: w.dir.map { Double(($0 + 180) % 360) }, label: label)
    }

    /// 1:02:03, or 12:03 under an hour.
    public static func clockText(_ s: TimeInterval) -> String { clock(s) }

    static func clock(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// "035°": a bearing as three digits, 360 shown as 000.
    static func degrees(_ b: Double) -> String {
        String(format: "%03d°", Int(b.rounded()) % 360)
    }

    static func age(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60)m" : "\(t / 3600)h"
    }
}

/// Heart rate zones as the run screen colors them (RunScreen.hrZoneColors),
/// the same colors as the web's run pages (web/lib/components/hr-zones.js):
/// gray, blue, green, orange, red for zones 1-5.
public enum HRZone {
    public static let rgb: [(Double, Double, Double)] = [
        (0x8a / 255, 0x8a / 255, 0x8a / 255), (0x3b / 255, 0x82 / 255, 0xf6 / 255),
        (0x22 / 255, 0xc5 / 255, 0x5e / 255), (0xf5 / 255, 0x9e / 255, 0x0b / 255),
        (0xef / 255, 0x44 / 255, 0x44 / 255),
    ]

    /// The zone (0 for zone 1) of bpm, given zones 2 and up's lower edges.
    public static func of(_ bpm: Double, lowers: [Double]) -> Int {
        min(lowers.filter { bpm >= $0 }.count, rgb.count - 1)
    }
}
