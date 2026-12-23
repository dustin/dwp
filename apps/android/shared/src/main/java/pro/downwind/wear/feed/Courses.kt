package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

// Course times (dwp #138) as the apps show them: a course is a start
// beach's start line to an end beach's finish line, timed by publish
// (runs.csv course_sec, course_start). Each course's best, median, graph
// axis and trend line, and which runs were a best when ridden, are
// summary.json's (db/app-json.mjs, from the site's courses.js), shown as
// they are (dwp #155); the runs themselves are runs.csv's. The lines are
// runs/beach-lines.json. Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Courses.swift.

/** A course as summary.json has it: its runs by id, fastest first; trend (id, seconds) oldest first. */
data class CourseSummary(
    val start: String,
    val end: String,
    val best: Double,
    val median: Double,
    val axis: Course.Axis,
    val runs: List<String>,
    val trend: List<Pair<String, Double>>,
)

/**
 * One start → finish the rider has a time on; runs fastest first. axis is
 * the graph's time axis in seconds (slower runs sit on its top edge), and
 * rollingMedian its trend line, oldest first.
 */
data class Course(
    val start: String,
    val end: String,
    val runs: List<RunSummary>,
    val best: Double,
    val median: Double,
    val axis: Axis,
    val rollingMedian: List<Pair<RunSummary, Double>>,
) {
    val name: String get() = "$start → $end"
    val last: Double? get() = runs.maxOfOrNull { it.start }

    /** Its runs oldest first: the graph's order. */
    val byDate: List<RunSummary> get() = runs.sortedBy { it.start }

    data class Axis(val lo: Double, val hi: Double, val step: Double)
}

object Courses {
    /** summary.json's courses, most ridden first, with their runs from runs.csv. A course none of whose runs are listed is left out. */
    fun from(summary: RiderSummary, runs: List<RunSummary>): List<Course> {
        val byId = runs.associateBy { it.id }
        return summary.courses.mapNotNull { c ->
            val rs = c.runs.mapNotNull { byId[it] }
            if (rs.isEmpty()) null else Course(
                c.start, c.end, rs, c.best, c.median, c.axis,
                c.trend.mapNotNull { (id, sec) -> byId[id]?.let { it to sec } },
            )
        }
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
