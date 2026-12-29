import Foundation

// What a run starts as (2026-12-29, Dustin: "keep things configured by
// default to what's most common"): the rider's usual activity and
// downwind at the beach they're starting from, from their own runs. A
// change on the start screen is for that run only, unless the beach has no
// clear usual: then the last pick there stands until a newer run. Live
// isn't remembered at all: every run starts live. Shared cases:
// testcases/run-habits.json (RunHabits.kt is the Android copy).

/// What a rider rides from one start beach, from their runs.csv.
public struct BeachHabit: Codable, Sendable, Equatable {
    /// What most of their latest runs from there were, if one clearly was.
    public var usual: ActivityChoice?
    /// Their newest run from there, and when it started (epoch seconds).
    public var latest: ActivityChoice
    public var t: Double

    public init(usual: ActivityChoice?, latest: ActivityChoice, t: Double) {
        self.usual = usual
        self.latest = latest
        self.t = t
    }
}

/// A pick on the start screen at a beach, and when (epoch seconds).
public struct HabitPick: Codable, Sendable, Equatable {
    public var choice: ActivityChoice
    public var t: Double

    public init(choice: ActivityChoice, t: Double) {
        self.choice = choice
        self.t = t
    }
}

public enum RunHabits {
    /// How many of the latest runs from a beach count.
    public static let recent = 20
    /// The share of those one activity needs to be the usual.
    public static let clear = 2.0 / 3.0

    public struct Ran: Sendable {
        public var t: Double
        public var beach: String
        public var choice: ActivityChoice

        public init(t: Double, beach: String, choice: ActivityChoice) {
            self.t = t
            self.beach = beach
            self.choice = choice
        }
    }

    /// Each start beach's habit, from the rider's runs.
    public static func habits(_ runs: [Ran]) -> [String: BeachHabit] {
        Dictionary(grouping: runs, by: \.beach).mapValues { rs in
            let latest = rs.sorted { $0.t > $1.t }.prefix(recent)
            var n: [ActivityChoice: Int] = [:]
            for r in latest { n[r.choice, default: 0] += 1 }
            // Over half, so there's never a tie.
            let usual = n.first { Double($0.value) >= clear * Double(latest.count) - 1e-9 }?.key
            return BeachHabit(usual: usual, latest: latest.first!.choice, t: latest.first!.t)
        }
    }

    /// What a run from a beach starts as: its usual; else the newer of
    /// the last pick there and the newest run from there; nil with
    /// neither (the caller keeps the last pick anywhere).
    public static func choice(_ habit: BeachHabit?, pick: HabitPick?) -> ActivityChoice? {
        if let u = habit?.usual { return u }
        switch (habit, pick) {
        case let (h?, p?): return p.t >= h.t ? p.choice : h.latest
        case let (h?, nil): return h.latest
        case let (nil, p?): return p.choice
        case (nil, nil): return nil
        }
    }

    // MARK: - Kept on the device

    static let key = "activityPicks"
    static let historyKey = "activityHistory"

    public static func get(_ start: String, defaults: UserDefaults = .standard) -> ActivityChoice? {
        choice(history(defaults)[start], pick: picks(defaults)[start])
    }

    /// A pick on the start screen at a beach, as of now.
    public static func set(_ c: ActivityChoice, for start: String, defaults: UserDefaults = .standard,
                           now: Double = Date().timeIntervalSince1970) {
        var m = picks(defaults)
        m[start] = HabitPick(choice: c, t: now)
        if let data = try? JSONEncoder().encode(m) { defaults.set(data, forKey: key) }
    }

    /// The rider's habits (Gear.habits), from runs.csv on the phone, sent on to the watch.
    public static func setHistory(_ h: [String: BeachHabit]?, defaults: UserDefaults = .standard) {
        guard let h, let data = try? JSONEncoder().encode(h) else { return }
        defaults.set(data, forKey: historyKey)
    }

    public static func history(_ defaults: UserDefaults = .standard) -> [String: BeachHabit] {
        defaults.data(forKey: historyKey).flatMap { try? JSONDecoder().decode([String: BeachHabit].self, from: $0) } ?? [:]
    }

    static func picks(_ defaults: UserDefaults) -> [String: HabitPick] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: HabitPick].self, from: $0) } ?? [:]
    }
}
