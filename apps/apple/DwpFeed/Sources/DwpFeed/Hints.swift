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

/// One hint from an escort. Since #171 an escort writes its own messages
/// (kind .message, with text, an emoji, a color, and whether the rider must
/// acknowledge it); the six fixed hints are saved messages now
/// (EscortMessage.starting), sent with their old kind too so older apps
/// still show them. Messages grow: a field this app doesn't know is passed
/// over, and one with a `when` (#172, shown on a condition) is held, never
/// shown early.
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
    /// The escort's own words (#171), at most 40 characters.
    public var text: String?
    public var emoji: String?
    /// A HintColor's raw value.
    public var color: String?
    /// The rider must acknowledge it.
    public var ack: Bool?
    /// "escort": its arrow points at the escort (Come to the boat).
    public var point: String?
    /// Who acknowledged it and when (rider → epoch seconds), in the escort's listing.
    public var seen: [String: Double]?
    /// Whose device took it to show and when (rider → epoch seconds), in the escort's listing (#171 receipts).
    public var got: [String: Double]?
    /// Shown only once a condition holds (#172). Not sent: any `when` this
    /// app gets holds the hint.
    public var conditional = false

    public enum Kind: String, CaseIterable, Sendable {
        case wider
        case comeIn = "in"
        case hazard, here, boat, wait, message

        public var words: String {
            switch self {
            case .wider: return "Go wider"
            case .comeIn: return "Come in"
            case .hazard: return "Hazard"
            case .here: return "Head here"
            case .boat: return "Come to the boat"
            case .wait: return "Wait / regroup"
            case .message: return "Message"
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
            case .message: return "💬"
            }
        }

        /// Sent with a place (picked on the escort's map).
        public var placed: Bool { self == .hazard || self == .here }
        /// Shows a live arrow and distance: to the place, or to the escort.
        public var arrow: Bool { self == .hazard || self == .here || self == .boat }
    }

    enum CodingKeys: String, CodingKey { case id, t, kind, to, lat, lon, text, emoji, color, ack, point, seen, got, when }

    public init(id: String = UUID().uuidString, t: Double, kind: Kind = .message, text: String? = nil,
                emoji: String? = nil, color: String? = nil, ack: Bool = false, point: String? = nil,
                to: [String] = [], at place: (lat: Double, lon: Double)? = nil) {
        self.id = id
        self.t = t
        self.kind = kind.rawValue
        self.text = text
        self.emoji = emoji
        self.color = color
        self.ack = ack ? true : nil
        self.point = point
        self.to = to.isEmpty ? nil : to
        self.lat = place?.lat
        self.lon = place?.lon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        t = try c.decode(Double.self, forKey: .t)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? Kind.message.rawValue
        to = try? c.decodeIfPresent([String].self, forKey: .to)
        lat = try? c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try? c.decodeIfPresent(Double.self, forKey: .lon)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        emoji = try? c.decodeIfPresent(String.self, forKey: .emoji)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        ack = try? c.decodeIfPresent(Bool.self, forKey: .ack)
        point = try? c.decodeIfPresent(String.self, forKey: .point)
        seen = try? c.decodeIfPresent([String: Double].self, forKey: .seen)
        got = try? c.decodeIfPresent([String: Double].self, forKey: .got)
        conditional = c.contains(.when) && !((try? c.decodeNil(forKey: .when)) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(t, forKey: .t)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(to, forKey: .to)
        try c.encodeIfPresent(lat, forKey: .lat)
        try c.encodeIfPresent(lon, forKey: .lon)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(emoji, forKey: .emoji)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(ack, forKey: .ack)
        try c.encodeIfPresent(point, forKey: .point)
    }

    public var known: Kind? { Kind(rawValue: kind) }

    /// This app can show it: a kind it knows, with its words, and no condition it can't check.
    public var showable: Bool {
        guard let k = known, !conditional else { return false }
        return k != .message || !(text ?? "").isEmpty
    }

    /// "Take a breath", or a fixed hint's words.
    public var title: String { text ?? known?.words ?? "" }
    public var symbol: String { emoji ?? known?.emoji ?? "💬" }
    public var tint: HintColor { color.flatMap(HintColor.init(rawValue:)) ?? (known == .hazard ? .orange : .blue) }
    public var needsAck: Bool { ack == true }
    public var isHazard: Bool { known == .hazard }
    /// Points at the escort itself.
    public var toEscort: Bool { point == "escort" || known == .boat }
    /// Shows a live arrow and distance: to its place, or to the escort.
    public var arrow: Bool { toEscort || (lat != nil && lon != nil) }

    /// Sending the same message again this soon is a repeat: the escort's
    /// phone doesn't send it, and a rider's watch shows it as the one before.
    public static let repeatWindow = 30.0

    /// The same message as `other`, sent again within `repeatWindow`: same
    /// words, emoji, kind, place and riders.
    public func repeats(_ other: EscortHint) -> Bool {
        abs(t - other.t) <= Self.repeatWindow && kind == other.kind && title == other.title && symbol == other.symbol
            && lat == other.lat && lon == other.lon
            && Set((to ?? []).map { $0.lowercased() }) == Set((other.to ?? []).map { $0.lowercased() })
    }

    /// How it's doing with each rider it went to, for the escort (#171
    /// receipts): those it was for, then anyone else whose device took it.
    public func receipts(targets: [String], through: Bool) -> [HintReceipt] {
        var names: [String] = []
        for n in targets + (got ?? [:]).keys.sorted() + (seen ?? [:]).keys.sorted()
        where !names.contains(where: { $0.lowercased() == n.lowercased() }) { names.append(n) }
        func at(_ m: [String: Double]?, _ n: String) -> Double? { m?.first { $0.key.lowercased() == n.lowercased() }?.value }
        return names.map { n in
            if let s = at(seen, n) { return HintReceipt(rider: n, state: .acknowledged, after: max(0, s - t)) }
            if let g = at(got, n) { return HintReceipt(rider: n, state: .got, after: max(0, g - t)) }
            return HintReceipt(rider: n, state: through ? .sent : .sending, after: nil)
        }
    }

    /// Whether it's for this rider: to them, or to nobody in particular and
    /// they're among those the escort is with (or it's with nobody named).
    public func isFor(_ me: String, with riders: [String]) -> Bool {
        let me = me.lowercased()
        if let to, !to.isEmpty { return to.contains { $0.lowercased() == me } }
        return riders.isEmpty || riders.contains { $0.lowercased() == me }
    }
}

/// Where a message stands with one rider, as its escort sees it.
public struct HintReceipt: Sendable, Equatable {
    public enum State: String, Sendable {
        /// Not yet through to the server.
        case sending
        /// On the server; the rider's device hasn't taken it yet.
        case sent
        /// The rider's watch or phone has it on screen.
        case got
        /// The rider acknowledged it.
        case acknowledged
    }

    public var rider: String
    public var state: State
    /// Seconds after it was sent.
    public var after: Double?

    public init(rider: String, state: State, after: Double?) {
        self.rider = rider
        self.state = state
        self.after = after
    }
}

/// An escort message's color (#171): one of seven, so it reads on a watch.
public enum HintColor: String, CaseIterable, Codable, Sendable {
    case blue, red, orange, yellow, green, teal, purple

    /// sRGB, 0–1.
    public var rgb: (Double, Double, Double) {
        switch self {
        case .blue: return (0.04, 0.52, 1.0)
        case .red: return (1.0, 0.23, 0.19)
        case .orange: return (1.0, 0.62, 0.04)
        case .yellow: return (1.0, 0.84, 0.04)
        case .green: return (0.2, 0.78, 0.35)
        case .teal: return (0.19, 0.69, 0.78)
        case .purple: return (0.37, 0.36, 0.9)
        }
    }

    /// Black words on it read better than white.
    public var darkText: Bool { self == .yellow }
}

/// A message an escort keeps to send again (#171): picked from a list, or
/// written on the spot and saved.
public struct EscortMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var emoji: String
    public var color: HintColor
    /// The rider must acknowledge it.
    public var ack: Bool
    /// Sent with a place picked on the map.
    public var place: Bool
    /// Its arrow points at the escort.
    public var toEscort: Bool
    /// The fixed hint it stands for, for apps from before #171.
    public var kind: String?

    public init(id: String = UUID().uuidString, text: String, emoji: String, color: HintColor, ack: Bool = false,
                place: Bool = false, toEscort: Bool = false, kind: EscortHint.Kind? = nil) {
        self.id = id
        self.text = text
        self.emoji = emoji
        self.color = color
        self.ack = ack
        self.place = place
        self.toEscort = toEscort
        self.kind = kind?.rawValue
    }

    /// At most this long, to fit a watch in big type (dwp-api's maxHintText).
    public static let maxText = 40

    /// What a new escort starts with: the old six, and a few more.
    public static let starting: [EscortMessage] = [
        EscortMessage(id: "wider", text: "Go wider", emoji: "⬆️", color: .blue, kind: .wider),
        EscortMessage(id: "boat", text: "Come to the boat", emoji: "🛥️", color: .blue, ack: true, toEscort: true, kind: .boat),
        EscortMessage(id: "stop", text: "STOP", emoji: "✋", color: .red, ack: true),
        EscortMessage(id: "look", text: "Look around", emoji: "👀", color: .teal),
        EscortMessage(id: "breath", text: "Take a breath", emoji: "🌬️", color: .green),
        EscortMessage(id: "hazard", text: "Hazard here", emoji: "⚠️", color: .orange, place: true, kind: .hazard),
        EscortMessage(id: "here", text: "Head here", emoji: "📍", color: .blue, place: true, kind: .here),
        EscortMessage(id: "in", text: "Come in", emoji: "⬇️", color: .blue, kind: .comeIn),
        EscortMessage(id: "wait", text: "Wait, regroup", emoji: "⏸️", color: .purple, kind: .wait),
    ]

    /// The composer's emoji.
    public static let emojis = ["⬆️", "⬇️", "⬅️", "➡️", "✋", "👀", "🌬️", "🛥️", "⚠️", "🦈", "🐢", "🌊", "💨", "⏸️", "👍", "🆘"]

    public func hint(t: Double, to: [String] = [], at place: (lat: Double, lon: Double)? = nil) -> EscortHint {
        EscortHint(t: t, kind: kind.flatMap(EscortHint.Kind.init(rawValue:)) ?? .message, text: text, emoji: emoji,
                           color: color.rawValue, ack: ack, point: toEscort ? "escort" : nil, to: to,
                           at: self.place ? place : nil)
    }
}

/// A hint as the watch and phone show it.
public struct HintNow: Sendable, Equatable {
    public var hint: EscortHint
    /// The escort's name and icon ("Ka'a boat", 🛥️).
    public var from: String
    public var icon: String
    /// To the place or the escort, from here.
    public var meters: Double?
    public var bearing: Double?
    /// Fills the screen (new, waiting for its acknowledgement, or a hazard
    /// close by); else it only shows in the Route field, as an arrow.
    public var full: Bool
    /// A cue that only says to look (waiting for an acknowledgement).
    public var reminder = false

    /// What a waiting acknowledgement says every few seconds (Dustin 2026-12-23).
    public static let lookWords = "Message from your escort, look at your watch"

    /// "Go wider", "Hazard here 250 m".
    public var words: String {
        guard hint.arrow, let m = meters else { return hint.title }
        let (v, u) = Geo.distance(m)
        return "\(hint.title) \(v) \(u)"
    }

    /// What the watch or phone says: "Ka'a boat: go wider".
    public var spoken: String {
        if reminder { return Self.lookWords }
        var w = hint.title.replacingOccurrences(of: " / ", with: " and ")
        if w != w.uppercased() { w = w.prefix(1).lowercased() + w.dropFirst() }
        if hint.arrow, let m = meters {
            w += ", \(Int((m / 10).rounded() * 10)) meters"
        }
        return "\(from): \(w)"
    }
}

/// The hints for this rider from the escorts nearby, from one reply to the
/// next: which to show at each moment, and when to cue (tap, say) again.
public struct HintTracker: Sendable {
    /// As dwp-api's hintShown.
    public static let shown = 600.0
    /// A message with no acknowledgement fills the screen this long…
    public static let screen = 60.0
    /// …cued when it comes and this often while it shows (Dustin 2026-12-23).
    public static let again = 15.0
    /// One waiting for its acknowledgement says to look this often.
    public static let nag = 5.0
    /// A place within this is reached: its arrow goes.
    public static let arrived = 50.0
    /// A hazard this close fills the screen again.
    public static let hazardNear = 200.0

    struct Held: Sendable {
        var hint: EscortHint
        var escort: LiveFeed.Escort
        var came: Double
        var cuedAt: Double?
    }

    private var held: [String: Held] = [:]
    private var done: Set<String> = []
    /// A repeat (EscortHint.repeats) → the message it repeats.
    private var repeatOf: [String: String] = [:]
    /// Acknowledged, until a batch has told the escort (LiveSender).
    public private(set) var acks: [String] = []
    /// Taken to show, until a batch has told the escort (#171 receipts).
    public private(set) var got: [String] = []
    /// What the last `take` brought that wasn't held before and isn't a
    /// repeat, with who sent it: the run pins each (Dustin 2026-12-24).
    public private(set) var arrived: [(hint: EscortHint, from: String)] = []

    public init() {}

    /// The trusted escorts' hints for `me`, from a reply's escorts.
    public static func forMe(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String]) -> [EscortHint] {
        pairs(escorts, me: me, trusted: trusted).map(\.1)
    }

    static func pairs(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String]) -> [(LiveFeed.Escort, EscortHint)] {
        guard let me, !me.isEmpty else { return [] }
        let trust = Set(trusted.map { $0.lowercased() })
        return escorts.filter { trust.contains($0.name.lowercased()) }.flatMap { e in
            (e.hints ?? []).filter { $0.showable && $0.isFor(me, with: e.riders ?? []) }.map { (e, $0) }
        }
        .sorted { $0.1.t < $1.1.t }
    }

    /// A reply's escorts at `now`. Returns the newest hint not held before.
    @discardableResult
    public mutating func take(_ escorts: [LiveFeed.Escort], me: String?, trusted: [String], now: Double) -> EscortHint? {
        var fresh: EscortHint?
        arrived = []
        for (e, h) in Self.pairs(escorts, me: me, trusted: trusted) where now - h.t < Self.shown {
            let new = held[h.id] == nil && !done.contains(h.id)
            if new { got.append(h.id) }
            // The escort sent it again (it didn't know the first got through):
            // the same message, put away with it, never a new takeover.
            if new, let first = held.values.first(where: {
                repeatOf[$0.hint.id] == nil && $0.escort.session == e.session && $0.hint.repeats(h)
            }) {
                repeatOf[h.id] = first.hint.id
                done.insert(h.id)
                if done.contains(first.hint.id), h.needsAck { acks.append(h.id) }
            } else if new {
                fresh = h
                arrived.append((h, e.title))
            }
            held[h.id] = Held(hint: h, escort: e, came: held[h.id]?.came ?? now, cuedAt: held[h.id]?.cuedAt)
        }
        // An escort's newer position moves a Come to the boat arrow.
        for (id, h) in held {
            if let e = escorts.first(where: { $0.session == h.escort.session }), e.latest != nil {
                held[id]?.escort = e
            }
        }
        held = held.filter { now - $0.value.hint.t < Self.shown }
        repeatOf = repeatOf.filter { held[$0.key] != nil }
        return fresh
    }

    /// Put away what's showing (a tap, the crown, a button): acknowledged
    /// when it asked to be.
    /// Its repeats go with it, acknowledged too.
    public mutating func dismiss(_ id: String) {
        guard !done.contains(id) else { return }
        done.insert(id)
        if held[id]?.hint.needsAck == true { acks.append(id) }
        for (r, first) in repeatOf.sorted(by: { $0.key < $1.key }) where first == id {
            if held[r]?.hint.needsAck == true, !acks.contains(r) { acks.append(r) }
        }
    }

    /// The escort has been told of these (acknowledged or taken).
    public mutating func told(_ ids: [String]) {
        acks.removeAll { ids.contains($0) }
        got.removeAll { ids.contains($0) }
    }

    /// The hint to show at t from here: the newest that fills the screen,
    /// else the newest arrow not yet reached. Reaching a place ends its arrow.
    public mutating func now(t: Double, lat: Double?, lon: Double?) -> HintNow? {
        var full: [HintNow] = []
        var arrows: [HintNow] = []
        for h in held.values.sorted(by: { $0.hint.t < $1.hint.t }) where !done.contains(h.hint.id) && t - h.hint.t < Self.shown {
            let waiting = h.hint.needsAck
            var n = HintNow(hint: h.hint, from: h.escort.title, icon: h.escort.icon, full: waiting || t - h.came < Self.screen)
            let to: (Double, Double)? = h.hint.toEscort
                ? h.escort.latest.map { ($0.lat, $0.lon) }
                : h.hint.lat.flatMap { a in h.hint.lon.map { (a, $0) } }
            if let lat, let lon, let to {
                n.meters = Geo.meters(lat, lon, to.0, to.1)
                n.bearing = Geo.bearing(lat, lon, to.0, to.1)
            }
            if h.hint.isHazard, let m = n.meters, m < Self.hazardNear { n.full = true }
            if !h.hint.isHazard, !waiting, h.hint.arrow, let m = n.meters, m < Self.arrived {
                done.insert(h.hint.id)
                continue
            }
            if n.full { full.append(n) } else if h.hint.arrow, n.meters != nil { arrows.append(n) }
        }
        // one waiting for its acknowledgement comes first
        return full.last(where: { $0.hint.needsAck }) ?? full.last ?? arrows.last
    }

    /// What to cue at t, if anything: a hint when it first shows (its words),
    /// then again every `again` seconds while it fills the screen, or every
    /// `nag` seconds saying to look while it waits for its acknowledgement.
    public mutating func due(t: Double, lat: Double?, lon: Double?) -> HintNow? {
        guard var n = now(t: t, lat: lat, lon: lon), n.full, let h = held[n.hint.id] else { return nil }
        if let c = h.cuedAt {
            guard t - c >= (n.hint.needsAck ? Self.nag : Self.again) else { return nil }
            n.reminder = n.hint.needsAck
        }
        held[n.hint.id]?.cuedAt = t
        return n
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

    /// Whom to take hints from: the list, and with `crews` on, everyone in
    /// the rider's crews too (an escort shared by a crew mate, under their
    /// rider name; guests' names have a hyphen no rider's has).
    public static func effective(_ list: [String], crewRiders: Set<String>, crews: Bool) -> [String] {
        guard crews else { return list }
        return crewRiders.sorted().reduce(list) { set($0, $1, true) }
    }

    /// Trusted only for being in one of the rider's crews: not on the list.
    public static func byCrew(_ list: [String], _ name: String, crewRiders: Set<String>, crews: Bool) -> Bool {
        crews && !has(list, name) && crewRiders.contains(name.lowercased())
    }

    /// Adds one, dropping any earlier one for the same escort.
    public static func adding(_ edits: [TrustEdit], _ e: TrustEdit) -> [TrustEdit] {
        edits.filter { $0.name.lowercased() != e.name.lowercased() } + [e]
    }
}
