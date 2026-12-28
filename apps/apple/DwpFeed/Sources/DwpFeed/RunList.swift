import Foundation

// A rider's runs as the site publishes them (dwp #103/#104): runs.csv's
// rows, each run's track (data.csv) and precomputed numbers (run.json,
// db/app-json.mjs), who rode along (together.csv) and the buoy at the
// time (run_buoy.csv). Parsing only, no network: SiteFiles fetches, and
// `swift test` covers this. The Android app has the same in
// apps/android/shared (feed/RunList.kt); keep them in step.

// MARK: - runs.csv

/// One row of runs.csv (db/export-lists.sql). Units as published: km and
/// km/h for distance_km and speeds, meters for the other distances,
/// seconds for durations.
public struct RunSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var start: Date
    public var durationSec: Double
    public var distanceKm: Double
    public var maxSpeedKmh: Double?
    /// The best km's speed, km/h (dwp #135): shown as its pace, m:ss.
    public var bestKmKmh: Double?
    public var startBeach: String
    public var endBeach: String
    public var region: String
    public var activity: String?
    /// Not a downwinder (dwp #98): listed, but not counted.
    public var downwind: Bool
    public var foil: String?
    public var board: String?
    /// The foil's tail (stabilizer), dwp #140.
    public var tail: String? = nil
    public var hasTrack: Bool
    public var distanceOnFoil: Double?
    public var durationOnFoil: Double?
    public var paddleUps: Int?
    public var firstPaddleUp: Double?
    public var maxDistanceFromLand: Double?
    public var avgFoilingHr: Double?
    public var minFoilingHr: Double?
    public var longestSegment: Double?
    /// Seconds from the start beach's start line to the end beach's finish line (dwp #138), nil when it didn't cross both.
    public var courseSec: Double? = nil
    /// When it crossed the start line (epoch seconds), with courseSec.
    public var courseStart: Double? = nil
    /// The wind during the run: average, gusts (knots) and direction.
    public var windAvg: Double?
    public var windGust: Double?
    public var windDir: Double?
    public var effort: Double?
    public var activeKcal: Double?
    /// Worked out on this phone from a run the server hasn't imported yet
    /// (LocalRun, dwp #176): id is the upload's. Optional so cached rows decode.
    public var local: Bool? = nil
    /// Every kind of its gear, kind -> name (runs.csv's gear JSON, dwp
    /// #187): board, foil and tail too, and wing, kite, ... ; nil in an
    /// older export.
    public var gear: [String: String]? = nil

    public var isLocal: Bool { local == true }

    /// All its gear for a run page's subtitle, in activities.csv's kind
    /// order (foil, tail, board, then wing, kite, ...): "Armstrong HA925,
    /// KT SuperK 70L, Duotone Unit 5.5"; foil areas left off. Without the
    /// gear column, foil and board. Nil with none.
    public var gearText: String? {
        let order = ["foil", "tail", "board"]
        let all = gear ?? ["foil": foil, "tail": tail, "board": board].compactMapValues { $0 }
        let rank = { (k: String) in order.firstIndex(of: k) ?? order.count }
        let names = all.sorted { (rank($0.key), $0.key) < (rank($1.key), $1.key) }
            .map { $0.value.replacingOccurrences(of: #"\s+\d+\.\d+ cm2"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty && $0 != "unspecified" && !$0.hasPrefix("unknown") }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
    public var end: Date { start.addingTimeInterval(durationSec) }
    public var onFoilFraction: Double? {
        distanceOnFoil.flatMap { distanceKm > 0 ? $0 / (1000 * distanceKm) : nil }
    }

    /// Unknown beaches as the site says them (data.js UNKNOWN_BEACH, _REGION).
    public static let unknownBeach = "Unknown"
    public static let unknownRegion = "Elsewhere"
}

public enum RunList {
    /// runs.csv's rows, newest first. A row without an id or start is skipped.
    public static func from(csv: String) -> [RunSummary] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [] }
        let col = Columns(head)
        var out: [RunSummary] = []
        out.reserveCapacity(rows.count)
        for row in rows.dropFirst() {
            guard let id = col.text(row, "id"), let ts = col.num(row, "ts") else { continue }
            out.append(RunSummary(
                id: id,
                start: Date(timeIntervalSince1970: ts),
                durationSec: col.num(row, "duration_sec") ?? 0,
                distanceKm: col.num(row, "distance_km") ?? 0,
                maxSpeedKmh: col.num(row, "max_speed_kmh"),
                bestKmKmh: col.num(row, "max_speed_1k"),
                startBeach: col.text(row, "start_beach") ?? RunSummary.unknownBeach,
                endBeach: col.text(row, "end_beach") ?? RunSummary.unknownBeach,
                region: col.text(row, "region") ?? RunSummary.unknownRegion,
                activity: col.text(row, "activity"),
                downwind: col.text(row, "downwind") != "false",
                foil: col.text(row, "foil"),
                board: col.text(row, "board"),
                tail: col.text(row, "tail"),
                hasTrack: col.text(row, "has_track") != "false",
                distanceOnFoil: col.num(row, "distance_on_foil"),
                durationOnFoil: col.num(row, "duration_on_foil"),
                paddleUps: col.num(row, "paddle_up_count").map { Int($0) },
                firstPaddleUp: col.num(row, "distance_to_first_paddle_up"),
                maxDistanceFromLand: col.num(row, "max_distance").flatMap { $0 <= maxLandDist ? $0 : nil },
                avgFoilingHr: col.num(row, "avg_foiling_hr"),
                minFoilingHr: col.num(row, "min_foiling_hr"),
                longestSegment: col.num(row, "longest_segment_distance"),
                courseSec: col.num(row, "course_sec"),
                courseStart: col.text(row, "course_start").flatMap(StationWind.epoch),
                windAvg: col.num(row, "avg_wavg"),
                windGust: col.num(row, "avg_wgust"),
                windDir: col.num(row, "avg_wdir"),
                effort: col.num(row, "effort"),
                activeKcal: col.num(row, "active_kcal"),
                gear: col.text(row, "gear").flatMap(gearJSON)))
        }
        return out.sorted { $0.start > $1.start }
    }

    /// runs.csv's gear column, {"foil": "F4 Orca 685", ...}.
    static func gearJSON(_ text: String) -> [String: String]? {
        guard let data = text.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return o.compactMapValues { $0 as? String }
    }

    /// Further from land than this (m) is the wrong coastline: unknown
    /// (data.js MAX_LAND_DIST).
    static let maxLandDist = 60000.0

    /// Runs grouped by Hawaii month, newest first: "December 2026" and its runs.
    public static func byMonth(_ runs: [RunSummary]) -> [RunMonth] {
        let f = DateFormatter()
        f.calendar = FeedTime.hawaiiCalendar
        f.timeZone = FeedTime.hawaii
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "LLLL yyyy"
        var out: [RunMonth] = []
        for r in runs {
            let m = f.string(from: r.start)
            if out.last?.month == m { out[out.count - 1].runs.append(r) } else { out.append(RunMonth(month: m, runs: [r])) }
        }
        return out
    }
}

/// One month's runs, for a list's sections.
public struct RunMonth: Sendable, Identifiable {
    public var month: String
    public var runs: [RunSummary]
    public var id: String { month }
}

/// A CSV header's column lookup, by name, tolerant of missing columns
/// (older exports) and short rows.
struct Columns {
    let index: [String: Int]

    init(_ head: [String]) {
        var m: [String: Int] = [:]
        for (i, h) in head.enumerated() where m[h] == nil { m[h] = i }
        index = m
    }

    func text(_ row: [String], _ name: String) -> String? {
        guard let i = index[name], i < row.count else { return nil }
        let s = row[i].trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    func num(_ row: [String], _ name: String) -> Double? {
        text(row, name).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
    }
}

// MARK: - together.csv and run_buoy.csv

/// Someone else who did one of the rider's runs (together.csv).
public struct RodeWith: Codable, Sendable, Equatable {
    public var rider: String
    public var runId: String
    /// Seconds the two runs overlapped.
    public var overlapSec: Double?
}

public enum Together {
    /// Run id -> who rode along, longest overlap first.
    public static func from(csv: String) -> [String: [RodeWith]] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [:] }
        let col = Columns(head)
        var out: [String: [RodeWith]] = [:]
        for row in rows.dropFirst() {
            guard let id = col.text(row, "id"), let rider = col.text(row, "other_rider"),
                  let other = col.text(row, "other_id") else { continue }
            out[id, default: []].append(RodeWith(rider: rider, runId: other, overlapSec: col.num(row, "overlap_sec")))
        }
        return out.mapValues { $0.sorted { ($0.overlapSec ?? 0) > ($1.overlapSec ?? 0) } }
    }
}

/// The Pauwela buoy's primary swell nearest a North Shore run's middle
/// (run_buoy.csv): feet, seconds, degrees from.
public struct RunBuoy: Codable, Sendable, Equatable {
    public var heightFt: Double
    public var periodSec: Double
    public var direction: Double
    public var at: Date?
}

public enum RunBuoys {
    /// Run id -> its buoy reading; runs with none are left out.
    public static func from(csv: String) -> [String: RunBuoy] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [:] }
        let col = Columns(head)
        var out: [String: RunBuoy] = [:]
        for row in rows.dropFirst() {
            guard let id = col.text(row, "dwid"), out[id] == nil, let h = col.num(row, "primary_height"),
                  let p = col.num(row, "primary_period"), let d = col.num(row, "primary_direction") else { continue }
            out[id] = RunBuoy(heightFt: h, periodSec: p, direction: d,
                              at: col.text(row, "primary_ts").flatMap(FeedTime.date))
        }
        return out
    }
}

// MARK: - A run's track (data.csv)

/// One reading of a run's track. Synthesized points (a guess at a stretch
/// the recording missed) have a place and time but no speed or heart rate.
public struct TrackPoint: Codable, Sendable, Equatable {
    /// Epoch seconds.
    public var t: Double
    public var lat: Double
    public var lon: Double
    /// km/h.
    public var speed: Double?
    public var hr: Double?
    /// Meters from the start.
    public var distance: Double
    public var distanceToLand: Double?
    public var synthetic: Bool
    /// The nearest land to this point (publish's nearest_land_lat/lon).
    public var landLat: Double? = nil
    public var landLon: Double? = nil
}

public enum Track {
    /// data.csv's points in time order; rows without a position are skipped.
    public static func from(csv: String) -> [TrackPoint] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [] }
        let col = Columns(head)
        var out: [TrackPoint] = []
        out.reserveCapacity(rows.count)
        for row in rows.dropFirst() {
            guard let t = col.num(row, "tsi"), let lat = col.num(row, "lat"), let lon = col.num(row, "lon") else { continue }
            out.append(TrackPoint(t: t, lat: lat, lon: lon, speed: col.num(row, "speed"), hr: col.num(row, "hr"),
                                  distance: col.num(row, "distance") ?? 0,
                                  distanceToLand: col.num(row, "distance_to_land").flatMap { $0 <= RunList.maxLandDist ? $0 : nil },
                                  synthetic: col.text(row, "synthetic") == "true",
                                  landLat: col.num(row, "nearest_land_lat"), landLon: col.num(row, "nearest_land_lon")))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// The recorded point furthest from land (the run's max_distance), nil
    /// with no distances.
    public static func furthestFromLand(_ points: [TrackPoint]) -> TrackPoint? {
        var best: TrackPoint?
        for p in points where !p.synthetic {
            if let d = p.distanceToLand, d > (best?.distanceToLand ?? -1) { best = p }
        }
        return best
    }

    /// The points needed to draw the track's shape to within tolerance
    /// meters (Douglas-Peucker), for the map. Every nth point cuts the
    /// corners off turns; this keeps them and drops the straight stretches.
    public static func simplify(_ p: [TrackPoint], tolerance: Double = 1) -> [TrackPoint] {
        guard p.count > 2 else { return p }
        let k = cos(p[0].lat * .pi / 180), m = 111_320.0
        let xs = p.map { $0.lon * k * m }, ys = p.map { $0.lat * m }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true
        keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let dx = xs[b] - xs[a], dy = ys[b] - ys[a], len = max(1e-9, (dx * dx + dy * dy).squareRoot())
            var far = 0.0, at = a
            for i in (a + 1)..<b {
                let d = abs(dy * (xs[i] - xs[a]) - dx * (ys[i] - ys[a])) / len
                if d > far { far = d; at = i }
            }
            if far > tolerance {
                keep[at] = true
                stack.append((a, at))
                stack.append((at, b))
            }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// The reading at or just before t (the scrub's reading).
    public static func at(_ t: Double, in points: [TrackPoint]) -> TrackPoint? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if points[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        return points[lo]
    }
}

// MARK: - run.json (db/app-json.mjs)

/// A run's numbers worked out by publish with the site's own code.
public struct RunDetail: Codable, Sendable, Equatable {
    public var v: Int
    public var id: String
    public var show: Show
    public var zones: Zones?
    public var splits: [Split]
    public var segments: [Segment]
    public var fastestKm: FastestKm?
    public var callouts: [Callout]
    /// The run's trim (dwp #142): nil if it was never trimmed.
    public var trim: Trim?
    /// Readings left out of the top speed as GPS glitches (dwp #112,
    /// #130): [epoch seconds, km/h] each; nil in an older run.json.
    public var dropped: [[Double]]?
    /// The run's pins as the rider wants them shown (dwp #192, Pins.swift);
    /// nil in an older run.json.
    public var pins: [Pin]?

    enum CodingKeys: String, CodingKey {
        case v, id, show, zones, splits, segments, callouts, trim, dropped, pins
        case fastestKm = "fastest_km"
    }

    /// What a trim left off the run's ends (not in its track), and whether
    /// it was the automatic one (on land) or by hand. An undone trim has
    /// nothing cut.
    public struct Trim: Codable, Sendable, Equatable {
        public var auto: Bool
        public var head: Cut
        public var tail: Cut
        /// The kept part's ends, epoch seconds; nil for an end not trimmed
        /// (and in an older run.json).
        public var startTsi: Double?
        public var endTsi: Double?

        enum CodingKeys: String, CodingKey {
            case auto, head, tail
            case startTsi = "start_tsi"
            case endTsi = "end_tsi"
        }

        public var seconds: Double { head.seconds + tail.seconds }
        public var distance: Double { head.distance + tail.distance }
        /// Anything cut at all.
        public var trimmed: Bool { !head.points.isEmpty || !tail.points.isEmpty }

        public struct Cut: Codable, Sendable, Equatable {
            public var seconds: Double
            public var distance: Double
            /// [t, lat, lon] each.
            public var points: [[Double]]
        }
    }

    /// Which parts of the run page apply (web relevance.js, dwp #118).
    public struct Show: Codable, Sendable, Equatable {
        public var foil: Bool
        public var downwind: Bool
        public var foilDownwind: Bool

        public init(foil: Bool, downwind: Bool, foilDownwind: Bool) {
            self.foil = foil
            self.downwind = downwind
            self.foilDownwind = foilDownwind
        }
    }

    /// Time in heart rate zones: bounds are zones 2-5's lower edges (bpm),
    /// seconds one per zone from zone 1.
    public struct Zones: Codable, Sendable, Equatable {
        public var bounds: [Double]
        public var from: String
        public var seconds: [Double]
    }

    public struct Split: Codable, Sendable, Equatable {
        public var split: Int
        public var fromT: Double
        public var toT: Double
        public var minSpeed: Double?
        public var avgSpeed: Double?
        public var maxSpeed: Double?
        /// Minutes per km.
        public var avgPace: Double?
        public var minHr: Double?
        public var avgHr: Double?
        public var maxHr: Double?

        enum CodingKeys: String, CodingKey {
            case split
            case fromT = "from_tsi", toT = "to_tsi", minSpeed = "min_speed", avgSpeed = "avg_speed"
            case maxSpeed = "max_speed", avgPace = "avg_pace", minHr = "min_hr", avgHr = "avg_hr", maxHr = "max_hr"
        }
    }

    public struct Segment: Codable, Sendable, Equatable {
        public var label: String
        public var up: Bool
        public var fromT: Double
        public var toT: Double
        public var duration: Double
        public var distance: Double
        public var speedAvg: Double?
        public var speedMax: Double?
        public var bestKm: Double?
        public var hrAvg: Double?
        /// "out" or "in" while paddling out or in, else nil.
        public var paddle: String?
        /// Meters from land, on average.
        public var landAvg: Double?

        enum CodingKeys: String, CodingKey {
            case label, up, duration, distance, paddle
            case fromT = "from_tsi", toT = "to_tsi", speedAvg = "speed_avg", speedMax = "speed_max"
            case bestKm = "best_km", hrAvg = "hr_avg", landAvg = "land_avg"
        }
    }

    public struct FastestKm: Codable, Sendable, Equatable {
        public var fromT: Double
        public var toT: Double
        public var kmh: Double
        /// Seconds the km took.
        public var duration: Double

        enum CodingKeys: String, CodingKey {
            case kmh, duration
            case fromT = "from_tsi", toT = "to_tsi"
        }
    }

    /// A mark on the map: top speed, furthest from land, a milestone.
    public struct Callout: Codable, Sendable, Equatable {
        public var t: Double?
        public var lat: Double
        public var lon: Double
        public var icon: String
        public var text: String
        /// More under the text (a pin's description).
        public var detail: String?

        enum CodingKeys: String, CodingKey {
            case lat, lon, icon, text, detail
            case t = "tsi"
        }
    }

    public static func from(json: Data) -> RunDetail? {
        try? JSONDecoder().decode(RunDetail.self, from: json)
    }
}
