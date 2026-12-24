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
            let n = rules.land.nearest(f.lat, f.lon)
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
            windAvg: nil, windGust: nil, windDir: nil, effort: nil, activeKcal: nil)
    }
}
