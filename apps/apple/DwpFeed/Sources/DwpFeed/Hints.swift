import Foundation

// Escort hints (dwp #164, mockup "Hints from trusted escorts", Dustin
// 2026-12-23): an escort's phone sends one-tap guidance in its live batches
// (`hints`), to one rider or all it escorts. dwp-api keeps each for ten
// minutes and lists it with the escort (api/src/API/Live.hs). A rider's
// watch and phone take them from the `near` reply of their live batches,
// only from escorts they trust (RunScreen.trustedEscorts), and show them in
// blue, the escort's color, so a hint never looks like a route alarm.
// Keep in step with apps/android shared feed/Hints.kt; cases in
// testcases/escort-hints.json.

/// One hint from an escort.
public struct EscortHint: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// Sent at (epoch seconds).
    public var t: Double
    /// A Kind's raw value; an unknown one (a newer server) is passed over.
    public var kind: String
    /// The riders it's for; none: all the escort is with.
    public var to: [String]?
    /// Where, for a hazard or a place to head for.
    public var lat: Double?
    public var lon: Double?

    public enum Kind: String, CaseIterable, Sendable {
        case wider
        case comeIn = "in"
        case hazard, here, boat, wait

        public var words: String {
            switch self {
            case .wider: return "Go wider"
            case .comeIn: return "Come in"
            case .hazard: return "Hazard"
            case .here: return "Head here"
            case .boat: return "Come to the boat"
            case .wait: return "Wait / regroup"
            }
        }

        public var emoji: String {
            switch self {
            case .wider: return "⬆️"
            case .comeIn: return "⬇️"
            case .hazard: return "⚠️"
            case .here: return "📍"
            case .boat: return "🛥️"
            case .wait: return "✋"
            }
        }

        /// Sent with a place (picked on the escort's map).
        public var placed: Bool { self == .hazard || self == .here }
        /// Shows a live arrow and distance: to the place, or to the escort.
        public var arrow: Bool { self == .hazard || self == .here || self == .boat }
    }

    public init(id: String = UUID().uuidString, t: Double, kind: Kind, to: [String] = [],
                at place: (lat: Double, lon: Double)? = nil) {
        self.id = id
        self.t = t
        self.kind = kind.rawValue
        self.to = to.isEmpty ? nil : to
        self.lat = place?.lat
        self.lon = place?.lon
    }

    public var known: Kind? { Kind(rawValue: kind) }

    /// Whether it's for this rider: to them, or to nobody in particular and
    /// they're among those the escort is with (or it's with nobody named).
    public func isFor(_ me: String, with riders: [String]) -> Bool {
        let me = me.lowercased()
        if let to, !to.isEmpty { return to.contains { $0.lowercased() == me } }
        return riders.isEmpty || riders.contains { $0.lowercased() == me }
    }
}

/// A hint as the watch and phone show it.
public struct HintNow: Sendable, Equatable {
    public var hint: EscortHint
    public var kind: EscortHint.Kind
    /// The escort's name and icon ("Ka'a boat", 🛥️).
    public var from: String
    public var icon: String
    /// To the place or the escort, from here.
    public var meters: Double?
    public var bearing: Double?
    /// Fills the screen (new, or a hazard close by); else it only shows in
    /// the Route field, as an arrow.
    public var full: Bool

    /// "Go wider", "Hazard 250 m", "Head here 1.2 km".
    public var words: String {
        guard kind.arrow, let m = meters else { return kind.words }
        let (v, u) = Geo.distance(m)
        return "\(kind.words) \(v) \(u)"
    }

    /// What the phone says: "Ka'a boat: go wider".
    public var spoken: String {
        var w = kind.words.replacingOccurrences(of: " / ", with: " and ")
        w = w.prefix(1).lowercased() + w.dropFirst()
        if kind.arrow, let m = meters {
            w += ", \(Int((m / 10).rounded() * 10)) meters"
        }
        return "\(from): \(w)"
    }
}

/// The hints for this rider from the escorts nearby, from one reply to the
/// next: which are new (a cue), and what to show at each fix.
public struct HintTracker: Sendable {
    /// As dwp-api's hintShown.
    public static let shown = 600.0
    /// A new hint fills the screen this long.
    public static let screen = 10.0
    /// A place within this is reached: its arrow goes.
    public static let arrived = 50.0
    /// A hazard this close fills the screen again.
    public static let hazardNear = 200.0

    struct Held: Sendable {
        var hint: EscortHint
        var kind: EscortHint.Kind
        var escort: LiveFeed.Escort
        var came: Double
    }

    private var held: [String: Held] = [:]
    private var seen: Set<String> = []
    private var done: Set<String> = []

    public init() {}

    /// The trusted escorts' hints for `me`, from a reply's escorts.
    public static func forMe(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String]) -> [EscortHint] {
        pairs(escorts, me: me, trusted: trusted).map(\.1)
    }

    static func pairs(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String]) -> [(LiveFeed.Escort, EscortHint)] {
        guard let me, !me.isEmpty else { return [] }
        let trust = Set(trusted.map { $0.lowercased() })
        return escorts.filter { trust.contains($0.name.lowercased()) }.flatMap { e in
            (e.hints ?? []).filter { $0.known != nil && $0.isFor(me, with: e.riders ?? []) }.map { (e, $0) }
        }
        .sorted { $0.1.t < $1.1.t }
    }

    /// A reply's escorts at `now`: the newest hint not seen before, to cue.
    public mutating func take(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String], now: Double) -> EscortHint? {
        var fresh: EscortHint?
        for (e, h) in Self.pairs(escorts, me: me, trusted: trusted) where now - h.t < Self.shown {
            guard let k = h.known else { continue }
            let came = held[h.id]?.came ?? now
            held[h.id] = Held(hint: h, kind: k, escort: e, came: came)
            if !seen.contains(h.id) {
                seen.insert(h.id)
                fresh = h
            }
        }
        // An escort's newer position moves a Come to the boat arrow.
        for (id, h) in held {
            if let e = escorts.first(where: { $0.session == h.escort.session }), e.latest != nil {
                held[id]?.escort = e
            }
        }
        held = held.filter { now - $0.value.hint.t < Self.shown }
        return fresh
    }

    /// Put away what's showing (a tap on it): it shows no more.
    public mutating func dismiss(_ id: String) {
        done.insert(id)
    }

    /// The hint to show at t from here: the newest that fills the screen,
    /// else the newest arrow not yet reached. Reaching a place ends its arrow.
    public mutating func now(t: Double, lat: Double?, lon: Double?) -> HintNow? {
        var full: [HintNow] = []
        var arrows: [HintNow] = []
        for h in held.values.sorted(by: { $0.hint.t < $1.hint.t }) where !done.contains(h.hint.id) && t - h.hint.t < Self.shown {
            var n = HintNow(hint: h.hint, kind: h.kind, from: h.escort.title, icon: h.escort.icon, full: t - h.came < Self.screen)
            let to: (Double, Double)? = h.kind == .boat
                ? h.escort.latest.map { ($0.lat, $0.lon) }
                : h.hint.lat.flatMap { a in h.hint.lon.map { (a, $0) } }
            if let lat, let lon, let to {
                n.meters = Geo.meters(lat, lon, to.0, to.1)
                n.bearing = Geo.bearing(lat, lon, to.0, to.1)
            }
            if h.kind == .hazard, let m = n.meters, m < Self.hazardNear { n.full = true }
            if h.kind != .hazard, h.kind.arrow, let m = n.meters, m < Self.arrived {
                done.insert(h.hint.id)
                continue
            }
            if n.full { full.append(n) } else if h.kind.arrow, n.meters != nil { arrows.append(n) }
        }
        return full.last ?? arrows.last
    }
}

/// Trusting an escort on the watch, with no phone around (Dustin
/// 2026-12-23: "we need to be able to express trust with no phone"). The
/// list lives on the phone (RunScreen.trustedEscorts) and comes to the watch
/// with the run screen; the watch keeps its own changes on top until the
/// phone says it has them (its last `seq` taken).
public struct TrustEdit: Codable, Sendable, Equatable {
    public var name: String
    public var on: Bool
    /// When, in ms: later edits win; the phone takes each once.
    public var seq: Double

    public init(name: String, on: Bool, seq: Double = (Date().timeIntervalSince1970 * 1000).rounded()) {
        self.name = name
        self.on = on
        self.seq = seq
    }
}

public enum Trust {
    public static func has(_ list: [String], _ name: String) -> Bool {
        list.contains { $0.lowercased() == name.lowercased() }
    }

    public static func set(_ list: [String], _ name: String, _ on: Bool) -> [String] {
        if on { return has(list, name) ? list : list + [name] }
        return list.filter { $0.lowercased() != name.lowercased() }
    }

    public static func apply(_ list: [String], _ edits: [TrustEdit]) -> [String] {
        edits.sorted { $0.seq < $1.seq }.reduce(list) { set($0, $1.name, $1.on) }
    }

    /// Adds one, dropping any earlier one for the same escort.
    public static func adding(_ edits: [TrustEdit], _ e: TrustEdit) -> [TrustEdit] {
        edits.filter { $0.name.lowercased() != e.name.lowercased() } + [e]
    }
}
