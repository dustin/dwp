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
    /// For one with a place: "go" (steer there) or "avoid" (steer clear), an
    /// Aim's raw value. None: a hazard is avoided, any other place gone to.
    public var aim: String?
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

    enum CodingKeys: String, CodingKey { case id, t, kind, to, lat, lon, text, emoji, color, ack, point, aim, seen, got, when }

    public init(id: String = UUID().uuidString, t: Double, kind: Kind = .message, text: String? = nil,
                emoji: String? = nil, color: String? = nil, ack: Bool = false, point: String? = nil,
                to: [String] = [], at place: (lat: Double, lon: Double)? = nil, aim: Aim? = nil) {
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
        self.aim = place == nil ? nil : aim?.rawValue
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
        aim = try? c.decodeIfPresent(String.self, forKey: .aim)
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
        try c.encodeIfPresent(aim, forKey: .aim)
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

    /// What a rider does about a place (Dustin 2026-12-24): steer to it, or clear of it.
    public enum Aim: String, CaseIterable, Sendable { case go, avoid }

    /// Go to its place (or the escort), or avoid it; nil when it has no place.
    public var placeAim: Aim? {
        if toEscort { return .go }
        guard lat != nil, lon != nil else { return nil }
        return aim.flatMap(Aim.init(rawValue:)) ?? (isHazard ? .avoid : .go)
    }

    /// Sending the same message again this soon is a repeat: the escort's
    /// phone doesn't send it, and a rider's watch shows it as the one before.
    public static let repeatWindow = 30.0

    /// The same message as `other`, sent again within `repeatWindow`: same
    /// words, emoji, kind, place and riders.
    public func repeats(_ other: EscortHint) -> Bool {
        abs(t - other.t) <= Self.repeatWindow && kind == other.kind && title == other.title && symbol == other.symbol
            && lat == other.lat && lon == other.lon && placeAim == other.placeAim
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
    /// With a place: go there or keep clear (EscortHint.Aim); nil as its kind says.
    public var aim: String?

    public init(id: String = UUID().uuidString, text: String, emoji: String, color: HintColor, ack: Bool = false,
                place: Bool = false, toEscort: Bool = false, kind: EscortHint.Kind? = nil, aim: EscortHint.Aim? = nil) {
        self.id = id
        self.text = text
        self.emoji = emoji
        self.color = color
        self.ack = ack
        self.place = place
        self.toEscort = toEscort
        self.kind = kind?.rawValue
        self.aim = aim?.rawValue
    }

    /// What its place asks of the rider: as set, else a hazard is avoided and any other place gone to.
    public var placeAim: EscortHint.Aim? {
        guard place else { return nil }
        return aim.flatMap(EscortHint.Aim.init(rawValue:)) ?? (kind == EscortHint.Kind.hazard.rawValue ? .avoid : .go)
    }

    /// At most this long, to fit a watch in big type (dwp-api's maxHintText).
    public static let maxText = 40

    /// Text cut to what dwp-api takes: `maxText` code points, as it counts
    /// them (an emoji with a skin tone is one character and two of them),
    /// whole characters only (dwp #204).
    public static func fit(_ s: String) -> String {
        var out = ""
        var n = 0
        for ch in s {
            n += ch.unicodeScalars.count
            if n > maxText { break }
            out.append(ch)
        }
        return out
    }

    /// What a new escort starts with: the old six, and a few more.
    public static let starting: [EscortMessage] = [
        EscortMessage(id: "wider", text: "Go wider", emoji: "⬆️", color: .blue, kind: .wider),
        EscortMessage(id: "boat", text: "Come to the boat", emoji: "🛥️", color: .blue, ack: true, toEscort: true, kind: .boat),
        EscortMessage(id: "stop", text: "STOP", emoji: "✋", color: .red, ack: true),
        EscortMessage(id: "look", text: "Look around", emoji: "👀", color: .teal),
        EscortMessage(id: "breath", text: "Take a breath", emoji: "🌬️", color: .green),
        EscortMessage(id: "hazard", text: "Hazard here", emoji: "⚠️", color: .orange, place: true, kind: .hazard, aim: .avoid),
        EscortMessage(id: "here", text: "Head here", emoji: "📍", color: .blue, place: true, kind: .here, aim: .go),
        EscortMessage(id: "in", text: "Come in", emoji: "⬇️", color: .blue, kind: .comeIn),
        EscortMessage(id: "wait", text: "Wait, regroup", emoji: "⏸️", color: .purple, kind: .wait),
    ]

    /// The composer's emoji.
    public static let emojis = ["⬆️", "⬇️", "⬅️", "➡️", "✋", "👀", "🌬️", "🛥️", "⚠️", "🦈", "🐢", "🌊", "💨", "⏸️", "👍", "🆘"]

    public func hint(t: Double, to: [String] = [], at place: (lat: Double, lon: Double)? = nil) -> EscortHint {
        EscortHint(t: t, kind: kind.flatMap(EscortHint.Kind.init(rawValue:)) ?? .message, text: text, emoji: emoji,
                           color: color.rawValue, ack: ack, point: toEscort ? "escort" : nil, to: to,
                           at: self.place ? place : nil, aim: placeAim)
    }
}

/// An escort's place on the course guidance page (Dustin 2026-12-24): steer
/// to a place to go, clear of a place to avoid, with cues as the course's.
/// HintTracker.guide picks it.
public struct PlaceGuide: Sendable, Equatable {
    public enum State: String, Sendable {
        /// Heading for a place to go (or the escort).
        case go
        /// A place to avoid in the way ahead.
        case ahead
        /// Within HintTracker.inside of a place to avoid.
        case inside
        /// Just reached the place to go.
        case reached
        /// Just got clear of a place to avoid.
        case clear
    }

    public enum Cue: String, Sendable {
        /// A place to avoid is in the way: veer.
        case ahead
        /// Inside a place to avoid: turn.
        case inside
        /// Clear of it.
        case clear
        /// Heading well off a place to go: turn.
        case turn
        /// Reached it.
        case reached
    }

    public var hint: EscortHint
    /// The escort's name and icon.
    public var from: String
    public var icon: String
    public var state: State
    public var meters: Double
    public var bearing: Double
    /// The run's course over ground (degrees true) when moving.
    public var course: Double?
    /// Degrees from the course to the place, −180…180, + to the right; nil when not moving.
    public var off: Double?
    /// The way to steer; nil: straight on, or no course to steer by.
    public var steer: Guidance.Side?
    /// Heading well off a place to go (past HintTracker.turnDeg, held to turnHold).
    public var turning = false
    /// Set when the rider is to be told now.
    public var cue: Cue?
    /// Seconds since the escort's position was sent, going to the escort
    /// (Come to the boat); nil for a fixed place.
    public var age: Double?

    public init(hint: EscortHint, from: String, icon: String, state: State, meters: Double, bearing: Double,
                course: Double? = nil, off: Double? = nil, steer: Guidance.Side? = nil, turning: Bool = false, cue: Cue? = nil) {
        self.hint = hint
        self.from = from
        self.icon = icon
        self.state = state
        self.meters = meters
        self.bearing = bearing
        self.course = course
        self.off = off
        self.steer = steer
        self.turning = turning
        self.cue = cue
    }

    /// What it's called: "Hazard" for the fixed hazard, else its words ("Reef", "Head here").
    public var name: String { hint.isHazard && (hint.text == nil || hint.text == "Hazard here") ? "Hazard" : hint.title }

    /// Inside a place to avoid with the course already taking the rider
    /// away from it (it's behind them): keep going, not turn (dwp #208).
    public var leaving: Bool { state == .inside && (off.map { abs($0) > 90 } ?? false) }

    /// Its name inside a sentence: "hazard", "reef"; all capitals kept ("STOP").
    var midName: String { name == name.uppercased() ? name : name.prefix(1).lowercased() + name.dropFirst() }

    /// The big words: "Veer left", "Turn right", "Straight on", "Keep clear".
    public var headline: String {
        switch state {
        case .reached: return "You're there"
        case .clear: return "Clear of \(midName)"
        case .go:
            guard off != nil else { return hint.title }
            guard let s = steer else { return "Straight on" }
            return (turning ? "Turn " : "Veer ") + s.rawValue
        case .ahead: return steer.map { "Veer \($0.rawValue)" } ?? "Keep clear"
        case .inside: return steer.map { "Turn \($0.rawValue)" } ?? (leaving ? "Keep going" : "Keep clear")
        }
    }

    /// The line under it: "Head here · 600 m", "Hazard ahead · 300 m".
    public var words: String {
        let (v, u) = Geo.distance(meters)
        switch state {
        case .go: return "\(hint.title) · \(v) \(u)" + (HintTracker.old(age, spoken: false).map { " · \($0)" } ?? "")
        case .ahead: return "\(name) ahead · \(v) \(u)"
        case .inside: return "\(name) · \(v) \(u) · keep clear"
        case .reached: return hint.title
        case .clear: return "\(name) · \(v) \(u) behind"
        }
    }

    /// Degrees to turn the page's arrow (0: straight ahead): at a place to
    /// go; the way to steer from one to avoid. Nil: nothing to turn it by.
    public func turn(heading: Double?) -> Double? {
        switch state {
        case .reached, .clear: return nil
        case .go:
            guard let by = course ?? heading else { return nil }
            return Radar.turn(bearing, heading: by)
        case .ahead, .inside:
            if let s = steer {
                let a: Double = state == .inside ? 90 : 45
                return s == .right ? a : 360 - a
            }
            guard let heading else { return nil }
            return Radar.turn(bearing + 180, heading: heading)
        }
    }

    /// What the watch or phone says for its cue: "Hazard ahead, 300 meters,
    /// veer left", "Head here, turn right, 600 meters".
    public var spoken: String {
        let m = Int((meters / 10).rounded() * 10)
        switch cue ?? .ahead {
        case .ahead: return "\(name) ahead, \(m) meters" + (steer.map { ", veer \($0.rawValue)" } ?? ", keep clear")
        case .inside: return "\(name), " + (steer.map { "turn \($0.rawValue)" } ?? (leaving ? "keep going" : "keep clear"))
        case .clear: return headline
        case .turn: return "\(hint.title), turn \(steer?.rawValue ?? "around"), \(m) meters"
            + (HintTracker.old(age, spoken: true).map { ", \($0)" } ?? "")
        case .reached: return "\(hint.title), you're there"
        }
    }
}

/// What the guidance page shows: the course, or an escort's place.
public enum GuideScreen: Sendable, Equatable {
    case route(RouteNow, Guidance.State)
    case place(PlaceGuide)

    /// A place to avoid in the way comes first, then the course near or off
    /// an edge, then a place to go, then Back on course; nil: no page.
    public static func pick(route: RouteNow?, place: PlaceGuide?, at t: Double) -> GuideScreen? {
        let r = route.flatMap { r in r.screen(at: t).map { (r, $0) } }
        if let p = place, p.state == .ahead || p.state == .inside { return .place(p) }
        if let r, r.1 != .on { return .route(r.0, r.1) }
        if let p = place { return .place(p) }
        return r.map { GuideScreen.route($0.0, $0.1) }
    }

    /// The page is turned to when this changes to something new: the course
    /// near or off, a place to avoid in the way or inside it, a new place to go.
    public var jump: String? {
        switch self {
        case .route(_, let s): return s == .on ? nil : "route-\(s.rawValue)"
        case .place(let p):
            switch p.state {
            case .ahead, .inside, .go: return "place-\(p.state.rawValue)-\(p.hint.id)"
            case .reached, .clear: return nil
            }
        }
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
    /// Seconds since the escort's position was sent, pointing at the escort
    /// (Come to the boat); nil for a fixed place.
    public var age: Double?

    /// The distance line under it: "250 m", "250 m · keep clear", "800 m · 3 min old".
    public var distance: String? {
        guard hint.arrow, let m = meters else { return nil }
        let (v, u) = Geo.distance(m)
        return "\(v) \(u)" + (hint.isHazard ? " · keep clear" : "") + (HintTracker.old(age, spoken: false).map { " · \($0)" } ?? "")
    }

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
            if let o = HintTracker.old(age, spoken: true) { w += ", \(o)" }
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
    /// Not moving (no course to go by), a place to avoid this close is in the way.
    public static let hazardNear = 200.0
    /// Places on the guidance page (Dustin 2026-12-24): a place to avoid is in
    /// the way when the run's line passes within `clearance` of it in the next
    /// `lookAhead` meters, and the rider is inside it within `inside`.
    public static let lookAhead = 500.0
    public static let clearance = 100.0
    public static let inside = 50.0
    /// Heading for a place: within this many degrees is straight on, past
    /// `turnDeg` a turn (cued, again every `goAgain` while it holds; it holds
    /// until back within `turnHold`).
    public static let straight = 20.0
    public static let turnDeg = 60.0
    public static let turnHold = 30.0
    public static let goAgain = 30.0
    /// A place to avoid in the way is cued again this often, once inside it this often.
    public static let aheadAgain = 30.0
    public static let insideAgain = 10.0
    /// No two place cues closer than this (as the course's); one held back is said after, if it still holds.
    public static let quiet = 10.0
    /// You're there / Clear of it shows this long.
    public static let endShows = 3.0
    /// The escort's position is said to be old past this (dwp #206).
    public static let stale = 60.0

    /// How old the escort's position is, once stale: "3 min old", spoken
    /// "position 3 minutes old"; nil while fresh.
    public static func old(_ age: Double?, spoken: Bool) -> String? {
        guard let a = age, a >= stale else { return nil }
        let n = max(1, Int(a / 60))
        return spoken ? "position \(n) minute\(n == 1 ? "" : "s") old" : "\(n) min old"
    }

    /// How long ago the escort sent the position a hint points at, if it points at the escort.
    private func age(_ h: Held, _ t: Double) -> Double? {
        h.hint.toEscort ? h.escort.latest.map { max(0, t - $0.t) } : nil
    }

    struct Held: Sendable {
        var hint: EscortHint
        var escort: LiveFeed.Escort
        var came: Double
        var cuedAt: Double?
    }

    private var held: [String: Held] = [:]
    /// Put away: its takeover is over (a place stays on the guidance page until `placeDone`).
    private var done: Set<String> = []
    /// Places reached, or a newer place to go from the same escort took over.
    private var placeDone: Set<String> = []
    /// Per place, what the rider was last told (a cue said), and when.
    private var toldPlace: [String: (state: PlaceGuide.State, turning: Bool, at: Double)] = [:]
    private var lastPlaceCue: Double?
    /// Just reached a place or got clear of one: shown `endShows`.
    private var ended: (guide: PlaceGuide, at: Double)?
    /// What the last `guide` showed, for a rough fix to keep showing.
    private var lastShown: PlaceGuide?
    /// What the last `guide` says to tell the rider now (its `cue`), if anything.
    public private(set) var say: PlaceGuide?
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
        toldPlace = toldPlace.filter { held[$0.key] != nil }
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
    /// else the newest place not yet reached (an arrow in the Route field).
    /// Putting a hint away ends its takeover, not its place (Dustin
    /// 2026-12-24): a place goes once reached, or after `shown`.
    public mutating func now(t: Double, lat: Double?, lon: Double?, accuracy: Double? = nil) -> HintNow? {
        // a fix rougher than route guidance takes can't say a place is reached (dwp #205)
        let rough = accuracy.map { $0 > RouteTracker.maxAccuracy } ?? false
        var full: [HintNow] = []
        var arrows: [HintNow] = []
        for h in held.values.sorted(by: { $0.hint.t < $1.hint.t }) where t - h.hint.t < Self.shown {
            let place = h.hint.placeAim != nil && !placeDone.contains(h.hint.id)
            guard !done.contains(h.hint.id) || place else { continue }
            let waiting = h.hint.needsAck && !done.contains(h.hint.id)
            var n = HintNow(hint: h.hint, from: h.escort.title, icon: h.escort.icon,
                            full: !done.contains(h.hint.id) && (waiting || t - h.came < Self.screen))
            if let lat, let lon, let to = target(h) {
                n.meters = Geo.meters(lat, lon, to.0, to.1)
                n.bearing = Geo.bearing(lat, lon, to.0, to.1)
                n.age = age(h, t)
            }
            if h.hint.placeAim == .go, !waiting, !rough, let m = n.meters, m < Self.arrived {
                placeDone.insert(h.hint.id)
                done.insert(h.hint.id)
                continue
            }
            if n.full { full.append(n) } else if place, n.meters != nil { arrows.append(n) }
        }
        // one waiting for its acknowledgement comes first
        return full.last(where: { $0.hint.needsAck }) ?? full.last ?? arrows.last
    }

    /// Where a hint points: its place, or the escort's latest position.
    private func target(_ h: Held) -> (Double, Double)? {
        h.hint.toEscort ? h.escort.latest.map { ($0.lat, $0.lon) } : h.hint.lat.flatMap { a in h.hint.lon.map { (a, $0) } }
    }

    /// The escorts' places on the guidance page at t (#160, Dustin
    /// 2026-12-24: "The position isn't useful if we can't use the course
    /// guidance system to help with it"): a place to avoid in the way (or
    /// inside it) first, else the newest place to go; else, for a few
    /// seconds, one just reached or got clear of. `course` is the run's
    /// course over ground when moving. Its `cue` is set when the rider is to
    /// be told now (a tap and the words).
    public mutating func guide(t: Double, lat: Double?, lon: Double?, course: Double?, accuracy: Double? = nil) -> PlaceGuide? {
        // A fix rougher than route guidance takes changes nothing and says
        // nothing: the page stays as it was (dwp #205).
        if let a = accuracy, a > RouteTracker.maxAccuracy, lat != nil {
            say = nil
            return lastShown.flatMap { t - $0.hint.t < Self.shown ? $0 : nil }
        }
        let live = held.values.filter {
            $0.hint.placeAim != nil && !placeDone.contains($0.hint.id) && t - $0.hint.t < Self.shown
        }.sorted { $0.hint.t < $1.hint.t }
        // a newer place to go from the same escort takes over
        for h in live where h.hint.placeAim == .go {
            if live.contains(where: { $0.hint.t > h.hint.t && $0.hint.placeAim == .go && $0.escort.session == h.escort.session }) {
                placeDone.insert(h.hint.id)
            }
        }
        var avoid: [PlaceGuide] = []
        var go: PlaceGuide?
        var endCue: PlaceGuide?
        if let lat, let lon {
            for h in live where !placeDone.contains(h.hint.id) {
                guard let to = target(h), let aim = h.hint.placeAim else { continue }
                let m = Geo.meters(lat, lon, to.0, to.1)
                let b = Geo.bearing(lat, lon, to.0, to.1)
                let off = course.map { c -> Double in
                    var d = (b - c).truncatingRemainder(dividingBy: 360)
                    if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                    return d
                }
                var g = PlaceGuide(hint: h.hint, from: h.escort.title, icon: h.escort.icon, state: .go,
                                   meters: m, bearing: b, course: course, off: off)
                g.age = age(h, t)
                let was = toldPlace[h.hint.id]
                switch aim {
                case .go:
                    if m < Self.arrived {
                        placeDone.insert(h.hint.id)
                        done.insert(h.hint.id)
                        g.state = .reached
                        g.steer = nil
                        g.cue = .reached
                        endCue = g
                        continue
                    }
                    let turning = off.map { abs($0) > Self.turnDeg || (was?.turning == true && abs($0) > Self.turnHold) } ?? false
                    g.steer = off.flatMap { d -> Guidance.Side? in abs(d) <= Self.straight ? nil : (d > 0 ? .right : .left) }
                    g.turning = turning
                    if turning, was?.turning != true || t - (was?.at ?? 0) >= Self.goAgain {
                        g.cue = .turn
                    } else if !turning, was?.turning == true {
                        toldPlace[h.hint.id] = (state: PlaceGuide.State.go, turning: false, at: was!.at)
                    }
                    go = g
                case .avoid:
                    let inWay: Bool
                    if m <= Self.inside {
                        g.state = .inside
                        inWay = true
                    } else if let off {
                        let along = m * cos(off * .pi / 180), across = m * sin(off * .pi / 180)
                        inWay = along > 0 && along <= Self.lookAhead && abs(across) < Self.clearance
                        g.state = .ahead
                    } else {
                        inWay = m <= Self.hazardNear
                        g.state = .ahead
                    }
                    g.steer = off.map { d -> Guidance.Side in d >= 0 ? .left : .right }
                    if g.leaving { g.steer = nil }
                    guard inWay else {
                        if let w = was, w.state == .ahead || w.state == .inside {
                            toldPlace[h.hint.id] = nil
                            g.state = .clear
                            g.cue = .clear
                            endCue = g
                        }
                        continue
                    }
                    if g.state == .inside {
                        // leaving it: said once, not again every insideAgain (dwp #208)
                        if was?.state != .inside || (!g.leaving && t - was!.at >= Self.insideAgain) { g.cue = .inside }
                    } else if was == nil || was!.state == .clear || t - was!.at >= Self.aheadAgain {
                        g.cue = .ahead
                    }
                    avoid.append(g)
                }
            }
        }
        if let e = endCue { ended = (e, t) }
        let pick = avoid.max { a, b in
            (a.state == .inside ? 1 : 0, -a.meters) < (b.state == .inside ? 1 : 0, -b.meters)
        } ?? go
        var out = pick
        if out == nil, let e = ended, t - e.at < Self.endShows { out = e.guide }
        // what to say now: the page's own cue, else a place just reached or got clear of
        var cue = pick?.cue != nil ? pick : endCue
        if let c = cue?.cue, let q = lastPlaceCue, t - q < Self.quiet, c != .reached, c != .inside {
            cue = nil  // held back: said once the gap is up, if it still holds
        }
        if let s = cue, let c = s.cue {
            lastPlaceCue = t
            if c == .reached || c == .clear {
                toldPlace[s.hint.id] = nil
            } else {
                toldPlace[s.hint.id] = (state: s.state, turning: s.turning, at: t)
            }
        }
        say = cue
        out?.cue = nil
        lastShown = out
        return out
    }

    /// What to cue at t, if anything: a hint when it first shows (its words),
    /// then again every `again` seconds while it fills the screen, or every
    /// `nag` seconds saying to look while it waits for its acknowledgement.
    public mutating func due(t: Double, lat: Double?, lon: Double?, accuracy: Double? = nil) -> HintNow? {
        guard var n = now(t: t, lat: lat, lon: lon, accuracy: accuracy), n.full, let h = held[n.hint.id] else { return nil }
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
