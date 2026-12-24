package pro.downwind.wear.feed

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.zip.GZIPInputStream
import kotlin.math.abs

/**
 * testcases/runs/ (dwp #176): real runs, as db/corpus.py processes them on
 * the server. GpxFilter must make filtered/<dwid>.csv.gz of each GPX, and
 * ImportStats must make runs.json's stats of each run's stored trackpoints
 * (points/<dwid>.csv.gz), and its automatic trim.
 */
class RunCorpusTest {
    private fun resource(name: String): ByteArray? = javaClass.classLoader!!.getResource(name)?.readBytes()
    private fun gunzip(b: ByteArray) = GZIPInputStream(b.inputStream()).readBytes()

    private val runs: List<JsonObject> by lazy {
        Json.parseToJsonElement(String(resource("runs/runs.json")!!)).jsonObject["runs"]!!.jsonArray.map { it.jsonObject }
    }

    private fun csv(b: ByteArray): List<Map<String, String>> {
        val lines = String(gunzip(b)).trimEnd('\n').split('\n')
        val head = lines.first().split(',')
        return lines.drop(1).map { l -> head.zip(l.split(',')).toMap() }
    }

    @Test
    fun gpxFilterMakesWhatTheServerMakes() {
        var checked = 0
        for (run in runs) {
            val dwid = run["dwid"]!!.jsonPrimitive.content
            val gpx = resource("runs/gpx/$dwid.gpx.gz") ?: continue
            val want = csv(resource("runs/filtered/$dwid.csv.gz")!!)
            val got = GpxFilter.filter(gunzip(gpx))
            assertEquals("$dwid points", want.size, got.size)
            for ((i, pair) in want.zip(got).withIndex()) {
                val (w, g) = pair
                val at = "$dwid point $i"
                assertEquals(at, GpxFilter.parseTime(w["time_utc"]!!), g.us)
                assertEquals(at, w["lat_filtered"]!!.toDouble(), g.lat, 0.0)
                assertEquals(at, w["lon_filtered"]!!.toDouble(), g.lon, 0.0)
                assertEquals(at, w["hr"]!!.ifEmpty { null }?.toInt(), g.hr)
                // rounded to 3 and 2 places: a last-bit difference in sin or
                // cos can only move the last place
                assertEquals(at, w["speed_final_kmh"]!!.toDouble(), g.speedKmh, 0.0011)
                assertEquals(at, w["distance_cumulative_m"]!!.toDouble(), g.distanceM, 0.011)
            }
            checked++
        }
        assertTrue("no run in the corpus has a GPX", checked > 0)
    }

    private val beaches: Pair<ImportStats.Beaches, Map<String, String>> by lazy {
        val doc = Json.parseToJsonElement(String(resource("runs/beaches.json")!!)).jsonObject
        fun d(o: JsonObject, k: String) = o[k]!!.jsonPrimitive.content.toDouble()
        fun s(o: JsonObject, k: String) = o[k]!!.jsonPrimitive.content
        val edges = doc["edges"]!!.jsonArray.map { it.jsonObject }.map {
            ImportStats.BeachEdge(s(it, "beach"), s(it, "part").toInt(), it["poly"]!!.jsonPrimitive.boolean,
                d(it, "ax"), d(it, "ay"), d(it, "bx"), d(it, "by"))
        }
        val lines = doc["lines"]!!.jsonArray.map { it.jsonObject }.map {
            ImportStats.CourseEdge(s(it, "beach"), s(it, "kind"), d(it, "ax"), d(it, "ay"), d(it, "bx"), d(it, "by"))
        }
        val names = doc["beaches"]!!.jsonArray.map { it.jsonObject }.associate { s(it, "id") to s(it, "name") }
        ImportStats.Beaches(edges, lines) to names
    }

    private fun num(e: kotlinx.serialization.json.JsonElement?): Double? =
        if (e == null || e is JsonNull) null else (e as JsonPrimitive).doubleOrNull

    private fun points(dwid: String): List<ImportStats.Point>? = resource("runs/points/$dwid.csv.gz")?.let { b ->
        csv(b).map { r ->
            fun d(k: String) = r[k]!!.ifEmpty { null }?.toDouble()
            ImportStats.Point(d("tsi")!!, d("lat"), d("lon"), d("speed"), r["hr"]!!.ifEmpty { null }?.toInt(),
                d("distance"), d("nearest_land_lat"), d("nearest_land_lon"))
        }
    }

    @Test
    fun runStatsAreWhatTheServerComputes() {
        val (b, names) = beaches
        var checked = 0
        for (run in runs) {
            val dwid = run["dwid"]!!.jsonPrimitive.content
            val pts = points(dwid) ?: continue
            val trims = run["trims"]!!.jsonArray.map { it.jsonObject }
            val trim = trims.firstOrNull()?.let { ImportStats.Trim(num(it["start_ts"]), num(it["end_ts"])) }
            val dropped = run["dropped"]!!.jsonArray.map { num(it.jsonObject["ts"])!! }
            val synth = run["synth"]!!.jsonArray.map { it.jsonObject }.map {
                ImportStats.Synth(num(it["tsi"])!!, num(it["lat"])!!, num(it["lon"])!!, num(it["distance"])!!)
            }
            val got = ImportStats.stats(pts, trim, dropped, synth, b)
            val want = mapOf(
                "ts" to got.ts, "distance_km" to got.distanceKm, "duration_sec" to got.durationSec,
                "avg_speed_kmh" to got.avgSpeedKmh, "max_speed_kmh" to got.maxSpeedKmh,
                "max_speed_1k" to got.maxSpeed1k, "max_distance" to got.maxDistance,
                "min_foiling_hr" to got.minFoilingHr, "avg_foiling_hr" to got.avgFoilingHr,
                "longest_segment_distance" to got.longestSegmentDistance,
                "longest_segment_start" to got.longestSegmentStart, "longest_segment_end" to got.longestSegmentEnd,
                "paddle_up_count" to got.paddleUpCount?.toDouble(),
                "distance_to_first_paddle_up" to got.distanceToFirstPaddleUp,
                "distance_on_foil" to got.distanceOnFoil, "duration_on_foil" to got.durationOnFoil,
                "course_start" to got.courseStart, "course_end" to got.courseEnd,
                "course_sec" to got.courseSec, "course_distance" to got.courseDistance,
            )
            for ((k, g) in want) {
                if (k !in run) continue
                val w = num(run[k])
                val at = "$dwid $k"
                if (w == null || g == null) assertEquals(at, w, g)
                // the same doubles summed in another order differ in the last bits
                else assertEquals(at, w, g, 1e-6 + abs(w) * 1e-9)
            }
            assertEquals("$dwid start beach", run["start_beach"]?.let { (it as? JsonPrimitive)?.content.takeIf { _ -> it !is JsonNull } },
                got.startBeach?.let { names[it] })
            assertEquals("$dwid end beach", run["end_beach"]?.let { (it as? JsonPrimitive)?.content.takeIf { _ -> it !is JsonNull } },
                got.endBeach?.let { names[it] })
            // an automatic trim is what autoTrim makes (one by hand replaces it)
            val auto = trims.firstOrNull()?.takeIf { it["reason"]!!.jsonPrimitive.content.startsWith("auto") }
            if (auto != null) {
                val t = ImportStats.autoTrim(pts)
                assertEquals("$dwid auto trim start", num(auto["start_ts"]), t?.start)
                assertEquals("$dwid auto trim end", num(auto["end_ts"]), t?.end)
            }
            checked++
        }
        assertTrue("no run in the corpus has trackpoints", checked > 0)
    }
}
