import Foundation

// Queued from/to edits (dwp #175, live/API.md "Edits"): every change to a
// run or to the rider's gear is an Edit, kept in an outbox and sent until
// dwp-api acks it. Each says what the field was when the rider asked
// (from) and what it's to be (to); the bot applies it only if the field is
// still from, so an edit can be sent any number of times and late.
// The app (Phone/Edits.swift) sends them; this is the part with no network.
// Android: apps/android/shared/.../feed/Edits.kt.

/// JSON, as an edit's from and to carry it.
public enum EditValue: Codable, Sendable, Equatable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([EditValue])
    case object([String: EditValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([EditValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: EditValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// A name, or null for none.
    public static func name(_ s: String?) -> EditValue { s.map(EditValue.string) ?? .null }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var object: [String: EditValue]? { if case .object(let o) = self { o } else { nil } }
    public var number: Double? { if case .number(let n) = self { n } else { nil } }
}

/// What an edit is of: a run (with its id), the rider's gear, or the rider.
public enum EditSubject: String, Codable, Sendable, Equatable {
    case run, gear, rider

    /// For an edit that doesn't say (one an older build kept, or a server's
    /// from before edits said), as dwp-api's impliedSubject has it.
    public static func implied(run: String?, field: String) -> EditSubject {
        if run != nil { return .run }
        return field.prefix { $0 != ":" } == "gear-item" ? .gear : .rider
    }
}

/// One edit, as the device keeps and sends it.
public struct Edit: Codable, Sendable, Equatable, Identifiable {
    /// Made when the rider asks: sending it again changes nothing.
    public var id: String
    /// What it's of; a run's edit has the run's id, the others none.
    public var subject: EditSubject
    /// The run's id; nil unless subject is run.
    public var run: String?
    public var field: String
    /// What the field was. nil: the device can't know (a run's wing, which
    /// runs.csv doesn't carry), so the edit applies whatever it is.
    public var from: EditValue?
    public var to: EditValue
    /// When the rider asked, epoch seconds.
    public var made: Double

    public init(id: String = UUID().uuidString.lowercased(), subject: EditSubject, run: String?, field: String,
                from: EditValue?, to: EditValue, made: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.subject = subject
        self.run = run
        self.field = field
        self.from = from
        self.to = to
        self.made = made
    }

    enum CodingKeys: String, CodingKey { case id, subject, run, field, from, to, made }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        run = try c.decodeIfPresent(String.self, forKey: .run)
        field = try c.decode(String.self, forKey: .field)
        // an outbox an older build kept doesn't say
        subject = try c.decodeIfPresent(EditSubject.self, forKey: .subject) ?? .implied(run: run, field: field)
        // a from that's there and null is a value (no gear); one that isn't there is "can't know"
        from = try c.contains(.from) ? c.decode(EditValue.self, forKey: .from) : nil
        to = try c.decode(EditValue.self, forKey: .to)
        made = try c.decode(Double.self, forKey: .made)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(subject, forKey: .subject)
        try c.encodeIfPresent(run, forKey: .run)
        try c.encode(field, forKey: .field)
        if let from { try c.encode(from, forKey: .from) }
        try c.encode(to, forKey: .to)
        try c.encode(made, forKey: .made)
    }

    // MARK: The fields

    /// The run's activity (a slug) or downwind (true/false).
    public static func activity(run: String, from: String?, to: String) -> Edit {
        Edit(subject: .run, run: run, field: "activity", from: from.map(EditValue.string), to: .string(to))
    }

    public static func downwind(run: String, from: Bool, to: Bool) -> Edit {
        Edit(subject: .run, run: run, field: "downwind", from: .bool(from), to: .bool(to))
    }

    /// The run's gear of a kind: a name, or nil for none. from nil when the
    /// published files don't say (kinds other than foil, board, tail).
    public static func gear(run: String, kind: String, from: EditValue?, to: String?) -> Edit {
        Edit(subject: .run, run: run, field: "gear:\(kind)", from: from, to: .name(to))
    }

    /// The run's trim: its kept part's ends, nil for an end not trimmed.
    public static func trim(run: String, from: (start: Double?, end: Double?), to: (start: Double?, end: Double?)?) -> Edit {
        Edit(subject: .run, run: run, field: "trim", from: ends(from), to: to.map(ends) ?? .null)
    }

    /// Trimmed again where it starts or ends on land.
    public static func autoTrim(run: String, from: (start: Double?, end: Double?)) -> Edit {
        Edit(subject: .run, run: run, field: "trim", from: ends(from), to: .string("auto"))
    }

    private static func ends(_ e: (start: Double?, end: Double?)) -> EditValue {
        .object(["start": e.start.map(EditValue.number) ?? .null, "end": e.end.map(EditValue.number) ?? .null])
    }

    /// The reading at time at (epoch seconds) left out of the top speed, or put back.
    public static func glitch(run: String, at: Double, dropped: Bool) -> Edit {
        Edit(subject: .run, run: run, field: "glitch:\(Int(at.rounded()))", from: .bool(!dropped), to: .bool(dropped))
    }

    /// The run deleted (true) or brought back (false): bringing it back
    /// imports its upload again, as a new run (live/API.md, deleted).
    public static func deleted(run: String, _ deleted: Bool) -> Edit {
        Edit(subject: .run, run: run, field: "deleted", from: .bool(!deleted), to: .bool(deleted))
    }

    /// Characters in a rider's name, as the bot keeps it (bot/common.py NAME_MAX).
    public static let nameMax = 60

    /// The rider's name (dwp #213), as written: from is the one the site
    /// has now (SiteRider.named), to the one asked for; nil or blank for
    /// none, so the username is shown. Trimmed, nothing else changed.
    public static func riderName(from: String?, to: String?) -> Edit {
        func clean(_ s: String?) -> EditValue {
            .name(s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 })
        }
        return Edit(subject: .rider, run: nil, field: "name", from: clean(from), to: clean(to))
    }

    /// A piece of the rider's gear: from nil for a new one. Only the keys
    /// that change go in to (and name in from, which says which it is).
    public static func gearItem(kind: String, from: GearItem?, name: String?, retired: Bool?, only: [String]?) -> Edit {
        var to: [String: EditValue] = [:]
        if let name { to["name"] = .string(name) }
        if let retired { to["retired"] = .bool(retired) }
        if let only { to["for"] = .array(only.map(EditValue.string)) }
        let was: EditValue = from.map { g in
            var o: [String: EditValue] = ["name": .string(g.name)]
            if retired != nil { o["retired"] = .bool(g.retired) }
            if only != nil { o["for"] = .array(g.only.map(EditValue.string)) }
            return .object(o)
        } ?? .null
        if from == nil {
            to["retired"] = to["retired"] ?? .bool(false)
            to["for"] = to["for"] ?? .array([])
        }
        return Edit(subject: .gear, run: nil, field: "gear-item:\(kind)", from: was, to: .object(to))
    }
}

/// What dwp-api says of an edit (the state's edits).
public struct SentEdit: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var run: String?
    public var field: String
    public var from: EditValue?
    public var to: EditValue
    public var made: Double
    public var received: Double
    /// queued, applied, same, conflict, refused or failed.
    public var state: String
    /// For a conflict: what the field is.
    public var current: EditValue?
    public var why: String?
    public var done: Double?
    /// This device sent it.
    public var mine: Bool

    public init(id: String, run: String?, field: String, from: EditValue?, to: EditValue, made: Double,
                received: Double, state: String, current: EditValue? = nil, why: String? = nil,
                done: Double? = nil, mine: Bool = true) {
        self.id = id
        self.run = run
        self.field = field
        self.from = from
        self.to = to
        self.made = made
        self.received = received
        self.state = state
        self.current = current
        self.why = why
        self.done = done
        self.mine = mine
    }

    /// It came to nothing: the change isn't (or won't be) there.
    public var undone: Bool { ["conflict", "refused", "failed"].contains(state) }
}

/// The outbox, and what dwp-api last said of the rider's edits.
public struct EditLog: Codable, Sendable, Equatable {
    /// Not yet acked, oldest first.
    public var outbox: [Edit] = []
    /// Refused by dwp-api itself (not by the bot), by id: why.
    public var refused: [String: String] = [:]
    /// The state's edits, newest first.
    public var sent: [SentEdit] = []

    public init() {}

    /// Batches as dwp-api takes them.
    public static let batch = 50

    public mutating func add(_ edits: [Edit]) { outbox += edits }

    /// The next batch to send.
    public var next: [Edit] { Array(outbox.prefix(Self.batch)) }

    /// An answer: acked and refused ones leave the outbox; the state's
    /// edits, when it had them, replace what was known.
    public mutating func took(acked: [String], refused: [(id: String, why: String)], sent: [SentEdit]?) {
        let gone = Set(acked).union(refused.map(\.id))
        outbox.removeAll { gone.contains($0.id) }
        for r in refused { self.refused[r.id] = r.why }
        if let sent { self.sent = sent }
    }

    /// Whether an edit hasn't been settled yet: not sent, or the server still has it queued
    /// (one to a run the server hasn't imported, dwp #176, waits there till it has).
    public func open(_ id: String?) -> Bool {
        guard let id else { return false }
        return outbox.contains { $0.id == id } || sent.first { $0.id == id }?.state == "queued"
    }

    /// Whether an edit came to nothing, so what it changes shouldn't be shown.
    public func undone(_ id: String?) -> Bool {
        guard let id else { return false }
        return refused[id] != nil || sent.first { $0.id == id }?.undone == true
    }

    /// The name the rider asked for that the server hasn't settled yet (dwp
    /// #213), to show over the site's until it has: .some(nil) for none;
    /// nil when no name edit is open.
    public var askedName: String?? {
        let open = outbox.last { $0.field == "name" }?.to
            ?? sent.first { $0.field == "name" && $0.state == "queued" }?.to
        guard let open else { return nil }
        return .some(open.string)
    }

    /// One line per edit for the Edits list: waiting first, then dwp-api's.
    public var rows: [EditRow] {
        let all = outbox.reversed().map { EditRow(edit: $0, state: "waiting", current: nil, why: refused[$0.id], mine: true) }
            + sent.map { EditRow(edit: Edit(id: $0.id, subject: .implied(run: $0.run, field: $0.field), run: $0.run, field: $0.field, from: $0.from, to: $0.to, made: $0.made),
                                 state: $0.state, current: $0.current, why: $0.why, mine: $0.mine) }
        return EditRow.marked(all)
    }
}

/// An edit as the Edits list shows it.
public struct EditRow: Sendable, Equatable, Identifiable {
    public var edit: Edit
    /// waiting (not sent yet), queued, applied, same, conflict, refused, failed.
    public var state: String
    public var current: EditValue?
    public var why: String?
    public var mine: Bool
    /// A conflict a later edit of the same field of the same run (waiting,
    /// queued, done or already so) has taken the place of: nothing to do.
    public var replaced: Bool = false
    public var id: String { edit.id }

    /// rows with replaced set (testcases/edit-rows.json).
    public static func marked(_ rows: [EditRow]) -> [EditRow] {
        let still: Set<String> = ["waiting", "queued", "applied", "same"]
        return rows.map { r in
            var r = r
            r.replaced = r.state == "conflict" && rows.contains { o in
                o.id != r.id && o.edit.field == r.edit.field && o.edit.run == r.edit.run
                    && o.edit.made > r.edit.made && still.contains(o.state)
            }
            return r
        }
    }

    /// What it changes, in words: "Foil: Orca 685 → Spitfire 1180".
    public var what: String {
        let f = edit.field
        let (name, of) = f.contains(":") ? (String(f.prefix { $0 != ":" }), String(f.drop { $0 != ":" }.dropFirst())) : (f, "")
        switch name {
        case "activity": return "Activity: \(Self.text(edit.from)) → \(Self.text(edit.to))"
        case "downwind": return edit.to.bool == true ? "Downwind" : "Not downwind"
        case "gear": return "\(of.capitalized): \(Self.text(edit.from)) → \(Self.text(edit.to))"
        case "trim": return edit.to.string == "auto" ? "Auto trim" : edit.to == .null ? "Undo trim" : "Trim"
        case "glitch": return edit.to.bool == true ? "Drop a top speed reading" : "Put back a top speed reading"
        case "split": return "Split"
        case "join": return "Join"
        case "deleted": return edit.to.bool == true ? "Delete the run" : "Bring the run back"
        case "name": return "Name: \(Self.text(edit.from)) → \(Self.text(edit.to))"
        case "pin": return PinEdits.what(edit)
        case "gear-item":
            let to = edit.to.object ?? [:]
            let was = edit.from?.object?["name"]?.string
            if edit.from == .null || edit.from == nil { return "New \(of): \(to["name"]?.string ?? "")" }
            var parts: [String] = []
            if let n = to["name"]?.string, n != was { parts.append("renamed \(n)") }
            if let r = to["retired"]?.bool { parts.append(r ? "retired" : "back in use") }
            if to["for"] != nil { parts.append("what it's for") }
            return "\(was ?? of.capitalized): " + parts.joined(separator: ", ")
        default: return f
        }
    }

    /// How it went, in words.
    public var outcome: String {
        switch state {
        case "waiting": why.map { "Not sent: \($0)" } ?? "Waiting to send"
        case "queued": "Sent, waiting for the server"
        case "applied": "Done"
        case "same": "Already that"
        case "conflict": replaced ? "Replaced by a later edit"
            : "Not changed: it's \(edit.field.hasPrefix("pin:") ? PinEdits.now(current) : Self.text(current)) now"
        case "refused": "Not done" + (why.map { ": \($0)" } ?? "")
        case "failed": "Failed" + (why.map { ": \($0)" } ?? "")
        default: state
        }
    }

    private static func text(_ v: EditValue?) -> String {
        switch v {
        case nil: "?"
        case .null?: "none"
        case .string(let s)?: s
        case .bool(let b)?: b ? "yes" : "no"
        case .number(let n)?: String(Int(n))
        case .array(let a)?: a.compactMap(\.string).joined(separator: ", ")
        case .object(let o)?: o["name"]?.string ?? "…"
        }
    }

    /// The edit to send for "Use mine" on a conflict: the same change, from what it is now.
    public var again: Edit? {
        guard state == "conflict", !replaced else { return nil }
        return Edit(subject: edit.subject, run: edit.run, field: edit.field, from: current ?? .null, to: edit.to)
    }
}

/// A run this device deleted, kept for `keep` so it can be brought back
/// (Restore on the You page: the deleted edit to false, which imports its
/// upload again). What the list shows is kept with it, since the run is
/// gone from runs.csv once the delete is published.
/// Android: apps/android/shared/.../feed/Edits.kt DeletedRun.
public struct DeletedRun: Codable, Sendable, Equatable, Identifiable {
    public var run: String
    public var start: Date
    public var title: String
    public var distanceKm: Double
    public var durationSec: Double
    /// When it was deleted, epoch seconds.
    public var at: Double
    /// The delete's edit, so one that came to nothing stops hiding the run.
    public var edit: String
    public var id: String { run }

    public init(run: String, start: Date, title: String, distanceKm: Double, durationSec: Double, at: Double, edit: String) {
        self.run = run
        self.start = start
        self.title = title
        self.distanceKm = distanceKm
        self.durationSec = durationSec
        self.at = at
        self.edit = edit
    }

    /// 30 days.
    public static let keep: Double = 30 * 86400

    /// Those still kept at now whose delete didn't come to nothing, newest first.
    public static func live(_ runs: [DeletedRun], now: Double, undone: (String) -> Bool = { _ in false }) -> [DeletedRun] {
        runs.filter { now - $0.at < keep && !undone($0.edit) }.sorted { $0.at > $1.at }
    }
}
