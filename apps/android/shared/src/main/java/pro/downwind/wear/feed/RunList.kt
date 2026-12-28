package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale

// A rider's runs as the site publishes them (dwp #103/#104): runs.csv's
// rows, each run's track (data.csv) and precomputed numbers (run.json,
// db/app-json.mjs), who rode along (together.csv) and the buoy at the
// time (run_buoy.csv). Parsing only, no network: SiteFiles fetches.
// Mirrors apps/apple/DwpFeed/Sources/DwpFeed/RunList.swift; keep them in step.

/**
 * One row of runs.csv (db/export-lists.sql). Units as published: km and
 * km/h for distance_km and speeds, meters for the other distances, seconds
 * for durations.
 */
@Serializable
data class RunSummary(
    val id: String,
    /** Epoch seconds. */
    val start: Double,
    val durationSec: Double,
    val distanceKm: Double,
    val maxSpeedKmh: Double? = null,
    /** The best km's speed, km/h (dwp #135): shown as its pace, m:ss. */
    val bestKmKmh: Double? = null,
    val startBeach: String = UNKNOWN_BEACH,
    val endBeach: String = UNKNOWN_BEACH,
    val region: String = UNKNOWN_REGION,
    val activity: String? = null,
    /** Not a downwinder (dwp #98): listed, but not counted. */
    val downwind: Boolean = true,
    val foil: String? = null,
    val board: String? = null,
    /** The foil's tail (stabilizer), dwp #140. */
    val tail: String? = null,
    val hasTrack: Boolean = true,
    val distanceOnFoil: Double? = null,
    val durationOnFoil: Double? = null,
    val paddleUps: Int? = null,
    val firstPaddleUp: Double? = null,
    val maxDistanceFromLand: Double? = null,
    val avgFoilingHr: Double? = null,
    val minFoilingHr: Double? = null,
    val longestSegment: Double? = null,
    /** Seconds from the start beach's start line to the end beach's finish line (dwp #138), null when it didn't cross both. */
    val courseSec: Double? = null,
    /** When it crossed the start line (epoch seconds), with courseSec. */
    val courseStart: Double? = null,
    /** The wind during the run: average, gusts (knots) and direction. */
    val windAvg: Double? = null,
    val windGust: Double? = null,
    val windDir: Double? = null,
    val effort: Double? = null,
    val activeKcal: Double? = null,
    /** Worked out on this phone from a run the server hasn't imported yet (LocalRun, dwp #176): id is the upload's. */
    val local: Boolean = false,
    /** Every kind of its gear, kind -> name (runs.csv's gear JSON, dwp #187); null in an older export. */
    val gear: Map<String, String>? = null,
) {
    val end: Double get() = start + durationSec

    /**
     * All its gear for a run page's subtitle, in activities.csv's kind order
     * (foil, tail, board, then wing, kite, ...): "Armstrong HA925, KT SuperK
     * 70L, Duotone Unit 5.5"; foil areas left off. Without the gear column,
     * foil and board. Null with none.
     */
    val gearText: String? get() {
        val order = listOf("foil", "tail", "board")
        val all = gear ?: listOfNotNull(foil?.let { "foil" to it }, tail?.let { "tail" to it }, board?.let { "board" to it }).toMap()
        fun rank(k: String) = order.indexOf(k).let { if (it < 0) order.size else it }
        val names = all.entries.sortedWith(compareBy({ rank(it.key) }, { it.key }))
            .map { it.value.replace(Regex("""\s+\d+\.\d+ cm2"""), "") }
            .filter { it.isNotEmpty() && it != "unspecified" && !it.startsWith("unknown") }
        return names.takeIf { it.isNotEmpty() }?.joinToString(", ")
    }
    val onFoilFraction: Double? get() = distanceOnFoil?.let { if (distanceKm > 0) it / (1000 * distanceKm) else null }

    companion object {
        /** Unknown beaches as the site says them (data.js UNKNOWN_BEACH, _REGION). */
        const val UNKNOWN_BEACH = "Unknown"
        const val UNKNOWN_REGION = "Elsewhere"
    }
}

/** A CSV header's column lookup, by name, tolerant of missing columns (older exports) and short rows. */
internal class Columns(head: List<String>) {
    private val index = HashMap<String, Int>().apply { head.forEachIndexed { i, h -> putIfAbsent(h, i) } }

    fun text(row: List<String>, name: String): String? {
        val i = index[name] ?: return null
        return if (i < row.size) row[i].trim().ifEmpty { null } else null
    }

    fun num(row: List<String>, name: String): Double? = text(row, name)?.toDoubleOrNull()?.takeIf { it.isFinite() }
}

object RunList {
    /** Further from land than this (m) is the wrong coastline: unknown (data.js MAX_LAND_DIST). */
    const val MAX_LAND_DIST = 60000.0

    /** runs.csv's rows, newest first. A row without an id or start is skipped. */
    fun fromCsv(csv: String): List<RunSummary> {
        val rows = Csv.parse(csv)
        val col = Columns(rows.firstOrNull() ?: return emptyList())
        return rows.drop(1).mapNotNull { row ->
            val id = col.text(row, "id") ?: return@mapNotNull null
            val ts = col.num(row, "ts") ?: return@mapNotNull null
            RunSummary(
                id = id,
                start = ts,
                durationSec = col.num(row, "duration_sec") ?: 0.0,
                distanceKm = col.num(row, "distance_km") ?: 0.0,
                maxSpeedKmh = col.num(row, "max_speed_kmh"),
                bestKmKmh = col.num(row, "max_speed_1k"),
                startBeach = col.text(row, "start_beach") ?: RunSummary.UNKNOWN_BEACH,
                endBeach = col.text(row, "end_beach") ?: RunSummary.UNKNOWN_BEACH,
                region = col.text(row, "region") ?: RunSummary.UNKNOWN_REGION,
                activity = col.text(row, "activity"),
                downwind = col.text(row, "downwind") != "false",
                foil = col.text(row, "foil"),
                board = col.text(row, "board"),
                tail = col.text(row, "tail"),
                hasTrack = col.text(row, "has_track") != "false",
                distanceOnFoil = col.num(row, "distance_on_foil"),
                durationOnFoil = col.num(row, "duration_on_foil"),
                paddleUps = col.num(row, "paddle_up_count")?.toInt(),
                firstPaddleUp = col.num(row, "distance_to_first_paddle_up"),
                maxDistanceFromLand = col.num(row, "max_distance")?.takeIf { it <= MAX_LAND_DIST },
                avgFoilingHr = col.num(row, "avg_foiling_hr"),
                minFoilingHr = col.num(row, "min_foiling_hr"),
                longestSegment = col.num(row, "longest_segment_distance"),
                courseSec = col.num(row, "course_sec"),
                courseStart = col.text(row, "course_start")?.let { StationWind.epoch(it) },
                windAvg = col.num(row, "avg_wavg"),
                windGust = col.num(row, "avg_wgust"),
                windDir = col.num(row, "avg_wdir"),
                effort = col.num(row, "effort"),
                activeKcal = col.num(row, "active_kcal"),
                gear = col.text(row, "gear")?.let { gearJson(it) },
            )
        }.sortedByDescending { it.start }
    }

    /** runs.csv's gear column, {"foil": "F4 Orca 685", ...}. */
    internal fun gearJson(text: String): Map<String, String>? = runCatching {
        (kotlinx.serialization.json.Json.parseToJsonElement(text) as? kotlinx.serialization.json.JsonObject)
            ?.mapNotNull { (k, v) -> (v as? kotlinx.serialization.json.JsonPrimitive)?.takeIf { it.isString }?.content?.let { k to it } }
            ?.toMap()
    }.getOrNull()

    private val monthFormat = DateTimeFormatter.ofPattern("MMMM yyyy", Locale.US).withZone(FeedTime.hawaii)

    /** Runs grouped by Hawaii month, newest first: ("December 2026", runs). */
    fun byMonth(runs: List<RunSummary>): List<Pair<String, List<RunSummary>>> {
        val out = ArrayList<Pair<String, MutableList<RunSummary>>>()
        for (r in runs) {
            val m = monthFormat.format(Instant.ofEpochMilli((r.start * 1000).toLong()))
            if (out.lastOrNull()?.first == m) out.last().second.add(r) else out.add(m to mutableListOf(r))
        }
        return out
    }
}

/** Someone else who did one of the rider's runs (together.csv). */
@Serializable
data class RodeWith(val rider: String, val runId: String, /** Seconds the runs overlapped. */ val overlapSec: Double? = null)

object Together {
    /** Run id -> who rode along, longest overlap first. */
    fun fromCsv(csv: String): Map<String, List<RodeWith>> {
        val rows = Csv.parse(csv)
        val col = Columns(rows.firstOrNull() ?: return emptyMap())
        val out = HashMap<String, MutableList<RodeWith>>()
        for (row in rows.drop(1)) {
            val id = col.text(row, "id") ?: continue
            val rider = col.text(row, "other_rider") ?: continue
            val other = col.text(row, "other_id") ?: continue
            out.getOrPut(id) { mutableListOf() }.add(RodeWith(rider, other, col.num(row, "overlap_sec")))
        }
        return out.mapValues { (_, v) -> v.sortedByDescending { it.overlapSec ?: 0.0 } }
    }
}

/** The Pauwela buoy's primary swell nearest a North Shore run's middle (run_buoy.csv): feet, seconds, degrees from. */
@Serializable
data class RunBuoy(val heightFt: Double, val periodSec: Double, val direction: Double)

object RunBuoys {
    /** Run id -> its buoy reading; runs with none are left out. */
    fun fromCsv(csv: String): Map<String, RunBuoy> {
        val rows = Csv.parse(csv)
        val col = Columns(rows.firstOrNull() ?: return emptyMap())
        val out = HashMap<String, RunBuoy>()
        for (row in rows.drop(1)) {
            val id = col.text(row, "dwid") ?: continue
            if (id in out) continue
            val h = col.num(row, "primary_height") ?: continue
            val p = col.num(row, "primary_period") ?: continue
            val d = col.num(row, "primary_direction") ?: continue
            out[id] = RunBuoy(h, p, d)
        }
        return out
    }
}

/** One reading of a run's track. Synthesized points have a place and time but no speed or heart rate. */
@Serializable
data class TrackPoint(
    /** Epoch seconds. */
    val t: Double,
    val lat: Double,
    val lon: Double,
    /** km/h. */
    val speed: Double? = null,
    val hr: Double? = null,
    /** Meters from the start. */
    val distance: Double = 0.0,
    val distanceToLand: Double? = null,
    val synthetic: Boolean = false,
    /** The nearest land to this point (publish's nearest_land_lat/lon). */
    val landLat: Double? = null,
    val landLon: Double? = null,
)

object Track {
    /** data.csv's points in time order; rows without a position are skipped. */
    fun fromCsv(csv: String): List<TrackPoint> {
        val rows = Csv.parse(csv)
        val col = Columns(rows.firstOrNull() ?: return emptyList())
        return rows.drop(1).mapNotNull { row ->
            val t = col.num(row, "tsi") ?: return@mapNotNull null
            val lat = col.num(row, "lat") ?: return@mapNotNull null
            val lon = col.num(row, "lon") ?: return@mapNotNull null
            TrackPoint(t, lat, lon, col.num(row, "speed"), col.num(row, "hr"), col.num(row, "distance") ?: 0.0,
                col.num(row, "distance_to_land")?.takeIf { it <= RunList.MAX_LAND_DIST },
                col.text(row, "synthetic") == "true", col.num(row, "nearest_land_lat"), col.num(row, "nearest_land_lon"))
        }.sortedBy { it.t }
    }

    /**
     * The points needed to draw the track's shape to within [tolerance] meters (Douglas-Peucker), for the
     * map. Every nth point cuts the corners off turns; this keeps them and drops the straight stretches.
     */
    fun simplify(p: List<TrackPoint>, tolerance: Double = 1.0): List<TrackPoint> {
        if (p.size <= 2) return p
        val k = kotlin.math.cos(p[0].lat * Math.PI / 180)
        val m = 111_320.0
        val xs = DoubleArray(p.size) { p[it].lon * k * m }
        val ys = DoubleArray(p.size) { p[it].lat * m }
        val keep = BooleanArray(p.size)
        keep[0] = true
        keep[p.size - 1] = true
        val stack = ArrayDeque<Pair<Int, Int>>()
        stack.addLast(0 to p.size - 1)
        while (stack.isNotEmpty()) {
            val (a, b) = stack.removeLast()
            if (b <= a + 1) continue
            val dx = xs[b] - xs[a]
            val dy = ys[b] - ys[a]
            val len = maxOf(1e-9, kotlin.math.sqrt(dx * dx + dy * dy))
            var far = 0.0
            var at = a
            for (i in a + 1 until b) {
                val d = kotlin.math.abs(dy * (xs[i] - xs[a]) - dx * (ys[i] - ys[a])) / len
                if (d > far) { far = d; at = i }
            }
            if (far > tolerance) {
                keep[at] = true
                stack.addLast(a to at)
                stack.addLast(at to b)
            }
        }
        return p.filterIndexed { i, _ -> keep[i] }
    }

    /** The recorded point furthest from land (the run's max_distance), null with no distances. */
    fun furthestFromLand(points: List<TrackPoint>): TrackPoint? =
        points.filter { !it.synthetic && it.distanceToLand != null }.maxByOrNull { it.distanceToLand!! }

    /** The reading at or just before t (the scrub's reading). */
    fun at(t: Double, points: List<TrackPoint>): TrackPoint? {
        if (points.isEmpty()) return null
        var lo = 0
        var hi = points.size - 1
        while (lo < hi) {
            val mid = (lo + hi + 1) / 2
            if (points[mid].t <= t) lo = mid else hi = mid - 1
        }
        return points[lo]
    }
}

/** A run's numbers worked out by publish with the site's own code (run.json, db/app-json.mjs). */
@Serializable
data class RunDetail(
    val v: Int,
    val id: String,
    val show: Show,
    val zones: Zones? = null,
    val splits: List<Split> = emptyList(),
    val segments: List<Segment> = emptyList(),
    @SerialName("fastest_km") val fastestKm: FastestKm? = null,
    val callouts: List<Callout> = emptyList(),
    /** The run's trim (dwp #142): null if it was never trimmed. */
    val trim: Trim? = null,
    /** Readings left out of the top speed as GPS glitches (dwp #112, #130): [epoch seconds, km/h] each. */
    val dropped: List<List<Double>> = emptyList(),
    /** The run's pins as the rider wants them shown (dwp #192, Pins.kt). */
    val pins: List<RunPin> = emptyList(),
) {
    /**
     * What a trim left off the run's ends (not in its track), and whether it
     * was the automatic one (on land) or by hand. An undone trim has nothing cut.
     */
    @Serializable
    data class Trim(
        val auto: Boolean = false,
        val head: Cut = Cut(),
        val tail: Cut = Cut(),
        /** The kept part's ends, epoch seconds; null for an end not trimmed (and in an older run.json). */
        @SerialName("start_tsi") val startTsi: Double? = null,
        @SerialName("end_tsi") val endTsi: Double? = null,
    ) {
        val seconds: Double get() = head.seconds + tail.seconds
        val distance: Double get() = head.distance + tail.distance
        /** Anything cut at all. */
        val trimmed: Boolean get() = head.points.isNotEmpty() || tail.points.isNotEmpty()

        /** points: [t, lat, lon] each. */
        @Serializable
        data class Cut(val seconds: Double = 0.0, val distance: Double = 0.0, val points: List<List<Double>> = emptyList())
    }

    /** Which parts of the run page apply (web relevance.js, dwp #118). */
    @Serializable
    data class Show(val foil: Boolean = true, val downwind: Boolean = true, val foilDownwind: Boolean = true)

    /** Time in heart rate zones: bounds are zones 2-5's lower edges (bpm), seconds one per zone from zone 1. */
    @Serializable
    data class Zones(val bounds: List<Double>, val from: String, val seconds: List<Double>)

    @Serializable
    data class Split(
        val split: Int,
        @SerialName("from_tsi") val fromT: Double,
        @SerialName("to_tsi") val toT: Double,
        @SerialName("min_speed") val minSpeed: Double? = null,
        @SerialName("avg_speed") val avgSpeed: Double? = null,
        @SerialName("max_speed") val maxSpeed: Double? = null,
        /** Minutes per km. */
        @SerialName("avg_pace") val avgPace: Double? = null,
        @SerialName("min_hr") val minHr: Double? = null,
        @SerialName("avg_hr") val avgHr: Double? = null,
        @SerialName("max_hr") val maxHr: Double? = null,
    )

    @Serializable
    data class Segment(
        val label: String,
        val up: Boolean,
        @SerialName("from_tsi") val fromT: Double,
        @SerialName("to_tsi") val toT: Double,
        val duration: Double,
        val distance: Double,
        @SerialName("speed_avg") val speedAvg: Double? = null,
        @SerialName("speed_max") val speedMax: Double? = null,
        /** Minutes the segment's best km took. */
        @SerialName("best_km") val bestKm: Double? = null,
        @SerialName("hr_avg") val hrAvg: Double? = null,
        /** "out" or "in" while paddling out or in, else null. */
        val paddle: String? = null,
        /** Meters from land, on average. */
        @SerialName("land_avg") val landAvg: Double? = null,
    )

    @Serializable
    data class FastestKm(
        @SerialName("from_tsi") val fromT: Double,
        @SerialName("to_tsi") val toT: Double,
        val kmh: Double,
        /** Seconds the km took. */
        val duration: Double,
    )

    /** A mark on the map: top speed, furthest from land, a milestone. */
    @Serializable
    data class Callout(@SerialName("tsi") val t: Double? = null, val lat: Double, val lon: Double, val icon: String, val text: String, val detail: String? = null)

    companion object {
        fun fromJson(text: String): RunDetail? = runCatching { FeedClient.json.decodeFromString(serializer(), text) }.getOrNull()
    }
}
