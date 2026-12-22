package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max

// Course times (dwp #138) as the apps show them: a course is a start
// beach's start line to an end beach's finish line, timed by publish
// (runs.csv course_sec, course_start). Each course's best, median and runs,
// and which runs were a best when ridden, come from the runs list here. The
// lines themselves are runs/beach-lines.json. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/Courses.swift.

/** One start → finish the rider has a time on; runs fastest first. */
data class Course(val start: String, val end: String, val runs: List<RunSummary>) {
    val name: String get() = "$start → $end"
    val best: Double get() = runs.firstOrNull()?.courseSec ?: 0.0
    val median: Double get() = Courses.median(runs.mapNotNull { it.courseSec })
    val last: Double? get() = runs.maxOfOrNull { it.start }

    /** Its runs oldest first: the graph's order. */
    val byDate: List<RunSummary> get() = runs.sortedBy { it.start }

    /**
     * The graph's time axis in seconds: whole steps (10 min; 5 or 1 for short
     * courses) from just under the best to as far above the median as the
     * best is below it, so a few very slow runs don't squash the rest. Slower
     * runs sit on its top edge.
     */
    val axis: Axis
        get() {
            val step = if (best >= 1200) 600.0 else if (best >= 300) 300.0 else 60.0
            val lo = floor(best / step) * step
            return Axis(lo, max(lo + step, ceil((2 * median - lo) / step) * step), step)
        }

    /** Oldest first, each run with the median of its last 15 (it and the 14 before it): the trend line. Starts at the 8th run. */
    val rollingMedian: List<Pair<RunSummary, Double>>
        get() {
            val rs = byDate.filter { it.courseSec != null }
            if (rs.size < 8) return emptyList()
            return (7 until rs.size).map { i -> rs[i] to Courses.median(rs.subList(max(0, i - 14), i + 1).mapNotNull { it.courseSec }) }
        }

    data class Axis(val lo: Double, val hi: Double, val step: Double)
}

object Courses {
    /** The middle value (the mean of the middle two); 0 for none. */
    fun median(xs: List<Double>): Double {
        val s = xs.sorted()
        if (s.isEmpty()) return 0.0
        return if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2
    }

    private fun key(r: RunSummary) = "${r.startBeach} → ${r.endBeach}"

    /** Every course with a timed run, most ridden first. */
    fun from(runs: List<RunSummary>): List<Course> =
        runs.filter { it.courseSec != null }.groupBy { key(it) }.values
            .map { rs -> Course(rs[0].startBeach, rs[0].endBeach, rs.sortedWith(compareBy({ it.courseSec }, { it.start }))) }
            .sortedWith(compareByDescending<Course> { it.runs.size }.thenByDescending { it.last ?: 0.0 })

    /** The runs that were the best on their course when ridden (the first one counts): the 🏆. */
    fun bests(runs: List<RunSummary>): Set<String> {
        val fastest = HashMap<String, Double>()
        val out = HashSet<String>()
        for (r in runs.sortedBy { it.start }) {
            val s = r.courseSec ?: continue
            if (s < (fastest[key(r)] ?: Double.POSITIVE_INFINITY)) {
                fastest[key(r)] = s
                out += r.id
            }
        }
        return out
    }
}

/** A beach's start or finish line (runs/beach-lines.json); coords [lon, lat] each. */
data class BeachLine(val beach: String, val kind: String, val name: String?, val coords: List<List<Double>>)

object BeachLines {
    /** The file's features; empty for anything unreadable. */
    fun fromJson(text: String): List<BeachLine> = runCatching {
        val fs = FeedClient.json.parseToJsonElement(text).jsonObject["features"] as? JsonArray ?: return emptyList()
        fs.mapNotNull { f ->
            val o = f as? JsonObject ?: return@mapNotNull null
            val p = o["properties"] as? JsonObject ?: return@mapNotNull null
            val beach = p["beach"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
            val kind = p["kind"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
            val cs = (o["geometry"] as? JsonObject)?.get("coordinates")?.jsonArray
                ?.map { c -> c.jsonArray.mapNotNull { it.jsonPrimitive.doubleOrNull } }
                ?.filter { it.size >= 2 } ?: return@mapNotNull null
            if (cs.size < 2) null else BeachLine(beach, kind, p["name"]?.jsonPrimitive?.contentOrNull, cs)
        }
    }.getOrDefault(emptyList())

    /** The lines a run is timed on: its start beach's start line and its end beach's finish line. */
    fun forRun(lines: List<BeachLine>, run: RunSummary): List<BeachLine> =
        lines.filter { (it.kind == "start" && it.beach == run.startBeach) || (it.kind == "finish" && it.beach == run.endBeach) }
}
