import Foundation

// What a run is (dwp #92/#100): the activity, whether it was a downwinder,
// and the gear the start screen guesses for it. The activities come from
// runs/activities.csv (the activities table) and the rider's gear from
// runs/rider=<r>/gear.csv, both published by db/publish; the built-in list
// below covers the time before the phone has fetched them.

/// One activity, as db/schema.sql's activities table has it.
public struct Activity: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// What dwlist.activity holds and the GPX's <type> says, e.g. "sup_foil".
    public var slug: String
    /// As people see it, e.g. "SUP foil".
    public var name: String
    /// The Health workout word: paddle, sail, surf or water.
    public var health: String?
    /// The gear kinds it takes, in the Equipment pages' tab order
    /// (gear_kinds.rank), e.g. ["foil", "tail", "board", "wing"].
    public var kinds: [String]
    /// What the Equipment tabs call each kind, kind -> "Foils"
    /// (activities.csv's kind_names, dwp #187); nil before it had them.
    public var kindNames: [String: String]?

    public var id: String { slug }

    public init(slug: String, name: String, health: String? = nil, kinds: [String] = [],
                kindNames: [String: String]? = nil) {
        self.slug = slug
        self.name = name
        self.health = health
        self.kinds = kinds
        self.kindNames = kindNames
    }

    /// The everyday one: a SUP foil (and a downwinder, by default).
    public static let defaultSlug = "sup_foil"

    /// db/schema.sql's seed rows, until activities.csv has been fetched.
    public static let builtIn: [Activity] = [
        Activity(slug: "sup_foil", name: "SUP foil", health: "paddle", kinds: ["foil", "tail", "board"]),
        Activity(slug: "prone", name: "Prone paddle", health: "paddle", kinds: ["foil", "tail", "board"]),
        Activity(slug: "wing", name: "Wing", health: "sail", kinds: ["foil", "tail", "board", "wing"]),
        Activity(slug: "parawing", name: "Parawing", health: "sail", kinds: ["foil", "tail", "board", "parawing"]),
        Activity(slug: "kite", name: "Kite", health: "water", kinds: ["foil", "tail", "board", "kite"]),
        Activity(slug: "foildrive", name: "Foil drive", health: "paddle", kinds: ["foil", "tail", "board"]),
        Activity(slug: "sup", name: "SUP", health: "paddle", kinds: ["board"]),
    ]

    /// From activities.csv (slug, name, health, kinds and kind_names:
    /// comma separated in one quoted field each), SUP foil first and the
    /// rest in the file's order.
    /// Empty or unreadable: the built-in list.
    public static func from(csv: String) -> [Activity] {
        let rows = CSV.parse(csv)
        guard let head = rows.first, let s = head.firstIndex(of: "slug") else { return builtIn }
        let n = head.firstIndex(of: "name"), h = head.firstIndex(of: "health"), k = head.firstIndex(of: "kinds")
        let kn = head.firstIndex(of: "kind_names")
        func cell(_ row: [String], _ i: Int?) -> String? {
            i.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let out = rows.dropFirst().compactMap { row -> Activity? in
            guard let slug = cell(row, s) else { return nil }
            func list(_ i: Int?) -> [String] {
                (cell(row, i) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            let kinds = list(k), names = list(kn)
            return Activity(slug: slug, name: cell(row, n) ?? slug, health: cell(row, h), kinds: kinds,
                            kindNames: names.count == kinds.count ? Dictionary(zip(kinds, names), uniquingKeysWith: { a, _ in a }) : nil)
        }
        guard !out.isEmpty else { return builtIn }
        return out.filter { $0.slug == defaultSlug } + out.filter { $0.slug != defaultSlug }
    }

    /// The activity slug names in list, else one made up from the slug (an
    /// activity the phone hasn't heard of yet keeps working).
    public static func find(_ slug: String?, in list: [Activity]) -> Activity {
        let slug = slug ?? defaultSlug
        return list.first { $0.slug == slug } ?? builtIn.first { $0.slug == slug }
            ?? Activity(slug: slug, name: slug.replacingOccurrences(of: "_", with: " ").capitalized)
    }

    /// Its gear kinds in the order the start screen shows them: what's
    /// special to it (wing, kite, ...) first, then foil, its tail, then board.
    public var shownKinds: [String] {
        let rank = ["foil": 1, "tail": 2, "board": 3]
        return kinds.sorted { (rank[$0] ?? 0, $0) < (rank[$1] ?? 0, $1) }
    }
}

/// What the run is: an activity and whether it's a downwinder. The start
/// screen shows the two folded into one line.
public struct ActivityChoice: Codable, Sendable, Equatable, Hashable {
    public var slug: String
    public var downwind: Bool

    public init(slug: String = Activity.defaultSlug, downwind: Bool = true) {
        self.slug = slug
        self.downwind = downwind
    }

    /// "SUP foil downwind", or just "Wing" for one that isn't.
    public func label(_ list: [Activity]) -> String {
        let name = Activity.find(slug, in: list).name
        return downwind ? "\(name) downwind" : name
    }
}

/// One piece of a rider's gear, from their gear.csv.
public struct GearItem: Codable, Sendable, Equatable, Hashable {
    public var kind: String
    public var name: String
    public var retired: Bool
    /// The activities it's been ridden for.
    public var activities: [String]
    /// The activities it's for (gear.csv's "for", the bot's !gearfor, dwp
    /// #117): the pickers offer it only for these. Empty: every activity.
    public var only: [String]
    /// How many runs took it, and the latest one's start (epoch seconds), from gear.csv.
    public var runs: Int
    public var last: Double?

    public init(kind: String, name: String, retired: Bool = false, activities: [String] = [],
                only: [String] = [], runs: Int = 0, last: Double? = nil) {
        self.kind = kind
        self.name = name
        self.retired = retired
        self.activities = activities
        self.only = only
        self.runs = runs
        self.last = last
    }

    /// Whether the pickers offer it for activity.
    public func isFor(_ activity: String) -> Bool { only.isEmpty || only.contains(activity) }

    private enum CodingKeys: String, CodingKey { case kind, name, retired, activities, only, runs, last }

    // A list saved before "only" existed still reads: for every activity.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        retired = try c.decodeIfPresent(Bool.self, forKey: .retired) ?? false
        activities = try c.decodeIfPresent([String].self, forKey: .activities) ?? []
        only = try c.decodeIfPresent([String].self, forKey: .only) ?? []
        runs = try c.decodeIfPresent(Int.self, forKey: .runs) ?? 0
        last = try c.decodeIfPresent(Double.self, forKey: .last)
    }
}

/// A rider's gear, every kind: what the start screen's gear pickers offer.
public struct GearList: Codable, Sendable, Equatable {
    public var items: [GearItem]

    public init(items: [GearItem] = []) {
        self.items = items
    }

    public var isEmpty: Bool { items.isEmpty }

    /// From gear.csv (db/export-lists.sql: kind, name, retired, runs,
    /// last_ts, activities, for), in its order: most recently ridden first.
    public static func from(csv: String) -> GearList {
        let rows = CSV.parse(csv)
        guard let head = rows.first, let k = head.firstIndex(of: "kind"), let n = head.firstIndex(of: "name") else {
            return GearList()
        }
        let r = head.firstIndex(of: "retired"), a = head.firstIndex(of: "activities"), f = head.firstIndex(of: "for")
        let nr = head.firstIndex(of: "runs"), lt = head.firstIndex(of: "last_ts")
        func cell(_ row: [String], _ i: Int?) -> String {
            i.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? ""
        }
        let items = rows.dropFirst().compactMap { row -> GearItem? in
            let kind = cell(row, k).lowercased(), name = cell(row, n)
            guard !kind.isEmpty, !name.isEmpty, !GearName.isUnspecified(name), name.lowercased() != "unknown" else {
                return nil
            }
            return GearItem(kind: kind, name: name, retired: cell(row, r).lowercased() == "true",
                            activities: cell(row, a).split(separator: ",").map(String.init),
                            only: cell(row, f).split(separator: ",").map(String.init),
                            runs: Int(Double(cell(row, nr)) ?? 0), last: Double(cell(row, lt)))
        }
        return GearList(items: items)
    }

    /// Before gear.csv is out: the foils and boards from runs.csv, as if
    /// every one of them was a SUP foil's.
    public static func from(gear: Gear) -> GearList {
        func items(_ names: [String], _ kind: String) -> [GearItem] {
            names.map { GearItem(kind: kind, name: $0, activities: [Activity.defaultSlug]) }
        }
        return GearList(items: items(gear.foils, "foil") + items(gear.boards, "board"))
    }

    /// The names of kind to offer for activity: every piece of that kind
    /// that isn't retired and is for it (dwp #117), what's been ridden for
    /// the activity first (most recent first), then the rest.
    public func names(kind: String, for activity: String) -> [String] {
        let mine = items.filter { $0.kind == kind && !$0.retired && $0.isFor(activity) }
        let used = mine.filter { $0.activities.contains(activity) }
        return (used + mine.filter { !$0.activities.contains(activity) }).map(\.name)
    }
}

/// The gear picked for each kind (kind -> name; GearName.unspecified for
/// none yet), and the start screen's one-line summary of it.
public enum GearPicks {
    /// "5m · ART 999 · Kalama 85" in the activity's order, nil when nothing
    /// is picked (the start screen then says "Gear").
    public static func summary(_ picks: [String: String], for activity: Activity) -> String? {
        let names = activity.shownKinds.compactMap { picks[$0] }.filter(isName).map { GearName.shown($0) }
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    /// A pick that names gear: not Unspecified, and not a new one still
    /// without a name.
    public static func isName(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !GearName.isUnspecified(t) && t != "new"
    }

    /// The picks to record: each of activity's kinds, Unspecified where
    /// nothing (or a nameless new one) was picked.
    public static func final(_ picks: [String: String], for activity: Activity) -> [String: String] {
        Dictionary(uniqueKeysWithValues: activity.kinds.map { k in
            (k, picks[k].flatMap { isName($0) ? $0.trimmingCharacters(in: .whitespaces) : nil } ?? GearName.unspecified)
        })
    }

    /// The guess for each of activity's kinds: the last one used for that
    /// activity at spot, else for that activity anywhere, else the most
    /// recent of that kind ridden for it. `remembered` reads what the
    /// start screen saved (GearMemory.key).
    public static func guess(for activity: Activity, spot: String?, gear: GearList,
                             remembered: (String) -> String?) -> [String: String] {
        var out: [String: String] = [:]
        for kind in activity.kinds {
            let names = gear.names(kind: kind, for: activity.slug)
            let r = [GearMemory.key(activity.slug, kind, spot), GearMemory.key(activity.slug, kind, nil)]
                .lazy.compactMap(remembered).first
            if let r { out[kind] = r } else if let first = names.first, gear.items.contains(where: {
                $0.name == first && $0.kind == kind && $0.activities.contains(activity.slug)
            }) { out[kind] = first }
        }
        return out
    }
}

/// Where the start screen keeps what was last used: one key per activity,
/// gear kind and spot (and one per activity and kind for anywhere).
public enum GearMemory {
    public static func key(_ activity: String, _ kind: String, _ spot: String?) -> String {
        "gear-\(activity)-\(kind)-\(spot ?? "any")"
    }

    /// The saves for picks made at spot: each kind's name, at the spot and
    /// anywhere. Unspecified isn't remembered: it's for a one-off.
    public static func saves(_ picks: [String: String], activity: String, spot: String?) -> [(String, String)] {
        picks.filter { !GearName.isUnspecified($0.value) && !$0.value.isEmpty && !$0.value.hasPrefix("new ") }
            .sorted { $0.key < $1.key }
            .flatMap { kind, name in [(key(activity, kind, spot), name), (key(activity, kind, nil), name)] }
    }
}

extension RunHeader {
    /// What the run is: the activity, Downwind, and the picks (from
    /// GearPicks.final): foil and board in their own fields, the rest in gear.
    public mutating func set(_ choice: ActivityChoice, gear picks: [String: String]) {
        activity = choice.slug
        downwind = choice.downwind
        foil = picks["foil"]
        board = picks["board"]
        let extra = picks.filter { $0.key != "foil" && $0.key != "board" }
        gear = extra.isEmpty ? nil : extra
    }
}
