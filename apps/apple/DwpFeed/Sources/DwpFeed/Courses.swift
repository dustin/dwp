import Foundation

// Course times (dwp #138) as the apps show them: a course is a start
// beach's start line to an end beach's finish line, timed by publish
// (runs.csv course_sec, course_start). Each course's best, median and runs,
// and which runs were a best when ridden, come from the runs list here:
// it's a few hundred rows. The lines themselves are runs/beach-lines.json.
// The Android app has the same in shared feed/Courses.kt.

/// One start → finish the rider has a time on.
public struct Course: Sendable, Identifiable, Equatable {
    public var start: String
    public var end: String
    /// Its timed runs, fastest first.
    public var runs: [RunSummary]

    public var id: String { "\(start) → \(end)" }
    public var name: String { id }
    public var best: Double { runs.first?.courseSec ?? 0 }
    public var median: Double {
        let s = runs.compactMap(\.courseSec).sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    public var last: Date? { runs.map(\.start).max() }
}

public enum Courses {
    /// Every course with a timed run, most ridden first.
    public static func from(_ runs: [RunSummary]) -> [Course] {
        var by: [String: Course] = [:]
        for r in runs where r.courseSec != nil {
            let k = "\(r.startBeach) → \(r.endBeach)"
            by[k, default: Course(start: r.startBeach, end: r.endBeach, runs: [])].runs.append(r)
        }
        return by.values.map { c in
            var c = c
            c.runs.sort { ($0.courseSec ?? 0, $0.start) < ($1.courseSec ?? 0, $1.start) }
            return c
        }
        .sorted { ($0.runs.count, $0.last ?? .distantPast) > ($1.runs.count, $1.last ?? .distantPast) }
    }

    /// The runs that were the best on their course when ridden (the first
    /// one on a course counts): what gets the 🏆.
    public static func bests(_ runs: [RunSummary]) -> Set<String> {
        var fastest: [String: Double] = [:]
        var out: Set<String> = []
        for r in runs.sorted(by: { $0.start < $1.start }) {
            guard let s = r.courseSec else { continue }
            let k = "\(r.startBeach) → \(r.endBeach)"
            if s < fastest[k] ?? .infinity {
                fastest[k] = s
                out.insert(r.id)
            }
        }
        return out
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
