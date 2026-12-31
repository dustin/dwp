import Foundation

// Other riders in the app (dwp #108): who allows what (runs/riders.csv),
// the versus page (summary.json's versus, worked out by publish with the
// site's versus.js) and two runs on one clock for rode together and
// compare. Mirrors apps/android/shared/.../feed/Versus.kt.

/** One rider in runs/riders.csv and what they allow; an empty flag is yes. */
public struct SiteRider: Sendable, Equatable, Identifiable {
    public var rider: String
    /// How they're shown where a name is: theirs, else their username as it is.
    public var name: String
    /// The name they set (riders.name, bot !name or the app, dwp #213), nil for none.
    public var named: String?
    public var versus = true
    public var compare = true
    public var together = true
    public var id: String { rider }

    public init(rider: String, name: String, named: String? = nil, versus: Bool = true, compare: Bool = true, together: Bool = true) {
        self.rider = rider
        self.name = name
        self.named = named
        self.versus = versus
        self.compare = compare
        self.together = together
    }

    public static func list(csv: String) -> [SiteRider] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [] }
        let col = Columns(head)
        func flag(_ row: [String], _ k: String) -> Bool { col.text(row, k)?.lowercased() != "false" }
        return rows.dropFirst().compactMap { row in
            guard let r = col.text(row, "rider") else { return nil }
            let named = col.text(row, "name")
            return SiteRider(rider: r, name: named ?? r, named: named, versus: flag(row, "versus"),
                             compare: flag(row, "compare"), together: flag(row, "together"))
        }
    }
}

/** A record on the versus page: the value and the run that set it. */
public struct VersusRecord: Sendable, Equatable, Identifiable {
    public var key: String
    public var label: String
    public var lower: Bool
    public var value: Double?
    public var display: String?
    public var runId: String?
    public var ts: Double?
    public var route: String?
    public var id: String { key }
}

/** One rider's side of the versus page, as publish worked it out. */
public struct VersusSide: Sendable, Equatable {
    public var year: Int
    /// Epoch seconds.
    public var first: Double?
    public var latest: Double?
    /// The groups' numbers by versus.js's names: total {n, km, h, foilKm,
    /// foilH, paddleUps, avgKm, onFoil}, this_year {n, km, h, foilKm,
    /// foilH}, recent {n, km, foilKm, foilH, days}, avg {speed, foilSpeed,
    /// topSpeed, km, onFoil, segment, paddleUps, hr, minHr, wind}.
    public var groups: [String: [String: Double]]
    public var spotCount: Int
    /// km a month, the last twelve, oldest first.
    public var months: [Double]
    public var records: [VersusRecord]

    public func value(_ group: String, _ key: String) -> Double? { groups[group]?[key] }

    public static func from(_ v: Any?) -> VersusSide? {
        guard let o = v as? [String: Any], let year = (o["year"] as? NSNumber)?.intValue else { return nil }
        var groups: [String: [String: Double]] = [:]
        for g in ["total", "this_year", "recent", "avg"] {
            groups[g] = (o[g] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        }
        return VersusSide(
            year: year, first: (o["first"] as? NSNumber)?.doubleValue, latest: (o["latest"] as? NSNumber)?.doubleValue,
            groups: groups, spotCount: (o["spot_count"] as? NSNumber)?.intValue ?? 0,
            months: (o["months"] as? [Any] ?? []).map { ($0 as? NSNumber)?.doubleValue ?? 0 },
            records: (o["records"] as? [[String: Any]] ?? []).compactMap { r in
                guard let key = r["key"] as? String, let label = r["label"] as? String else { return nil }
                return VersusRecord(key: key, label: label, lower: r["lower"] as? Bool ?? false,
                                    value: (r["value"] as? NSNumber)?.doubleValue, display: r["display"] as? String,
                                    runId: r["id"] as? String, ts: (r["ts"] as? NSNumber)?.doubleValue,
                                    route: r["route"] as? String)
            })
    }
}

/** One row of the versus page: which number, how it reads, which way wins. */
public struct VersusRow: Sendable, Identifiable {
    public var label: String
    public var group: String
    public var key: String
    public var unit: Unit
    public var lower = false
    public var neutral = false
    public var id: String { group + "." + key }

    public enum Unit: Sendable { case count, km, km1, hours, kmh, percent, bpm, decimal, knots, segmentKm }

    public func text(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "–" }
        switch unit {
        case .count: return GearCard.text(v, .count)
        case .km: return "\(GearCard.text(Units.current.distanceOf(v * 1000), .count)) \(Units.current.distanceLabel)"
        case .km1: return Units.current.distanceKm(v, 1)
        case .hours: return "\(GearCard.text(v, .count)) h"
        case .kmh: return Units.current.speed(v)
        case .percent: return String(format: "%.0f%%", v * 100)
        case .bpm: return "\(Int(v.rounded())) bpm"
        case .decimal: return String(format: "%.1f", v)
        case .knots: return String(format: "%.0f kn", v)
        case .segmentKm: return Units.current.distanceKm(v / 1000, 1)
        }
    }

    /// -1 a wins, 1 b wins, 0 neither (a tie, a missing side, or neutral).
    public static func winner(_ a: Double?, _ b: Double?, lower: Bool, neutral: Bool = false) -> Int {
        guard !neutral, let a, let b, a.isFinite, b.isFinite, a != b else { return 0 }
        return (lower ? a < b : a > b) ? -1 : 1
    }

    /// The site's versus page's rows, by its cards.
    public static let allTime: [VersusRow] = [
        VersusRow(label: "Runs", group: "total", key: "n", unit: .count),
        VersusRow(label: "Distance", group: "total", key: "km", unit: .km),
        VersusRow(label: "Distance on foil", group: "total", key: "foilKm", unit: .km),
        VersusRow(label: "Time on water", group: "total", key: "h", unit: .hours),
        VersusRow(label: "Time on foil", group: "total", key: "foilH", unit: .hours),
        VersusRow(label: "Paddle ups", group: "total", key: "paddleUps", unit: .count),
    ]

    public static func thisYear(_ y: Int) -> [VersusRow] { [
        VersusRow(label: "Runs in \(y)", group: "this_year", key: "n", unit: .count),
        VersusRow(label: "Distance in \(y)", group: "this_year", key: "km", unit: .km),
        VersusRow(label: "On foil in \(y)", group: "this_year", key: "foilKm", unit: .km),
        VersusRow(label: "Hours in \(y)", group: "this_year", key: "h", unit: .hours),
        VersusRow(label: "Runs, last 90 days", group: "recent", key: "n", unit: .count),
        VersusRow(label: "Distance, last 90 days", group: "recent", key: "km", unit: .km),
        VersusRow(label: "Days on water, last 90", group: "recent", key: "days", unit: .count),
    ] }

    public static let average: [VersusRow] = [
        VersusRow(label: "Distance", group: "avg", key: "km", unit: .km1),
        VersusRow(label: "Speed", group: "avg", key: "speed", unit: .kmh),
        VersusRow(label: "Foiling speed", group: "avg", key: "foilSpeed", unit: .kmh),
        VersusRow(label: "Top speed", group: "avg", key: "topSpeed", unit: .kmh),
        VersusRow(label: "On foil", group: "avg", key: "onFoil", unit: .percent),
        VersusRow(label: "Longest foil", group: "avg", key: "segment", unit: .segmentKm),
        VersusRow(label: "Paddle ups", group: "avg", key: "paddleUps", unit: .decimal, lower: true),
        VersusRow(label: "Foiling HR", group: "avg", key: "hr", unit: .bpm, lower: true),
        VersusRow(label: "Min foiling HR", group: "avg", key: "minHr", unit: .bpm, lower: true),
        VersusRow(label: "Wind", group: "avg", key: "wind", unit: .knots, neutral: true),
    ]
}

/** The course both riders have times on: each one's best. */
public struct SharedCourse: Sendable, Equatable, Identifiable {
    public var name: String
    public var a: Double
    public var b: Double
    public var aRuns: Int
    public var bRuns: Int
    public var id: String { name }

    /// The courses both have, the one ridden most between them first.
    public static func of(_ a: RiderSummary, _ b: RiderSummary) -> [SharedCourse] {
        a.courses.compactMap { ca in
            guard let cb = b.courses.first(where: { $0.start == ca.start && $0.end == ca.end }) else { return nil }
            return SharedCourse(name: "\(ca.start) → \(ca.end)", a: ca.best, b: cb.best, aRuns: ca.runs.count, bRuns: cb.runs.count)
        }.sorted { $0.aRuns + $0.bRuns > $1.aRuns + $1.bRuns }
    }
}

/**
 * Two (or more) runs on one clock: rode together on the time of day,
 * compared runs from each one's start. Where each was at a moment, and
 * who's ahead: the site's whos-ahead.js rule, checked by
 * testcases/whos-ahead.json. Progress is a run's place projected onto the
 * first run's start-to-finish line, so devices that measure distance
 * differently don't decide it; on a loop (that line under loopM) it's the
 * distance the run's device covered.
 */
public struct RunsOnOneClock: Sendable {
    public var tracks: [[TrackPoint]]
    /// Each track's offset onto the clock: 0 together, its start compared.
    public var offsets: [Double]
    public var start: Double
    public var end: Double
    /// The first run's start-to-finish line (origin, meters per degree of
    /// longitude, unit direction), nil on a loop.
    var line: (lat: Double, lon: Double, kx: Double, ux: Double, uy: Double)?

    /// Shorter start-to-finish lines than this are loops.
    public static let loopM = 1000.0
    /// Whether there's no start-to-finish line to measure along, so progress is distance covered.
    public var loop: Bool { line == nil }
    static let ky = 110540.0

    public init(_ tracks: [[TrackPoint]], together: Bool) {
        let ts = tracks.map { $0.filter { !$0.synthetic } }
        self.tracks = ts
        offsets = ts.map { together ? 0 : ($0.first?.t ?? 0) }
        let starts = zip(ts, offsets).compactMap { t, o in t.first.map { $0.t - o } }
        let ends = zip(ts, offsets).compactMap { t, o in t.last.map { $0.t - o } }
        start = starts.min() ?? 0
        end = max(ends.max() ?? 0, start)
        line = nil
        if let t0 = ts.first, t0.count > 1, let s0 = t0.first, let s1 = t0.last {
            let kx = 111320 * cos(s0.lat * .pi / 180)
            let ux = (s1.lon - s0.lon) * kx, uy = (s1.lat - s0.lat) * Self.ky
            let len = hypot(ux, uy)
            if len >= Self.loopM { line = (s0.lat, s0.lon, kx, ux / len, uy / len) }
        }
    }

    /// The clock at fraction f (0...1) of the way through.
    public func clock(_ f: Double) -> Double { start + (end - start) * min(1, max(0, f)) }

    /// Where track i was at clock c, between its points; its first point
    /// before it starts, its last after it ends.
    public func at(_ i: Int, _ c: Double) -> TrackPoint? {
        let pts = tracks[i]
        guard let first = pts.first, let last = pts.last else { return nil }
        let t = c + offsets[i]
        if t <= first.t { return first }
        if t >= last.t { return last }
        var lo = 0, hi = pts.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if pts[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = pts[lo], b = pts[hi]
        let f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        var p = a
        p.t = t
        p.lat = a.lat + (b.lat - a.lat) * f
        p.lon = a.lon + (b.lon - a.lon) * f
        p.distance = a.distance + (b.distance - a.distance) * f
        if let sa = a.speed, let sb = b.speed { p.speed = sa + (sb - sa) * f }
        return p
    }

    /// Meters of progress track i had made at clock c.
    public func progress(_ i: Int, _ c: Double) -> Double? {
        guard let p = at(i, c) else { return nil }
        guard let l = line else { return p.distance }
        return (p.lon - l.lon) * l.kx * l.ux + (p.lat - l.lat) * Self.ky * l.uy
    }

    /// Meters track 0 was ahead of track 1 at clock c (negative: behind).
    public func ahead(_ c: Double) -> Double? {
        guard tracks.count > 1, let a = progress(0, c), let b = progress(1, c) else { return nil }
        return a - b
    }

    /// The track leading at clock c and by how many meters over the next
    /// (the earlier track on a tie); nil with fewer than two.
    public func leader(_ c: Double) -> (index: Int, by: Double)? {
        let ps = tracks.indices.compactMap { i in progress(i, c).map { (i, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        guard ps.count > 1 else { return nil }
        return (ps[0].0, ps[0].1 - ps[1].1)
    }
}

/** A row of two (or more) runs side by side: which number, and which way wins. */
public struct RunsSideBySide: Sendable, Identifiable {
    public var label: String
    public var lower = false
    public var neutral = false
    public let value: @Sendable (RunSummary) -> Double?
    public var id: String { label }

    /// The run page's at a glance, for runs next to each other; a row none of them has is left out.
    public static func rows(_ runs: [RunSummary]) -> [RunsSideBySide] {
        let all: [RunsSideBySide] = [
            RunsSideBySide(label: "Time", lower: true, value: { $0.durationSec }),
            RunsSideBySide(label: "Distance", neutral: true, value: { $0.distanceKm }),
            RunsSideBySide(label: "Course", lower: true, value: { $0.courseSec }),
            RunsSideBySide(label: "On foil", value: { $0.distanceOnFoil.map { $0 / 1000 } }),
            RunsSideBySide(label: "Best km", value: { $0.bestKmKmh }),
            RunsSideBySide(label: "Max", value: { $0.maxSpeedKmh }),
            RunsSideBySide(label: "Paddle ups", lower: true, value: { $0.paddleUps.map(Double.init) }),
            RunsSideBySide(label: "Foiling HR", lower: true, value: { $0.avgFoilingHr }),
        ]
        return all.filter { row in runs.contains { row.value($0) != nil } }
    }

    /// The index of the run that wins the row; nil for none (a tie, neutral, or fewer than two with it).
    public func winner(_ runs: [RunSummary]) -> Int? {
        guard !neutral else { return nil }
        let vs = runs.enumerated().compactMap { i, r in value(r).map { (i, $0) } }
        guard vs.count > 1 else { return nil }
        let best = lower ? vs.min { $0.1 < $1.1 }! : vs.max { $0.1 < $1.1 }!
        return vs.filter { $0.1 == best.1 }.count > 1 ? nil : best.0
    }
}

/// A run's equipment for Compare: each kind it has, in activities.csv's
/// order, and whether every compared run had the same (shown quieter, so
/// the differences stand out).
public struct ComparedGear: Sendable, Hashable, Identifiable {
    public var kind: String
    public var label: String
    public var name: String
    public var same: Bool
    public var id: String { kind }

    /// Each run's gear: runs.csv's gear JSON, else its foil, board and tail.
    public static func of(_ run: RunSummary) -> [String: String] {
        if let g = run.gear, !g.isEmpty { return g }
        var g: [String: String] = [:]
        if let f = run.foil { g["foil"] = f }
        if let b = run.board { g["board"] = b }
        if let t = run.tail { g["tail"] = t }
        return g
    }

    /// One list per run, kinds in the activities' order; [] for a run with none.
    public static func rows(_ runs: [RunSummary], activities: [Activity] = []) -> [[ComparedGear]] {
        let gear = runs.map { of($0) }
        let kinds = GearKind.all(activities, also: gear.flatMap(\.keys)).map(\.rawValue)
        return gear.map { g in
            kinds.compactMap { k in
                g[k].map { n in
                    ComparedGear(kind: k, label: k.replacingOccurrences(of: "_", with: " ").capitalized, name: n,
                                 same: runs.count > 1 && gear.allSatisfy { $0[k] == n })
                }
            }
        }
    }
}
