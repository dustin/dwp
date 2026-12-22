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
// (runs.csv course_sec, course_start). Each course's best, median and runs,
// and which runs were a best when ridden, come from the runs list here. The
// lines themselves are runs/beach-lines.json. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/Courses.swift.

/** One start → finish the rider has a time on; runs fastest first. */
data class Course(val start: String, val end: String, val runs: List<RunSummary>) {
    val name: String get() = "$start → $end"
    val best: Double get() = runs.firstOrNull()?.courseSec ?: 0.0
    val median: Double
        get() {
            val s = runs.mapNotNull { it.courseSec }.sorted()
            if (s.isEmpty()) return 0.0
            return if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2
        }
    val last: Double? get() = runs.maxOfOrNull { it.start }
}

object Courses {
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
