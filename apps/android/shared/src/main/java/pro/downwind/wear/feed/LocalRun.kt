package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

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
            // no coastline yet (RunRules.EMPTY): no nearest land, so no trim and no distance from land
            val (nlat, nlon) = if (rules.coast.isEmpty()) null to null else rules.land.nearest(f.lat, f.lon)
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
            local = true,
        )
    }

    /**
     * What the phone computed, as a run check (dwp #195, POST /app/run-checks):
     * keyed as runs.json and dwlist, times epoch seconds, the beaches by id
     * (start_pos, end_pos). The database sets it beside what the import made.
     */
    fun checkStats(s: ImportStats.Stats): JsonObject {
        fun n(v: Number?) = v?.let(::JsonPrimitive) ?: JsonNull
        return JsonObject(mapOf(
            "ts" to n(s.ts), "distance_km" to n(s.distanceKm), "duration_sec" to n(s.durationSec),
            "avg_speed_kmh" to n(s.avgSpeedKmh), "max_speed_kmh" to n(s.maxSpeedKmh), "max_speed_1k" to n(s.maxSpeed1k),
            "max_distance" to n(s.maxDistance), "min_foiling_hr" to n(s.minFoilingHr), "avg_foiling_hr" to n(s.avgFoilingHr),
            "longest_segment_distance" to n(s.longestSegmentDistance), "longest_segment_start" to n(s.longestSegmentStart),
            "longest_segment_end" to n(s.longestSegmentEnd), "paddle_up_count" to n(s.paddleUpCount),
            "distance_to_first_paddle_up" to n(s.distanceToFirstPaddleUp), "distance_on_foil" to n(s.distanceOnFoil),
            "duration_on_foil" to n(s.durationOnFoil), "course_start" to n(s.courseStart), "course_end" to n(s.courseEnd),
            "course_sec" to n(s.courseSec), "course_distance" to n(s.courseDistance),
            "start_pos" to (s.startBeach?.let(::JsonPrimitive) ?: JsonNull), "end_pos" to (s.endBeach?.let(::JsonPrimitive) ?: JsonNull),
        ))
    }

    /** The run an upload became on the server, from its report (run id, or the link's ?id=). */
    fun serverRun(u: Upload): String? =
        (u.report?.run ?: u.report?.url?.substringAfter("id=", "")?.substringBefore('&')?.takeIf { it.isNotEmpty() })
            ?.lowercase()

    /** Whether an upload is a run to list from the phone: the server may yet import it. */
    fun listed(u: Upload): Boolean = u.state != UploadState.TRIAL && u.state != UploadState.BACKUP && u.trial != true

    /**
     * The runs list with the phone's own runs in it: each listed upload's
     * computed summary until the server's runs.csv has the run it became,
     * newest first. computed is by upload id.
     *
     * An imported upload whose run runs.csv doesn't have is also left out
     * when its time overlaps a run runs.csv does have (dwp #196): a later
     * copy from another device merged with it (#149) and replaced the run
     * its report names, as an import replaces any overlapping run.
     */
    fun merged(log: UploadLog, server: List<RunSummary>, computed: Map<String, RunSummary>): List<RunSummary> {
        val have = server.map { it.id.lowercase() }.toSet()
        val mine = log.uploads.filter(::listed).mapNotNull { u ->
            val s = computed[u.id] ?: return@mapNotNull null
            val r = serverRun(u) ?: return@mapNotNull s
            s.takeUnless { r in have || server.any { overlaps(it, s) } }
        }
        return if (mine.isEmpty()) server else (mine + server).sortedByDescending { it.start }
    }

    internal fun overlaps(a: RunSummary, b: RunSummary): Boolean = a.start < b.end && b.start < a.end

    /** A summary with the upload's gear as it is now (changed on the upload's page). */
    fun summaryGear(s: RunSummary, u: Upload): RunSummary = s.copy(
        foil = u.foil.takeUnless { GearName.isUnspecified(it) }?.let(GearName::shown),
        board = u.board?.takeUnless { GearName.isUnspecified(it) }?.let(GearName::shown))

    /** As a summary for the list: the upload's gear and activity on it. */
    fun summary(u: Upload, p: Processed, rules: RunRules): RunSummary =
        summary(u.id, p, rules, activity = u.summary?.activity,
            foil = u.foil.takeUnless { GearName.isUnspecified(it) }?.let(GearName::shown),
            board = u.board?.takeUnless { GearName.isUnspecified(it) }?.let(GearName::shown))
}
