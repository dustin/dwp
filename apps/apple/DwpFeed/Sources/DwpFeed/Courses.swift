import Foundation

// Course times (dwp #138) as the apps show them: a course is a start
// beach's start line to an end beach's finish line, timed by publish
// (runs.csv course_sec, course_start). Each course's best, median, graph
// axis and trend line, and which runs were a best when ridden, are
// summary.json's (db/app-json.mjs, from the site's courses.js), shown as
// they are (dwp #155); the runs themselves are runs.csv's. The lines are
// runs/beach-lines.json. The Android app has the same in shared feed/Courses.kt.

/// A course as summary.json has it: its runs by id, fastest first; its
/// trend line (id, seconds) oldest first.
public struct CourseSummary: Sendable {
    public var start: String
    public var end: String
    public var best: Double
    public var median: Double
    public var axis: (lo: Double, hi: Double, step: Double)
    public var runs: [String]
    public var trend: [(id: String, sec: Double)]
}

/// One start → finish the rider has a time on.
public struct Course: Sendable, Identifiable {
    public var start: String
    public var end: String
    /// Its timed runs, fastest first.
    public var runs: [RunSummary]
    public var best: Double
    public var median: Double
    /// The graph's time axis in seconds; slower runs sit on its top edge.
    public var axis: (lo: Double, hi: Double, step: Double)
    /// Oldest first, each run with its trend line's value.
    public var rollingMedian: [(run: RunSummary, sec: Double)]

    public var id: String { "\(start) → \(end)" }
    public var name: String { id }
    public var last: Date? { runs.map(\.start).max() }

    /// Its runs oldest first: the graph's order.
    public var byDate: [RunSummary] { runs.sorted { $0.start < $1.start } }
}

public enum Courses {
    /// summary.json's courses, most ridden first, with their runs from
    /// runs.csv. A course none of whose runs are listed is left out.
    public static func from(_ summary: RiderSummary, runs: [RunSummary]) -> [Course] {
        let byId = Dictionary(runs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return summary.courses.compactMap { c -> Course? in
            let rs = c.runs.compactMap { byId[$0] }
            guard !rs.isEmpty else { return nil }
            let trend: [(run: RunSummary, sec: Double)] = c.trend.compactMap { t in
                byId[t.id].map { (run: $0, sec: t.sec) }
            }
            return Course(start: c.start, end: c.end, runs: rs, best: c.best, median: c.median,
                          axis: c.axis, rollingMedian: trend)
        }
    }
}

/// A beach's start or finish line (runs/beach-lines.json).
public struct BeachLine: Sendable, Equatable {
    public var beach: String
    /// "start" or "finish".
    public var kind: String
    public var name: String?
    /// [lon, lat] each.
    public var coords: [[Double]]
}

public enum BeachLines {
    /// The file's features; [] for anything unreadable.
    public static func from(json: Data) -> [BeachLine] {
        guard let g = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let fs = g["features"] as? [[String: Any]] else { return [] }
        return fs.compactMap { f in
            guard let p = f["properties"] as? [String: Any], let beach = p["beach"] as? String,
                  let kind = p["kind"] as? String, let geo = f["geometry"] as? [String: Any],
                  let cs = geo["coordinates"] as? [[Double]], cs.count > 1 else { return nil }
            return BeachLine(beach: beach, kind: kind, name: p["name"] as? String, coords: cs)
        }
    }

    /// The lines a run is timed on: its start beach's start line and its end
    /// beach's finish line (data.js courseLinesFor).
    public static func forRun(_ lines: [BeachLine], _ run: RunSummary) -> [BeachLine] {
        lines.filter { ($0.kind == "start" && $0.beach == run.startBeach) || ($0.kind == "finish" && $0.beach == run.endBeach) }
    }
}
