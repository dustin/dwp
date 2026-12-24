import Foundation

// Changing a finished run's activity, downwind and gear from the phone
// (the run page's and a done upload's Edit run sheet). Each change is a
// queued edit (dwp #175, Edits.swift): kind is a gear kind, or "activity"
// (a slug) or "downwind" ("true"/"false"). The phone shows a change at once
// and keeps it on top of runs.csv for an hour, as the site does, unless
// the edit comes to nothing.
// Android: apps/android/shared/.../feed/RunEdit.kt.

/// One change asked for on a run.
public struct RunEdit: Codable, Sendable, Equatable {
    public var run: String
    /// A gear kind, "activity" or "downwind".
    public var kind: String
    public var value: String
    /// When it was asked for, epoch seconds.
    public var asked: Double
    /// The queued edit it is (dwp #175), to drop it if that comes to nothing.
    public var id: String?

    public init(run: String, kind: String, value: String, asked: Double, id: String? = nil) {
        self.run = run
        self.kind = kind
        self.value = value
        self.asked = asked
        self.id = id
    }

    /// How long a change shows before runs.csv is trusted again.
    public static let keep: Double = 3600

    /// The edits still shown at now, the latest per run and kind.
    /// Kept while open too (not settled yet: an edit made offline shows until it's applied, dwp #176).
    public static func live(_ edits: [RunEdit], now: Double, open: (String?) -> Bool = { _ in false }) -> [RunEdit] {
        var out: [String: RunEdit] = [:]
        for e in edits where now - e.asked < keep || open(e.id) { out[e.run + "\u{0}" + e.kind] = e }
        return out.values.sorted { $0.asked < $1.asked }
    }

    /// run with its changes on top. Gear kinds the summary doesn't carry
    /// (a wing, say) don't show on it.
    public static func apply(_ edits: [RunEdit], to run: RunSummary) -> RunSummary {
        var r = run
        for e in edits where e.run == run.id {
            let gear: String? = GearName.isUnspecified(e.value) ? nil
                : e.value.hasPrefix("new ") ? String(e.value.dropFirst(4)) : e.value
            switch e.kind {
            case "activity": r.activity = e.value
            case "downwind": r.downwind = e.value == "true"
            case "foil": r.foil = gear
            case "board": r.board = gear
            case "tail": r.tail = gear
            default: break
            }
        }
        return r
    }

    /// The run's gear of kind as published (nil: none, or not published).
    public static func current(_ run: RunSummary, kind: String) -> String? {
        switch kind {
        case "foil": run.foil
        case "board": run.board
        case "tail": run.tail
        default: nil
        }
    }

    /// Whether runs.csv carries this kind for every run, so nil means none.
    public static func published(_ kind: String) -> Bool { ["foil", "board", "tail"].contains(kind) }
}

extension GearList {
    /// What a picker offers for kind on an activity: the rider's gear that's
    /// for it (gear.csv's "for", !gearfor), not retired, ridden for it
    /// first, with keeping (the run's or upload's own) on top when it's a
    /// name that isn't among them, so a picker always shows what's there.
    /// With no gear of that kind known yet, fallback (runs.csv's names).
    public func options(kind: String, for activity: String?, keeping: String? = nil,
                        fallback: [String] = []) -> [String] {
        let known = items.contains { $0.kind == kind }
        let names = known ? self.names(kind: kind, for: activity ?? Activity.defaultSlug) : fallback
        guard let k = keeping?.trimmingCharacters(in: .whitespaces), !k.isEmpty, !GearName.isUnspecified(k),
              !k.hasPrefix("new "), !names.contains(k) else { return names }
        return [k] + names
    }
}
