package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt

// Other riders in the app (dwp #108): who allows what (runs/riders.csv),
// the versus page (summary.json's versus, worked out by publish with the
// site's versus.js) and two runs on one clock for rode together and
// compare. Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Versus.swift.

/** One rider in runs/riders.csv and what they allow; an empty flag is yes. */
data class SiteRider(
    val rider: String,
    /** How they're shown where a name is: theirs, else their username as it is. */
    val name: String,
    val versus: Boolean = true,
    val compare: Boolean = true,
    val together: Boolean = true,
    /** The name they set (riders.name, bot !name or the app, dwp #213), null for none. */
    val named: String? = null,
) {
    companion object {
        fun list(csv: String): List<SiteRider> {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return emptyList()
            val col = Columns(head)
            fun flag(row: List<String>, k: String) = col.text(row, k)?.lowercase() != "false"
            return rows.drop(1).mapNotNull { row ->
                val r = col.text(row, "rider") ?: return@mapNotNull null
                val named = col.text(row, "name")
                SiteRider(r, named ?: r,
                    flag(row, "versus"), flag(row, "compare"), flag(row, "together"), named)
            }
        }
    }
}

/** A record on the versus page: the value and the run that set it. */
data class VersusRecord(
    val key: String,
    val label: String,
    val lower: Boolean = false,
    val value: Double? = null,
    val display: String? = null,
    val runId: String? = null,
    val ts: Double? = null,
    val route: String? = null,
)

/** One rider's side of the versus page, as publish worked it out. */
data class VersusSide(
    val year: Int,
    /** Epoch seconds. */
    val first: Double? = null,
    val latest: Double? = null,
    /** The groups' numbers by versus.js's names (total, this_year, recent, avg). */
    val groups: Map<String, Map<String, Double>> = emptyMap(),
    val spotCount: Int = 0,
    /** km a month, the last twelve, oldest first. */
    val months: List<Double> = emptyList(),
    val records: List<VersusRecord> = emptyList(),
) {
    fun value(group: String, key: String): Double? = groups[group]?.get(key)

    companion object {
        private fun num(e: JsonElement?): Double? = (e as? JsonPrimitive)?.doubleOrNull
        private fun str(e: JsonElement?): String? = (e as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

        fun from(e: JsonElement?): VersusSide? {
            val o = e as? JsonObject ?: return null
            val year = num(o["year"])?.toInt() ?: return null
            return VersusSide(
                year = year, first = num(o["first"]), latest = num(o["latest"]),
                groups = listOf("total", "this_year", "recent", "avg").associateWith { g ->
                    (o[g] as? JsonObject)?.entries?.mapNotNull { (k, v) -> num(v)?.let { k to it } }?.toMap() ?: emptyMap()
                },
                spotCount = num(o["spot_count"])?.toInt() ?: 0,
                months = (o["months"] as? JsonArray)?.map { num(it) ?: 0.0 } ?: emptyList(),
                records = (o["records"] as? JsonArray)?.mapNotNull { re ->
                    val r = re as? JsonObject ?: return@mapNotNull null
                    val key = str(r["key"]) ?: return@mapNotNull null
                    val label = str(r["label"]) ?: return@mapNotNull null
                    VersusRecord(key, label, (r["lower"] as? JsonPrimitive)?.booleanOrNull ?: false, num(r["value"]),
                        str(r["display"]), str(r["id"]), num(r["ts"]), str(r["route"]))
                } ?: emptyList(),
            )
        }
    }
}

/** One row of the versus page: which number, how it reads, which way wins. */
data class VersusRow(
    val label: String,
    val group: String,
    val key: String,
    val unit: Unit,
    val lower: Boolean = false,
    val neutral: Boolean = false,
) {
    enum class Unit { COUNT, KM, KM1, HOURS, KMH, PERCENT, BPM, DECIMAL, KNOTS, SEGMENT_KM }

    fun text(v: Double?): String {
        if (v == null || !v.isFinite()) return "–"
        return when (unit) {
            Unit.COUNT -> GearCard.text(v, GearUnit.COUNT)
            Unit.KM -> Units.current.let { u -> "${GearCard.text(u.distanceOf(v * 1000), GearUnit.COUNT)} ${u.distanceLabel}" }
            Unit.KM1 -> Units.current.distanceKm(v, 1)
            Unit.HOURS -> "${GearCard.text(v, GearUnit.COUNT)} h"
            Unit.KMH -> Units.current.speed(v)
            Unit.PERCENT -> String.format(Locale.US, "%.0f%%", v * 100)
            Unit.BPM -> "${v.roundToInt()} bpm"
            Unit.DECIMAL -> String.format(Locale.US, "%.1f", v)
            Unit.KNOTS -> String.format(Locale.US, "%.0f kn", v)
            Unit.SEGMENT_KM -> Units.current.distanceKm(v / 1000, 1)
        }
    }

    companion object {
        /** -1 a wins, 1 b wins, 0 neither (a tie, a missing side, or neutral). */
        fun winner(a: Double?, b: Double?, lower: Boolean, neutral: Boolean = false): Int {
            if (neutral || a == null || b == null || !a.isFinite() || !b.isFinite() || a == b) return 0
            return if (if (lower) a < b else a > b) -1 else 1
        }

        val allTime = listOf(
            VersusRow("Runs", "total", "n", Unit.COUNT),
            VersusRow("Distance", "total", "km", Unit.KM),
            VersusRow("Distance on foil", "total", "foilKm", Unit.KM),
            VersusRow("Time on water", "total", "h", Unit.HOURS),
            VersusRow("Time on foil", "total", "foilH", Unit.HOURS),
            VersusRow("Paddle ups", "total", "paddleUps", Unit.COUNT),
        )

        fun thisYear(y: Int) = listOf(
            VersusRow("Runs in $y", "this_year", "n", Unit.COUNT),
            VersusRow("Distance in $y", "this_year", "km", Unit.KM),
            VersusRow("On foil in $y", "this_year", "foilKm", Unit.KM),
            VersusRow("Hours in $y", "this_year", "h", Unit.HOURS),
            VersusRow("Runs, last 90 days", "recent", "n", Unit.COUNT),
            VersusRow("Distance, last 90 days", "recent", "km", Unit.KM),
            VersusRow("Days on water, last 90", "recent", "days", Unit.COUNT),
        )

        val average = listOf(
            VersusRow("Distance", "avg", "km", Unit.KM1),
            VersusRow("Speed", "avg", "speed", Unit.KMH),
            VersusRow("Foiling speed", "avg", "foilSpeed", Unit.KMH),
            VersusRow("Top speed", "avg", "topSpeed", Unit.KMH),
            VersusRow("On foil", "avg", "onFoil", Unit.PERCENT),
            VersusRow("Longest foil", "avg", "segment", Unit.SEGMENT_KM),
            VersusRow("Paddle ups", "avg", "paddleUps", Unit.DECIMAL, lower = true),
            VersusRow("Foiling HR", "avg", "hr", Unit.BPM, lower = true),
            VersusRow("Min foiling HR", "avg", "minHr", Unit.BPM, lower = true),
            VersusRow("Wind", "avg", "wind", Unit.KNOTS, neutral = true),
        )
    }
}

/** The course both riders have times on: each one's best. */
data class SharedCourse(val name: String, val a: Double, val b: Double, val aRuns: Int, val bRuns: Int) {
    companion object {
        /** The courses both have, the one ridden most between them first. */
        fun of(a: RiderSummary, b: RiderSummary): List<SharedCourse> = a.courses.mapNotNull { ca ->
            val cb = b.courses.firstOrNull { it.start == ca.start && it.end == ca.end } ?: return@mapNotNull null
            SharedCourse("${ca.start} → ${ca.end}", ca.best, cb.best, ca.runs.size, cb.runs.size)
        }.sortedByDescending { it.aRuns + it.bRuns }
    }
}

/**
 * Two (or more) runs on one clock: rode together on the time of day,
 * compared runs from each one's start. Where each was at a moment, and
 * who's ahead. Who's ahead is the site's whos-ahead.js
 * rule, checked by testcases/whos-ahead.json: progress is a run's place
 * projected onto the first run's start-to-finish line, so devices that
 * measure distance differently don't decide it; on a loop (that line under
 * LOOP_M) it's the distance the run's device covered.
 */
class RunsOnOneClock(tracks: List<List<TrackPoint>>, together: Boolean) {
    val tracks: List<List<TrackPoint>> = tracks.map { t -> t.filter { !it.synthetic } }
    /** Each track's offset onto the clock: 0 together, its start compared. */
    val offsets: List<Double> = this.tracks.map { if (together) 0.0 else it.firstOrNull()?.t ?: 0.0 }
    val start: Double
    val end: Double
    /** The first run's start-to-finish line, null on a loop. */
    private val line: Line?

    private class Line(val lat: Double, val lon: Double, val kx: Double, val ux: Double, val uy: Double)

    init {
        val starts = this.tracks.indices.mapNotNull { i -> this.tracks[i].firstOrNull()?.let { it.t - offsets[i] } }
        val ends = this.tracks.indices.mapNotNull { i -> this.tracks[i].lastOrNull()?.let { it.t - offsets[i] } }
        start = starts.minOrNull() ?: 0.0
        end = maxOf(ends.maxOrNull() ?: 0.0, start)
        val t0 = this.tracks.firstOrNull().orEmpty()
        line = if (t0.size < 2) null else {
            val s0 = t0.first()
            val s1 = t0.last()
            val kx = 111320 * cos(s0.lat * PI / 180)
            val ux = (s1.lon - s0.lon) * kx
            val uy = (s1.lat - s0.lat) * KY
            val len = hypot(ux, uy)
            if (len < LOOP_M) null else Line(s0.lat, s0.lon, kx, ux / len, uy / len)
        }
    }

    /** The clock at fraction f (0..1) of the way through. */
    fun clock(f: Double): Double = start + (end - start) * f.coerceIn(0.0, 1.0)

    /** Where track i was at clock c, between its points; its first point before it starts, its last after it ends. */
    fun at(i: Int, c: Double): TrackPoint? {
        val pts = tracks[i]
        val first = pts.firstOrNull() ?: return null
        val last = pts.last()
        val t = c + offsets[i]
        if (t <= first.t) return first
        if (t >= last.t) return last
        var lo = 0
        var hi = pts.size - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) / 2
            if (pts[mid].t <= t) lo = mid else hi = mid
        }
        val a = pts[lo]
        val b = pts[hi]
        val f = if (b.t > a.t) (t - a.t) / (b.t - a.t) else 0.0
        return a.copy(
            t = t, lat = a.lat + (b.lat - a.lat) * f, lon = a.lon + (b.lon - a.lon) * f,
            distance = a.distance + (b.distance - a.distance) * f,
            speed = if (a.speed != null && b.speed != null) a.speed + (b.speed - a.speed) * f else a.speed,
        )
    }

    /** Meters of progress track i had made at clock c. */
    fun progress(i: Int, c: Double): Double? {
        val p = at(i, c) ?: return null
        val l = line ?: return p.distance
        return (p.lon - l.lon) * l.kx * l.ux + (p.lat - l.lat) * KY * l.uy
    }

    /** Meters track 0 was ahead of track 1 at clock c (negative: behind). */
    fun ahead(c: Double): Double? {
        if (tracks.size < 2) return null
        val a = progress(0, c) ?: return null
        val b = progress(1, c) ?: return null
        return a - b
    }

    /** The track leading at clock c and by how many meters over the next (the earlier track on a tie); null with fewer than two. */
    fun leader(c: Double): Pair<Int, Double>? {
        val ps = tracks.indices.mapNotNull { i -> progress(i, c)?.let { i to it } }
            .sortedWith(compareByDescending<Pair<Int, Double>> { it.second }.thenBy { it.first })
        if (ps.size < 2) return null
        return ps[0].first to ps[0].second - ps[1].second
    }

    /** Whether there's no start-to-finish line to measure along, so progress is distance covered. */
    val loop: Boolean get() = line == null

    companion object {
        /** Shorter start-to-finish lines than this are loops. */
        const val LOOP_M = 1000.0
        private const val KY = 110540.0
    }
}

/** A row of two (or more) runs side by side: which number, and which way wins. */
class RunsSideBySide(val label: String, val lower: Boolean = false, val neutral: Boolean = false, val value: (RunSummary) -> Double?) {
    /** The index of the run that wins the row; null for none (a tie, neutral, or fewer than two with it). */
    fun winner(runs: List<RunSummary>): Int? {
        if (neutral) return null
        val vs = runs.mapIndexedNotNull { i, r -> value(r)?.let { i to it } }
        if (vs.size < 2) return null
        val best = if (lower) vs.minBy { it.second } else vs.maxBy { it.second }
        return if (vs.count { it.second == best.second } > 1) null else best.first
    }

    companion object {
        /** The run page's at a glance, for runs next to each other; a row none of them has is left out. */
        fun rows(runs: List<RunSummary>): List<RunsSideBySide> = listOf(
            RunsSideBySide("Time", lower = true) { it.durationSec },
            RunsSideBySide("Distance", neutral = true) { it.distanceKm },
            RunsSideBySide("Course", lower = true) { it.courseSec },
            RunsSideBySide("On foil") { r -> r.distanceOnFoil?.let { it / 1000 } },
            RunsSideBySide("Best km") { it.bestKmKmh },
            RunsSideBySide("Max") { it.maxSpeedKmh },
            RunsSideBySide("Paddle ups", lower = true) { r -> r.paddleUps?.toDouble() },
            RunsSideBySide("Foiling HR", lower = true) { it.avgFoilingHr },
        ).filter { row -> runs.any { row.value(it) != null } }
    }
}

/**
 * A run's equipment for Compare: each kind it has, in activities.csv's order, and whether every
 * compared run had the same (shown quieter, so the differences stand out).
 */
data class ComparedGear(val kind: String, val label: String, val name: String, val same: Boolean) {
    companion object {
        /** Each run's gear: runs.csv's gear JSON, else its foil, board and tail. */
        fun of(run: RunSummary): Map<String, String> =
            run.gear?.takeIf { it.isNotEmpty() }
                ?: listOfNotNull(run.foil?.let { "foil" to it }, run.board?.let { "board" to it }, run.tail?.let { "tail" to it }).toMap()

        /** One list per run, kinds in the activities' order; empty for a run with none. */
        fun rows(runs: List<RunSummary>, activities: List<Activity> = emptyList()): List<List<ComparedGear>> {
            val gear = runs.map(::of)
            val kinds = GearKind.all(activities, gear.flatMap { it.keys }).map { it.slug }
            return gear.map { g ->
                kinds.mapNotNull { k ->
                    g[k]?.let { n ->
                        ComparedGear(k, k.replace("_", " ").split(" ").joinToString(" ") { w -> w.replaceFirstChar { it.uppercase() } }, n,
                            runs.size > 1 && gear.all { it[k] == n })
                    }
                }
            }
        }
    }
}
