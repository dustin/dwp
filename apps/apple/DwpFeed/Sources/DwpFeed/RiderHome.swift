import Foundation

// The rider home on the phone's You tab (dwp #106): totals for a year or
// all time, a calendar of km a day, km by month (or by year), and the
// rider's achievements. Totals, calendar and months are sums over runs.csv
// (downwinds only, as everywhere on the site, dwp #98), Hawaii days; the
// achievements are summary.json's (db/app-json.mjs, from the site's
// achievements.js). Parsing and sums only, no network. The Android app has
// the same in apps/android/shared (feed/RiderHome.kt); keep them in step.

/// A year's (or every year's) downwinds added up.
public struct HomeTotals: Sendable, Equatable {
    public var runs = 0
    public var km = 0.0
    public var hours = 0.0
    public var foilKm = 0.0
    public var foilHours = 0.0
    /// Hawaii days with at least one downwind.
    public var days = 0

    public init() {}
}

/// One Hawaii day's downwinds.
public struct HomeDay: Sendable, Equatable {
    public var runs = 0
    public var km = 0.0
}

/// One calendar cell: a Hawaii day, or nil outside the range shown.
public struct HomeCell: Sendable, Equatable {
    /// yyyy-MM-dd.
    public var day: String
    public var km: Double
    /// 0 (no run) to 4.
    public var level: Int
}

public enum RiderHome {
    /// The rider's downwinds (runs.csv's other outings are listed, not counted).
    public static func downwinds(_ runs: [RunSummary]) -> [RunSummary] { runs.filter(\.downwind) }

    /// yyyy-MM-dd in Hawaii.
    public static func day(_ d: Date) -> String {
        let c = FeedTime.hawaiiCalendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The Hawaii year a run started in.
    public static func year(_ d: Date) -> Int { FeedTime.hawaiiCalendar.component(.year, from: d) }

    /// The years with a downwind, newest first.
    public static func years(_ runs: [RunSummary]) -> [Int] {
        Array(Set(downwinds(runs).map { year($0.start) })).sorted(by: >)
    }

    /// One year's totals, or every year's (nil).
    public static func totals(_ runs: [RunSummary], year y: Int? = nil) -> HomeTotals {
        var t = HomeTotals()
        var days = Set<String>()
        for r in downwinds(runs) where y == nil || year(r.start) == y {
            t.runs += 1
            t.km += r.distanceKm
            t.hours += r.durationSec / 3600
            t.foilKm += (r.distanceOnFoil ?? 0) / 1000
            t.foilHours += (r.durationOnFoil ?? 0) / 3600
            days.insert(day(r.start))
        }
        t.days = days.count
        return t
    }

    /// Each Hawaii day's downwinds, by yyyy-MM-dd.
    public static func days(_ runs: [RunSummary]) -> [String: HomeDay] {
        var out: [String: HomeDay] = [:]
        for r in downwinds(runs) {
            let k = day(r.start)
            out[k, default: HomeDay()].runs += 1
            out[k, default: HomeDay()].km += r.distanceKm
        }
        return out
    }

    /// A day's shade: none, then up to 10 km, 18, 30 and past.
    public static func level(km: Double) -> Int {
        km <= 0 ? 0 : km < 10 ? 1 : km < 18 ? 2 : km < 30 ? 3 : 4
    }

    /// A calendar's columns, a week each (Sunday first), from the week
    /// holding `from` through the one holding `through` (both yyyy-MM-dd).
    /// Days outside the range are nil, so a half year's first and last
    /// weeks show only its own days.
    public static func weeks(from: String, through: String, days: [String: HomeDay]) -> [[HomeCell?]] {
        let cal = FeedTime.hawaiiCalendar
        guard let a = date(from), let b = date(through), a <= b else { return [] }
        let back = cal.component(.weekday, from: a) - 1  // Sunday is 1
        guard var d = cal.date(byAdding: .day, value: -back, to: a) else { return [] }
        var out: [[HomeCell?]] = []
        while d <= b {
            var week: [HomeCell?] = []
            for _ in 0..<7 {
                if d >= a && d <= b {
                    let k = day(d)
                    let km = days[k]?.km ?? 0
                    week.append(HomeCell(day: k, km: km, level: level(km: km)))
                } else {
                    week.append(nil)
                }
                d = cal.date(byAdding: .day, value: 1, to: d) ?? d.addingTimeInterval(86400)
            }
            out.append(week)
        }
        return out
    }

    /// The last `count` weeks to today (Hawaii), for the You tab.
    public static func recentWeeks(_ count: Int, now: Date = Date(), days: [String: HomeDay]) -> [[HomeCell?]] {
        let cal = FeedTime.hawaiiCalendar
        let today = cal.startOfDay(for: now)
        let back = cal.component(.weekday, from: today) - 1 + 7 * (count - 1)
        let first = cal.date(byAdding: .day, value: -back, to: today) ?? today
        return weeks(from: day(first), through: day(today), days: days)
    }

    /// A year in two halves, January–June and July–December, each a calendar.
    public static func halves(_ y: Int, days: [String: HomeDay]) -> [[[HomeCell?]]] {
        [weeks(from: String(format: "%04d-01-01", y), through: String(format: "%04d-06-30", y), days: days),
         weeks(from: String(format: "%04d-07-01", y), through: String(format: "%04d-12-31", y), days: days)]
    }

    /// km a month in one Hawaii year, January first (12 of them).
    public static func monthKm(_ runs: [RunSummary], year y: Int) -> [Double] {
        var out = Array(repeating: 0.0, count: 12)
        for r in downwinds(runs) where year(r.start) == y {
            let m = FeedTime.hawaiiCalendar.component(.month, from: r.start)
            out[m - 1] += r.distanceKm
        }
        return out
    }

    /// km a year, oldest first.
    public static func yearKm(_ runs: [RunSummary]) -> [(year: Int, km: Double)] {
        var by: [Int: Double] = [:]
        for r in downwinds(runs) { by[year(r.start), default: 0] += r.distanceKm }
        return by.keys.sorted().map { ($0, by[$0] ?? 0) }
    }

    /// A day's downwinds, earliest first.
    public static func runs(_ runs: [RunSummary], on d: String) -> [RunSummary] {
        downwinds(runs).filter { day($0.start) == d }.sorted { $0.start < $1.start }
    }

    static func date(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return FeedTime.hawaiiCalendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

// MARK: - Achievements (summary.json)

/// A run that set, matched or marked something (achievements.js).
public struct AchievementRun: Sendable, Equatable, Identifiable {
    public var runId: String
    public var start: Date
    public var records: [Achievement]
    public var id: String { runId }
}

public struct Achievement: Sendable, Equatable {
    public var category: String
    public var label: String
    /// A per-place or per-course record's place ("Kihei", "Maliko → Kahului Harbor").
    public var group: String?
    /// As the site shows it ("24.10 km", "1:58"); empty for some milestones.
    public var display: String
    public var matched: Bool
    /// A first, an anniversary, a streak or a milestone, not a best.
    public var event: Bool
    public var note: String?
    /// The mark it beat or matched.
    public var prev: String?
    /// The run that beat it since; nil while it holds.
    public var beatenBy: String?

    /// Its name, with its place: "Fastest course (Maliko → Kahului Harbor)".
    public var title: String { group.map { "\(label) (\($0))" } ?? label }
    /// Still the best (a best, not beaten since).
    public var holds: Bool { !event && beatenBy == nil }
    /// What it replaced: "was 22.80 km", "matched", or nil.
    public var was: String? {
        if event { return nil }
        if matched { return "matched" }
        return prev.map { "was \($0)" }
    }
    /// The value as one line: a milestone's note when it has no value.
    public var value: String { display.isEmpty ? (note ?? "") : display }
}

public enum Achievements {
    /// summary.json's achievements, newest first. Unreadable: empty.
    public static func from(json: Data) -> [AchievementRun] {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let list = obj["achievements"] as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func when(_ s: Any?) -> Date? { (s as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) } }
        let out = list.compactMap { a -> AchievementRun? in
            guard let id = a["run_id"] as? String, let ts = when(a["ts"]) else { return nil }
            let recs = (a["records"] as? [[String: Any]] ?? []).compactMap { r -> Achievement? in
                guard let label = r["label"] as? String else { return nil }
                return Achievement(
                    category: r["category"] as? String ?? "",
                    label: label,
                    group: r["group"] as? String,
                    display: r["display"] as? String ?? "",
                    matched: r["matched"] as? Bool ?? false,
                    event: r["event"] as? Bool ?? false,
                    note: r["note"] as? String,
                    prev: (r["prev"] as? [String: Any])?["display"] as? String,
                    beatenBy: (r["beaten_by"] as? [String: Any])?["run_id"] as? String)
            }
            return recs.isEmpty ? nil : AchievementRun(runId: id, start: ts, records: recs)
        }
        return out.sorted { $0.start > $1.start }
    }
}
