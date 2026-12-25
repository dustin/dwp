package pro.downwind.wear.feed

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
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
 * (points/<dwid>.csv.gz), and its automatic trim. GpxFilter must also make
 * filter-cases/<name>.csv.gz of each GPX filter-cases.json lists.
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

    private fun checkFilter(name: String, gpx: ByteArray, wantCsv: ByteArray) {
        val want = csv(wantCsv)
        val got = GpxFilter.filter(gunzip(gpx))
        assertEquals("$name points", want.size, got.size)
        for ((i, pair) in want.zip(got).withIndex()) {
            val (w, g) = pair
            val at = "$name point $i"
            assertEquals(at, GpxFilter.parseTime(w["time_utc"]!!), g.us)
            assertEquals(at, w["lat_filtered"]!!.toDouble(), g.lat, 0.0)
            assertEquals(at, w["lon_filtered"]!!.toDouble(), g.lon, 0.0)
            assertEquals(at, w["hr"]!!.ifEmpty { null }?.toInt(), g.hr)
            // rounded to 3 and 2 places: a last-bit difference in sin or
            // cos can only move the last place
            assertEquals(at, w["speed_final_kmh"]!!.toDouble(), g.speedKmh, 0.0011)
            assertEquals(at, w["distance_cumulative_m"]!!.toDouble(), g.distanceM, 0.011)
        }
    }

    @Test
    fun gpxFilterMakesWhatTheServerMakes() {
        var checked = 0
        for (run in runs) {
            val dwid = run["dwid"]!!.jsonPrimitive.content
            val gpx = resource("runs/gpx/$dwid.gpx.gz") ?: continue
            checkFilter(dwid, gpx, resource("runs/filtered/$dwid.csv.gz")!!)
            checked++
        }
        assertTrue("no run in the corpus has a GPX", checked > 0)
    }

    /** filter-cases.json (dwp #211): GPX files only for the filter. */
    @Test
    fun gpxFilterMakesWhatTheServerMakesOfTheFilterCases() {
        val cases = Json.parseToJsonElement(String(resource("runs/filter-cases.json")!!))
            .jsonObject["cases"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content }
        assertTrue("no filter cases", cases.isNotEmpty())
        for (name in cases) {
            checkFilter(name, resource("runs/filter-cases/$name.gpx.gz")!!, resource("runs/filter-cases/$name.csv.gz")!!)
        }
    }

    private val rules: RunRules by lazy { RunRules.parse(String(gunzip(resource("runs/rules.json.gz")!!))) }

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
        val b = rules.edges
        val names = rules.beaches.mapValues { it.value.first }
        var checked = 0
        val bad = mutableListOf<String>()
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
            // every difference in the corpus at once, not the first
            runCatching { compare(dwid, run, got, names) }.onFailure { bad += it.message ?: "$it" }
            // an automatic trim is what autoTrim makes (one by hand replaces it)
            val auto = trims.firstOrNull()?.takeIf { it["reason"]!!.jsonPrimitive.content.startsWith("auto") }
            if (auto != null) {
                val t = ImportStats.autoTrim(pts)
                // the database keeps a trim to the microsecond
                fun us(v: Double?) = v?.let { Math.round(it * 1e6) / 1e6 }
                if (us(num(auto["start_ts"])) != us(t?.start) || us(num(auto["end_ts"])) != us(t?.end))
                    bad += "$dwid auto trim: want ${num(auto["start_ts"])}..${num(auto["end_ts"])}, got ${t?.start}..${t?.end}"
            }
            checked++
        }
        assertTrue("no run in the corpus has trackpoints", checked > 0)
        assertTrue(bad.joinToString("\n"), bad.isEmpty())
    }

    private fun compare(dwid: String, run: JsonObject, got: ImportStats.Stats, names: Map<String, String>) {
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
        val bad = mutableListOf<String>()
        for ((k, g) in want) {
            if (k !in run) continue
            val w = num(run[k])
            val at = "$dwid $k"
            // the same doubles summed in another order differ in the last bits
            val ok = if (w == null || g == null) w == g else abs(w - g) <= 1e-6 + abs(w) * 1e-9
            if (!ok) bad += "$at: want $w, got $g"
        }
        assertTrue(bad.joinToString("\n"), bad.isEmpty())
        assertEquals("$dwid start beach", run["start_beach"]?.let { (it as? JsonPrimitive)?.content.takeIf { _ -> it !is JsonNull } },
            got.startBeach?.let { names[it] })
        assertEquals("$dwid end beach", run["end_beach"]?.let { (it as? JsonPrimitive)?.content.takeIf { _ -> it !is JsonNull } },
            got.endBeach?.let { names[it] })
    }

    @Test
    fun localRunFromTheGpxIsWhatTheServerComputes() {
        val names = rules.beaches.mapValues { it.value.first }
        var checked = 0
        for (run in runs) {
            val dwid = run["dwid"]!!.jsonPrimitive.content
            val gpx = resource("runs/gpx/$dwid.gpx.gz") ?: continue
            val trims = run["trims"]!!.jsonArray.map { it.jsonObject }
            // what the phone can know: a trim made by hand comes from the server
            if (run["dropped"]!!.jsonArray.isNotEmpty() || run["synth"]!!.jsonArray.isNotEmpty()) continue
            val hand = trims.firstOrNull()?.takeIf { !it["reason"]!!.jsonPrimitive.content.startsWith("auto") }
                ?.let { ImportStats.Trim(num(it["start_ts"]), num(it["end_ts"])) }
            val p = LocalRun.process(gunzip(gpx), rules, hand)
            compare(dwid, run, p.stats, names)
            val sum = LocalRun.summary(dwid, p, rules)
            assertEquals(dwid, num(run["distance_km"]) ?: 0.0, sum.distanceKm, 1e-9)
            checked++
        }
        assertTrue("no run in the corpus has a GPX", checked > 0)
    }

    @Test
    fun nearestLandIsWhatTheServerFound() {
        assertEquals(RunRules.VERSION, rules.version)
        var checked = 0
        for (run in runs) {
            val dwid = run["dwid"]!!.jsonPrimitive.content
            for (p in points(dwid) ?: continue) {
                if (p.lat == null || p.lon == null) continue
                assertEquals("$dwid ${p.tsi}", p.nearLat to p.nearLon, rules.land.nearest(p.lat, p.lon))
                checked++
            }
        }
        assertTrue("no stored points", checked > 0)
    }
}
