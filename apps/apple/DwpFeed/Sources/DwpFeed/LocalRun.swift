import Foundation

/// A run's stats worked out on the phone from its GPX (dwp #176), before
/// the server has it: the importer's steps in order (GpxFilter,
/// NearestLand, the automatic trim, ImportStats) with runs/run-rules.json.
/// What the server computes later replaces it; RunCorpusTests checks the
/// two agree on every corpus run with a GPX. Wind, swell and tides come
/// from the server. Mirrors LocalRun.kt.
public enum LocalRun {
    public struct Processed: Sendable {
        public var points: [ImportStats.Point]
        public var trim: ImportStats.Trim?
        public var stats: ImportStats.Stats
        public var rulesVersion: Int
    }

    /// The GPX's trackpoints as the importer stores them (dws).
    public static func points(_ gpx: Data, rules: RunRules) -> [ImportStats.Point] {
        GpxFilter.filter(gpx).map { f in
            // no coastline yet (RunRules.empty): no nearest land, so no trim and no distance from land
            var n: (lat: Double?, lon: Double?) = (nil, nil)
            if !rules.coast.isEmpty { let m = rules.land.nearest(f.lat, f.lon); n = (m.lat, m.lon) }
            // import.sql keeps no heart rate of 0 (nullif)
            return ImportStats.Point(tsi: f.tsi, lat: f.lat, lon: f.lon, speed: f.speedKmh,
                                     hr: f.hr == 0 ? nil : f.hr, distance: f.distanceM, nearLat: n.lat, nearLon: n.lon)
        }
    }

    /// trim: the run's own (one made by hand); else the automatic one.
    public static func process(_ gpx: Data, rules: RunRules, trim: ImportStats.Trim? = nil) -> Processed {
        let pts = points(gpx, rules: rules)
        let t = trim ?? ImportStats.autoTrim(pts)
        return Processed(points: pts, trim: t,
                         stats: ImportStats.stats(pts, trim: t, dropped: [], synth: [], beaches: rules.edges),
                         rulesVersion: rules.version)
    }

    /// As a runs.csv row would have it, for the runs list.
    public static func summary(id: String, _ p: Processed, rules: RunRules, activity: String? = nil,
                               downwind: Bool = true, foil: String? = nil, board: String? = nil) -> RunSummary {
        let s = p.stats
        let start = s.startBeach.flatMap { rules.beaches[$0] }
        return RunSummary(
            id: id,
            start: Date(timeIntervalSince1970: s.ts ?? p.points.first?.tsi ?? 0),
            durationSec: s.durationSec ?? 0,
            distanceKm: s.distanceKm ?? 0,
            maxSpeedKmh: s.maxSpeedKmh,
            bestKmKmh: s.maxSpeed1k,
            startBeach: start?.name ?? RunSummary.unknownBeach,
            endBeach: s.endBeach.flatMap { rules.beaches[$0]?.name } ?? RunSummary.unknownBeach,
            region: start?.region ?? RunSummary.unknownRegion,
            activity: activity, downwind: downwind, foil: foil, board: board,
            hasTrack: true,
            distanceOnFoil: s.distanceOnFoil, durationOnFoil: s.durationOnFoil,
            paddleUps: s.paddleUpCount, firstPaddleUp: s.distanceToFirstPaddleUp,
            maxDistanceFromLand: s.maxDistance, avgFoilingHr: s.avgFoilingHr, minFoilingHr: s.minFoilingHr,
            longestSegment: s.longestSegmentDistance, courseSec: s.courseSec, courseStart: s.courseStart,
            windAvg: nil, windGust: nil, windDir: nil, effort: nil, activeKcal: nil, local: true)
    }

    /// The run an upload became on the server, from its report (run id, or the link's ?id=).
    public static func serverRun(_ u: Upload) -> String? {
        if let r = u.report?.run, !r.isEmpty { return r.lowercased() }
        guard let url = u.report?.url, let q = url.range(of: "id=") else { return nil }
        let id = url[q.upperBound...].prefix { $0 != "&" }
        return id.isEmpty ? nil : id.lowercased()
    }

    /// Whether an upload is a run to list from the phone: the server may yet import it.
    public static func listed(_ u: Upload) -> Bool { u.state != .trial && u.state != .backup && u.trial != true }

    /// The runs list with the phone's own runs in it: each listed upload's
    /// computed summary until the server's runs.csv has the run it became,
    /// newest first. computed is by upload id.
    ///
    /// An imported upload whose run runs.csv doesn't have is also left out
    /// when its time overlaps a run runs.csv does have (dwp #196): a later
    /// copy from another device merged with it (#149) and replaced the run
    /// its report names, as an import replaces any overlapping run.
    public static func merged(_ log: UploadLog, server: [RunSummary], computed: [String: RunSummary]) -> [RunSummary] {
        let have = Set(server.map { $0.id.lowercased() })
        let mine = log.uploads.filter(listed).compactMap { u -> RunSummary? in
            guard let s = computed[u.id] else { return nil }
            guard let r = serverRun(u) else { return s }
            if have.contains(r) || server.contains(where: { overlaps($0, s) }) { return nil }
            return s
        }
        return mine.isEmpty ? server : (mine + server).sorted { $0.start > $1.start }
    }

    static func overlaps(_ a: RunSummary, _ b: RunSummary) -> Bool { a.start < b.end && b.start < a.end }

    private static func gear(_ name: String?) -> String? {
        guard let name, !GearName.isUnspecified(name) else { return nil }
        return GearName.shown(name)
    }

    /// A summary with the upload's gear as it is now (changed on the upload's page).
    public static func withGear(_ s: RunSummary, _ u: Upload) -> RunSummary {
        var s = s
        s.foil = gear(u.foil)
        s.board = gear(u.board)
        return s
    }

    /// As a summary for the list: the upload's gear and activity on it.
    public static func summary(_ u: Upload, _ p: Processed, rules: RunRules) -> RunSummary {
        summary(id: u.id, p, rules: rules, activity: u.summary?.activity, foil: gear(u.foil), board: gear(u.board))
    }
}

/// What the phone computed, as a run check (dwp #195, POST /app/run-checks):
/// keyed as runs.json and dwlist, times epoch seconds, the beaches by id
/// (start_pos, end_pos), every key there even when null, so a stat the
/// phone couldn't work out is compared too. Mirrors LocalRun.checkStats.
public struct RunCheckStats: Encodable, Equatable, Sendable {
    public var stats: ImportStats.Stats

    public init(_ stats: ImportStats.Stats) { self.stats = stats }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// The keys db/schema.sql's run_check_diffs compares.
    public static let keys = ["ts", "distance_km", "duration_sec", "avg_speed_kmh", "max_speed_kmh", "max_speed_1k",
                              "max_distance", "min_foiling_hr", "avg_foiling_hr", "longest_segment_distance",
                              "longest_segment_start", "longest_segment_end", "paddle_up_count",
                              "distance_to_first_paddle_up", "distance_on_foil", "duration_on_foil", "course_start",
                              "course_end", "course_sec", "course_distance", "start_pos", "end_pos"]

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        let s = stats
        let nums: [(String, Double?)] = [
            ("ts", s.ts), ("distance_km", s.distanceKm), ("duration_sec", s.durationSec), ("avg_speed_kmh", s.avgSpeedKmh),
            ("max_speed_kmh", s.maxSpeedKmh), ("max_speed_1k", s.maxSpeed1k), ("max_distance", s.maxDistance),
            ("min_foiling_hr", s.minFoilingHr), ("avg_foiling_hr", s.avgFoilingHr),
            ("longest_segment_distance", s.longestSegmentDistance), ("longest_segment_start", s.longestSegmentStart),
            ("longest_segment_end", s.longestSegmentEnd), ("distance_to_first_paddle_up", s.distanceToFirstPaddleUp),
            ("distance_on_foil", s.distanceOnFoil), ("duration_on_foil", s.durationOnFoil),
            ("course_start", s.courseStart), ("course_end", s.courseEnd), ("course_sec", s.courseSec),
            ("course_distance", s.courseDistance),
        ]
        for (k, v) in nums { try c.encode(v, forKey: Key(k)) }
        try c.encode(s.paddleUpCount, forKey: Key("paddle_up_count"))
        try c.encode(s.startBeach, forKey: Key("start_pos"))
        try c.encode(s.endBeach, forKey: Key("end_pos"))
    }
}
