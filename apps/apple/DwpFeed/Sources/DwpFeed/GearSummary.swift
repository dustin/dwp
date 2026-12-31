import Foundation

// The Equipment pages on the phone (dwp #107): the site's foils and boards
// pages, from summary.json's gear (db/app-json.mjs with the web's
// gear-stats.js), shown as publish worked them out. Which cards apply,
// their order and how a value reads are here; the sums are publish's.
// Adding, renaming and retiring gear goes to dwp-api (/app/gear) and
// shows at once (GearEdit) until gear.csv has it.
// Mirrors apps/android/shared/.../feed/GearSummary.kt.

/** A best-of number and the run that set it. */
public struct GearBest: Sendable, Equatable {
    public var value: Double
    public var runId: String
}

/** One set of runs' numbers: the page's totals, or one foil's or board's. */
public struct GearStats: Sendable, Equatable {
    public var sessions = 0
    public var time = 0.0
    public var dist = 0.0
    public var paddleUps = 0
    public var avgSpeed: Double?
    public var pctOnFoil: Double?
    public var foilTime = 0.0
    public var foilDist = 0.0
    public var foilSpeed: Double?
    public var avgHr: Double?
    /// Keyed by summary.json's names: best_foil_speed, min_hr, min_avg_hr,
    /// max_speed, best_km, longest_seg, longest_run, max_dist.
    public var bests: [String: GearBest] = [:]
    /// Epoch seconds.
    public var first: Double?
    public var last: Double?

    public init() {}

    static func from(_ o: [String: Any]) -> GearStats {
        var s = GearStats()
        func num(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        s.sessions = Int(num("sessions") ?? 0)
        s.time = num("time") ?? 0
        s.dist = num("dist") ?? 0
        s.paddleUps = Int(num("paddle_ups") ?? 0)
        s.avgSpeed = num("avg_speed")
        s.pctOnFoil = num("pct_on_foil")
        s.foilTime = num("foil_time") ?? 0
        s.foilDist = num("foil_dist") ?? 0
        s.foilSpeed = num("foil_speed")
        s.avgHr = num("avg_hr")
        s.first = num("first")
        s.last = num("last")
        for k in GearCard.bestKeys {
            if let b = o[k] as? [String: Any], let v = (b["v"] as? NSNumber)?.doubleValue, let id = b["id"] as? String {
                s.bests[k] = GearBest(value: v, runId: id)
            }
        }
        return s
    }
}

extension GearStats {
    /// The same numbers worked out on the phone from runs.csv rows (web
    /// gear-stats.js statsOf): a foil's or board's page narrowed to some of
    /// what it went with, which summary.json has no totals for.
    public static func of(_ runs: [RunSummary]) -> GearStats {
        var s = GearStats()
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        func hr(_ v: Double?) -> Double? { v.flatMap { $0 > 0 ? $0 : nil } }
        func foiling(_ r: RunSummary) -> Double? {
            guard let t = r.durationOnFoil, t > 0 else { return nil }
            return 3.6 * (r.distanceOnFoil ?? 0) / t
        }
        func best(_ key: String, lowest: Bool = false, _ f: (RunSummary) -> Double?) {
            var b: GearBest?
            for r in runs {
                guard let v = f(r) else { continue }
                if b == nil || (lowest ? v < b!.value : v > b!.value) { b = GearBest(value: v, runId: r.id) }
            }
            s.bests[key] = b
        }
        s.sessions = runs.count
        s.time = runs.reduce(0) { $0 + $1.durationSec }
        s.dist = runs.reduce(0) { $0 + $1.distanceKm }
        s.paddleUps = runs.reduce(0) { $0 + ($1.paddleUps ?? 0) }
        s.pctOnFoil = mean(runs.compactMap(\.onFoilFraction))
        let foilMeters = runs.reduce(0) { $0 + ($1.distanceOnFoil ?? 0) }
        s.foilTime = runs.reduce(0) { $0 + ($1.durationOnFoil ?? 0) }
        s.foilDist = foilMeters / 1000
        s.foilSpeed = s.foilTime > 0 ? 3.6 * foilMeters / s.foilTime : nil
        s.avgHr = mean(runs.compactMap { hr($0.avgFoilingHr) })
        best("best_foil_speed", foiling)
        best("min_hr", lowest: true) { hr($0.minFoilingHr) }
        best("min_avg_hr", lowest: true) { hr($0.avgFoilingHr) }
        best("max_speed") { $0.maxSpeedKmh }
        best("best_km") { $0.bestKmKmh }
        best("longest_seg") { $0.longestSegment }
        best("longest_run") { $0.distanceKm }
        best("max_dist") { $0.maxDistanceFromLand }
        s.first = runs.map(\.start.timeIntervalSince1970).min()
        s.last = runs.map(\.start.timeIntervalSince1970).max()
        return s
    }

    /// Runs a Hawaii month ("YYYY-MM"), as summary.json's months.
    public static func months(_ runs: [RunSummary]) -> [String: Int] {
        let cal = FeedTime.hawaiiCalendar
        return runs.reduce(into: [:]) { m, r in
            let c = cal.dateComponents([.year, .month], from: r.start)
            m[String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0), default: 0] += 1
        }
    }
}

/// Which foil or board a runs.csv row went with, by summary.json's names.
public enum GearOf {
    /// The site's foil name (data.js normalizeFoil drops the area).
    public static func foil(_ r: RunSummary) -> String? {
        r.foil.map { $0.replacingOccurrences(of: #"\s+\d+\.\d+ cm2"#, with: "", options: .regularExpression) }
    }

    /// r's gear of kind, or nil with none: runs.csv's gear JSON (dwp
    /// #187), else its board and tail columns (an older export).
    public static func name(_ r: RunSummary, _ kind: GearKind) -> String? {
        switch kind {
        case .foil: foil(r)
        case .board: r.gear?["board"] ?? r.board
        case .tail: r.gear?["tail"] ?? r.tail
        default: r.gear?[kind.rawValue]
        }
    }

    /// Whether r went with name; "unknown" (or "unknown foil") is none.
    public static func uses(_ r: RunSummary, _ kind: GearKind, _ name: String) -> Bool {
        self.name(r, kind).map { $0 == name } ?? name.hasPrefix("unknown")
    }
}

/** One foil or board: its name, numbers and runs a month ("YYYY-MM"). */
public struct GearItemStats: Sendable, Equatable, Identifiable {
    public var name: String
    public var stats: GearStats
    public var months: [String: Int]
    public var id: String { name }
}

/** One activity's gear of every kind, as its pages open. */
public struct GearScope: Sendable, Equatable, Identifiable {
    public var activity: String
    public var downwindOnly: Bool
    public var runs: Int
    public var totals: GearStats
    /// Most runs first.
    public var foils: [GearItemStats]
    public var boards: [GearItemStats]
    /// Every kind's, kind -> most runs first (summary.json's kinds, dwp
    /// #187); empty from an older summary.json, which has only foils and boards.
    public var byKind: [String: [GearItemStats]] = [:]
    /// Each board's km by foil ("unknown" for none).
    public var boardFoils: [(board: String, foil: String, km: Double)]
    /// Each board's km so far after each run: (epoch seconds, km), oldest first.
    public var boardMiles: [String: [(t: Double, km: Double)]]
    public var id: String { activity }

    public func items(_ kind: GearKind) -> [GearItemStats] {
        byKind[kind.rawValue] ?? (kind == .foil ? foils : kind == .board ? boards : [])
    }

    /// The kinds with gear, as the Equipment page's tabs: in the activity's
    /// order (activities.csv, gear_kinds.rank), then any it doesn't list.
    public func kinds(_ activities: [Activity]) -> [GearKind] {
        let listed = Activity.find(activity, in: activities).kinds
        let all = byKind.isEmpty ? ["foil", "board"] : listed + byKind.keys.filter { !listed.contains($0) }.sorted()
        return all.map { GearKind($0) }.filter { !items($0).isEmpty }
    }

    /// A board's km by foil, most first.
    public func foils(onBoard b: String) -> [(foil: String, km: Double)] {
        boardFoils.filter { $0.board == b }.map { ($0.foil, $0.km) }.sorted { $0.km > $1.km }
    }

    /// The boards a foil went on, by km, most first.
    public func boards(underFoil f: String) -> [(board: String, km: Double)] {
        boardFoils.filter { $0.foil == f }.map { ($0.board, $0.km) }.sorted { $0.km > $1.km }
    }

    public static func == (a: GearScope, b: GearScope) -> Bool {
        a.activity == b.activity && a.downwindOnly == b.downwindOnly && a.runs == b.runs && a.totals == b.totals
            && a.foils == b.foils && a.boards == b.boards && a.byKind == b.byKind
            && a.boardFoils.map { "\($0.board)|\($0.foil)|\($0.km)" } == b.boardFoils.map { "\($0.board)|\($0.foil)|\($0.km)" }
            && a.boardMiles.mapValues { $0.map { "\($0.t)|\($0.km)" } } == b.boardMiles.mapValues { $0.map { "\($0.t)|\($0.km)" } }
    }

    /// summary.json's gear, most runs first; [] without one.
    public static func list(_ v: Any?) -> [GearScope] {
        (v as? [[String: Any]] ?? []).compactMap { o in
            guard let activity = o["activity"] as? String else { return nil }
            func items(_ k: String) -> [GearItemStats] { list(o[k]) }
            func list(_ v: Any?) -> [GearItemStats] {
                (v as? [[String: Any]] ?? []).compactMap { i in
                    guard let name = i["name"] as? String else { return nil }
                    let months = (i["months"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
                    return GearItemStats(name: name, stats: GearStats.from(i), months: months)
                }
            }
            let bf: [(board: String, foil: String, km: Double)] = (o["board_foils"] as? [[String: Any]] ?? []).compactMap { d in
                guard let b = d["board"] as? String, let f = d["foil"] as? String,
                      let km = (d["km"] as? NSNumber)?.doubleValue else { return nil }
                return (b, f, km)
            }
            var miles: [String: [(t: Double, km: Double)]] = [:]
            for (b, pts) in o["board_miles"] as? [String: Any] ?? [:] {
                miles[b] = (pts as? [[Any]] ?? []).compactMap { p in
                    guard p.count == 2, let t = (p[0] as? NSNumber)?.doubleValue, let km = (p[1] as? NSNumber)?.doubleValue else { return nil }
                    return (t, km)
                }
            }
            return GearScope(activity: activity, downwindOnly: o["downwind_only"] as? Bool ?? false,
                             runs: (o["runs"] as? NSNumber)?.intValue ?? 0,
                             totals: GearStats.from(o["totals"] as? [String: Any] ?? [:]),
                             foils: items("foils"), boards: items("boards"),
                             byKind: (o["kinds"] as? [String: Any] ?? [:]).mapValues(list),
                             boardFoils: bf, boardMiles: miles)
        }
    }
}

/// A kind of gear, as gear_kinds has them (dwp #187): foil, tail, board,
/// wing, ... A new kind on the server shows with no change here.
public struct GearKind: RawRepresentable, Hashable, Sendable, Identifiable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var id: String { rawValue }

    public static let foil = GearKind("foil"), board = GearKind("board"), tail = GearKind("tail")

    /// "Foils": what activities.csv's kind_names call it, else made up.
    public func plural(_ activities: [Activity] = []) -> String {
        activities.lazy.compactMap { $0.kindNames?[rawValue] }.first
            ?? rawValue.replacingOccurrences(of: "_", with: " ").capitalized + "s"
    }

    /// Every kind the activities take, in their order (each activity's
    /// kinds are in gear_kinds.rank order), then those of also.
    public static func all(_ activities: [Activity], also: [String] = []) -> [GearKind] {
        var seen: [String] = [], before: [String: Set<String>] = [:]
        for a in activities {
            for (i, k) in a.kinds.enumerated() {
                if !seen.contains(k) { seen.append(k) }
                before[k, default: []].formUnion(a.kinds[..<i])
            }
        }
        // Each kind after every kind some activity puts before it, else first seen first.
        var out: [String] = [], left = seen
        while !left.isEmpty {
            let i = left.firstIndex { (before[$0] ?? []).isSubset(of: Set(out)) } ?? 0
            out.append(left.remove(at: i))
        }
        out += Set(also).subtracting(out).sorted()
        return out.map { GearKind($0) }
    }
}

/// What a card's numbers mean for showing them.
public enum GearUnit: Sendable {
    case count, duration, km, meters, kmh, pace, percent, bpm
}

/**
 * One of the pages' cards (web/rider/foils.md, boards.md): its title, which
 * number, how it reads, and when it applies. Bigger is better unless lower.
 */
public struct GearCard: Sendable, Identifiable {
    public var title: String
    public var unit: GearUnit
    /// Only with a foil (scope shows foil) / only on foiling downwinds.
    public var foil = false
    public var foilDownwind = false
    public var lower = false
    /// The best-of key (summary.json), for a card that links to its run.
    public var best: String?
    /// The kinds it's for; nil: every kind.
    public var kinds: Set<GearKind>? = nil
    let pick: @Sendable (GearStats) -> Double?
    public var id: String { title }

    public func value(_ s: GearStats) -> Double? {
        if let best { return s.bests[best]?.value }
        return pick(s)
    }

    public func run(_ s: GearStats) -> String? { best.flatMap { s.bests[$0]?.runId } }

    static let bestKeys = ["best_foil_speed", "min_hr", "min_avg_hr", "max_speed", "best_km", "longest_seg",
                           "longest_run", "max_dist"]

    private static func record(_ title: String, _ key: String, _ unit: GearUnit, foil: Bool = false,
                             foilDownwind: Bool = false, lower: Bool = false,
                             kinds: Set<GearKind>? = nil) -> GearCard {
        GearCard(title: title, unit: unit, foil: foil, foilDownwind: foilDownwind, lower: lower, best: key,
                 kinds: kinds, pick: { _ in nil })
    }

    /// Every card in the pages' order; `cards(kind:...)` picks the ones that apply.
    public static let all: [GearCard] = [
        GearCard(title: "Sessions", unit: .count, pick: { Double($0.sessions) }),
        GearCard(title: "Paddle ups", unit: .count, foilDownwind: true, pick: { Double($0.paddleUps) }),
        GearCard(title: "Total time", unit: .duration, pick: { $0.time }),
        GearCard(title: "Time on foil", unit: .duration, foil: true, pick: { $0.foilTime }),
        GearCard(title: "Distance", unit: .km, pick: { $0.dist }),
        GearCard(title: "Distance on foil", unit: .km, foil: true, pick: { $0.foilDist }),
        record("Longest foiling segment", "longest_seg", .meters, foil: true),
        record("Longest run", "longest_run", .km, kinds: [.board]),
        record("Furthest from land", "max_dist", .meters),
        record("Max speed", "max_speed", .kmh),
        GearCard(title: "Avg foiling speed", unit: .kmh, foil: true, pick: { $0.foilSpeed }),
        record("Best avg foiling speed", "best_foil_speed", .kmh, foil: true),
        record("Best km", "best_km", .pace),
        GearCard(title: "Avg % on foil", unit: .percent, foil: true, kinds: [.foil], pick: { $0.pctOnFoil }),
        GearCard(title: "Avg foiling HR", unit: .bpm, foilDownwind: true, lower: true, kinds: [.foil], pick: { $0.avgHr }),
        record("Lowest foiling HR", "min_hr", .bpm, foilDownwind: true, lower: true, kinds: [.foil]),
        record("Lowest avg foiling HR", "min_avg_hr", .bpm, foilDownwind: true, lower: true, kinds: [.foil]),
    ]

    /// The cards for kind's page in a scope: foil cards when its activity
    /// rides a foil, downwind foil cards when it's foiling downwinds.
    public static func cards(kind: GearKind, foil: Bool, downwind: Bool) -> [GearCard] {
        all.filter { ($0.kinds?.contains(kind) ?? true) && (!$0.foil || foil) && (!$0.foilDownwind || (foil && downwind)) }
    }

    /// A card's rows: each item with a value, best first.
    public func rows(_ items: [GearItemStats]) -> [(item: GearItemStats, value: Double)] {
        items.compactMap { i in value(i.stats).map { (i, $0) } }
            .sorted { lower ? $0.value < $1.value : $0.value > $1.value }
    }

    /// "1,466 km", "74 h", "2:12", "36.4 km/h", "90%", "131".
    public static func text(_ v: Double, _ unit: GearUnit) -> String {
        switch unit {
        case .count: return grouped(v)
        case .duration: return v >= 36000 ? "\(grouped(v / 3600)) h" : clock(v)
        case .km:
            let u = Units.current, d = u.distanceOf(v * 1000)
            return d >= 100 ? "\(grouped(d)) \(u.distanceLabel)" : u.distanceKm(v, 1)
        case .meters: return Units.current.distance(v)
        case .kmh: return Units.current.speed(v)
        case .pace:
            guard v > 0 else { return "—" }
            let s = Int((3600 / v).rounded())
            return String(format: "%d:%02d", s / 60, s % 60)
        case .percent: return String(format: "%.0f%%", v * 100)
        case .bpm: return "\(Int(v.rounded()))"
        }
    }

    private static func grouped(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v.rounded()))"
    }

    /// 54:47, or 3:02:05 past an hour.
    private static func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// The site's colours for gear (foils.js: Observable 10 by sorted name).
public enum GearColors {
    public static let palette = ["#4269d0", "#efb118", "#ff725c", "#6cc5b0", "#3ca951",
                                 "#ff8ab7", "#a463f2", "#97bbf5", "#9c6b4e", "#9498a0"]

    /// name -> hex, every name a scope has across its activities, sorted.
    public static func of(_ names: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Array(Set(names)).sorted().enumerated().map { ($1, palette[$0 % palette.count]) })
    }
}

/**
 * A change to the rider's gear asked for from the phone, shown on top of
 * gear.csv until it has it (or a quarter hour passes): the server takes a
 * minute or two to publish, and the screen shouldn't wait.
 */
public struct GearEdit: Codable, Sendable, Equatable {
    public var kind: String
    /// The name now, or the new gear's.
    public var name: String
    public var to: String?
    public var retired: Bool?
    public var activities: [String]?
    public var asked: Date
    /// The queued edit it is (dwp #175), to drop it if that comes to nothing.
    public var id: String?

    public init(kind: String, name: String, to: String? = nil, retired: Bool? = nil, activities: [String]? = nil,
                asked: Date = Date(), id: String? = nil) {
        self.kind = kind
        self.name = name
        self.to = to
        self.retired = retired
        self.activities = activities
        self.asked = asked
        self.id = id
    }

    /// How long a change is shown without gear.csv having it.
    public static let keep: TimeInterval = 15 * 60

    /// list with edits (oldest first) on top: renamed, retired, set for
    /// activities, or added. Edits the list already shows do nothing.
    public static func apply(_ edits: [GearEdit], to list: GearList, now: Date = Date()) -> GearList {
        var items = list.items
        for e in edits where now.timeIntervalSince(e.asked) < keep {
            let newName = e.to ?? e.name
            if let i = items.firstIndex(where: { $0.kind == e.kind && $0.name.lowercased() == e.name.lowercased() }) {
                items[i].name = newName
                if let r = e.retired { items[i].retired = r }
                if let a = e.activities { items[i].only = a }
            } else if !items.contains(where: { $0.kind == e.kind && $0.name.lowercased() == newName.lowercased() }) {
                items.append(GearItem(kind: e.kind, name: newName, retired: e.retired ?? false,
                                      only: e.activities ?? []))
            }
        }
        return GearList(items: items)
    }
}
