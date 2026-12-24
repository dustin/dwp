package pro.downwind.wear.feed

/**
 * A run's stats worked out on the phone from its GPX (dwp #176), before
 * the server has it: the importer's steps in order (GpxFilter, NearestLand,
 * the automatic trim, ImportStats) with runs/run-rules.json. What the
 * server computes later replaces it; RunCorpusTest checks the two agree on
 * every corpus run with a GPX. Wind, swell and tides come from the server.
 */
object LocalRun {
    class Processed(val points: List<ImportStats.Point>, val trim: ImportStats.Trim?,
                    val stats: ImportStats.Stats, val rulesVersion: Int)

    /** The GPX's trackpoints as the importer stores them (dws). */
    fun points(gpx: ByteArray, rules: RunRules): List<ImportStats.Point> =
        GpxFilter.filter(gpx).map { f ->
            val (nlat, nlon) = rules.land.nearest(f.lat, f.lon)
            // import.sql keeps no heart rate of 0 (nullif)
            ImportStats.Point(f.tsi, f.lat, f.lon, f.speedKmh, f.hr?.takeIf { it != 0 }, f.distanceM, nlat, nlon)
        }

    /** trim: the run's own (one made by hand); else the automatic one. */
    fun process(gpx: ByteArray, rules: RunRules, trim: ImportStats.Trim? = null): Processed {
        val pts = points(gpx, rules)
        val t = trim ?: ImportStats.autoTrim(pts)
        return Processed(pts, t, ImportStats.stats(pts, t, emptyList(), emptyList(), rules.edges), rules.version)
    }

    /** As a runs.csv row would have it, for the runs list. */
    fun summary(id: String, p: Processed, rules: RunRules, activity: String? = null, downwind: Boolean = true,
                foil: String? = null, board: String? = null): RunSummary {
        val s = p.stats
        val start = s.startBeach?.let { rules.beaches[it] }
        return RunSummary(
            id = id,
            start = s.ts ?: p.points.firstOrNull()?.tsi ?: 0.0,
            durationSec = s.durationSec ?: 0.0,
            distanceKm = s.distanceKm ?: 0.0,
            maxSpeedKmh = s.maxSpeedKmh,
            bestKmKmh = s.maxSpeed1k,
            startBeach = start?.first ?: RunSummary.UNKNOWN_BEACH,
            endBeach = s.endBeach?.let { rules.beaches[it]?.first } ?: RunSummary.UNKNOWN_BEACH,
            region = start?.second ?: RunSummary.UNKNOWN_REGION,
            activity = activity, downwind = downwind, foil = foil, board = board,
            distanceOnFoil = s.distanceOnFoil, durationOnFoil = s.durationOnFoil,
            paddleUps = s.paddleUpCount, firstPaddleUp = s.distanceToFirstPaddleUp,
            maxDistanceFromLand = s.maxDistance, avgFoilingHr = s.avgFoilingHr, minFoilingHr = s.minFoilingHr,
            longestSegment = s.longestSegmentDistance, courseSec = s.courseSec, courseStart = s.courseStart,
        )
    }
}
