package pro.downwind.wear.feed

import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * db/run-stats.sql (and auto-trim.sql) on the phone (dwp #176): a run's
 * stats from its trackpoints, as the server computes them into dwlist.
 * testcases/runs/runs.json is what it must match (RunCorpusTest), for every
 * run in the corpus. Each block here is the SQL statement of the same name
 * there; the reasons for each rule are documented in the SQL.
 *
 * Times are kept as whole microseconds where the SQL uses timestamps (ts)
 * and as epoch seconds where it uses tsi, so each comparison and difference
 * is the one the database makes.
 */
/** Not to be confused with RunStats (Recording.kt), the live numbers while recording. */
object ImportStats {
    /** A dws row: what gpx_filter makes of a fix, with its nearest land. */
    data class Point(
        val tsi: Double, val lat: Double?, val lon: Double?, val speed: Double?, val hr: Int?,
        val distance: Double?, val nearLat: Double? = null, val nearLon: Double? = null,
    ) {
        val us: Long get() = micros(tsi)
    }

    /** run_trims: either end may be open (null). */
    data class Trim(val start: Double?, val end: Double?)

    /** synth_points: a made-up end of a run, no speed or heart rate. */
    data class Synth(val tsi: Double, val lat: Double, val lon: Double, val distance: Double)

    /** beach_edges (dwp_publish.beach_edges_sql): x is lat, y is lon. */
    data class BeachEdge(val beach: String, val part: Int, val poly: Boolean,
                         val ax: Double, val ay: Double, val bx: Double, val by: Double)

    /** course_edges: a beach's start or finish line, x lat, y lon. */
    data class CourseEdge(val beach: String, val kind: String,
                          val ax: Double, val ay: Double, val bx: Double, val by: Double)

    class Beaches(val edges: List<BeachEdge>, val lines: List<CourseEdge>)

    /** dwlist's computed columns; times are epoch seconds. */
    data class Stats(
        val ts: Double? = null,
        val distanceKm: Double? = null,
        val durationSec: Double? = null,
        val avgSpeedKmh: Double? = null,
        val maxSpeedKmh: Double? = null,
        val maxSpeed1k: Double? = null,
        val maxDistance: Double? = null,
        val minFoilingHr: Double? = null,
        val avgFoilingHr: Double? = null,
        val longestSegmentDistance: Double? = null,
        val longestSegmentStart: Double? = null,
        val longestSegmentEnd: Double? = null,
        val paddleUpCount: Int? = null,
        val distanceToFirstPaddleUp: Double? = null,
        val distanceOnFoil: Double? = null,
        val durationOnFoil: Double? = null,
        val courseStart: Double? = null,
        val courseEnd: Double? = null,
        val courseSec: Double? = null,
        val courseDistance: Double? = null,
        val startBeach: String? = null,
        val endBeach: String? = null,
    )

    /** to_timestamp(): seconds to the nearest microsecond. */
    fun micros(s: Double): Long = (s * 1e6).roundToLong()

    private fun secs(us: Long): Double = us / 1e6

    // ---------------------------------------------------------------- auto-trim.sql

    /**
     * The trim auto-trim.sql gives a run with none: from its first to its
     * last point more than 25 m off land, when that leaves out either end
     * and keeps at least a minute; null otherwise.
     */
    fun autoTrim(points: List<Point>): Trim? {
        val ps = points.filter { it.lat != null && it.nearLat != null }
        if (ps.isEmpty()) return null
        var t0 = Long.MAX_VALUE
        var t1 = Long.MIN_VALUE
        var w0: Long? = null
        var w1: Long? = null
        for (p in ps) {
            val us = p.us
            t0 = min(t0, us); t1 = max(t1, us)
            val dLat = p.lat!! - p.nearLat!!
            val dLon = (p.lon!! - p.nearLon!!) * cos(p.lat * (PI / 180.0))
            val off = 111195.0 * sqrt(dLat * dLat + dLon * dLon)
            if (off > 25) {
                w0 = if (w0 == null) us else min(w0, us)
                w1 = if (w1 == null) us else max(w1, us)
            }
        }
        if (w0 == null || w1 == null) return null
        if (!(w0 > t0 || w1 < t1)) return null
        if (secs(w1) - secs(w0) < 60) return null
        return Trim(if (w0 > t0) secs(w0) else null, if (w1 < t1) secs(w1) else null)
    }

    // ---------------------------------------------------------------- run_points

    /** run_points (schema.sql): dws within the trim, then the synthesized
     *  points, distance counted from the first point. */
    private class RP(val us: Long, val tsi: Double, val lat: Double?, val lon: Double?, val speed: Double?,
                     val hr: Int?, val distance: Double?, val nearLat: Double?, val nearLon: Double?,
                     val synthetic: Boolean)

    private fun runPoints(points: List<Point>, trim: Trim?, synth: List<Synth>): List<RP> {
        val s = trim?.start?.let(::micros)
        val e = trim?.end?.let(::micros)
        val kept = points.filter { (s == null || it.us >= s) && (e == null || it.us <= e) }
            .map { RP(it.us, it.tsi, it.lat, it.lon, it.speed, it.hr, it.distance, it.nearLat, it.nearLon, false) } +
            synth.map { RP(micros(it.tsi), it.tsi, it.lat, it.lon, null, null, it.distance, null, null, true) }
        val sorted = kept.sortedBy { it.us }
        val first = sorted.firstOrNull()?.distance
        return sorted.map {
            RP(it.us, it.tsi, it.lat, it.lon, it.speed, it.hr,
                if (it.distance == null || first == null) null else it.distance - first,
                it.nearLat, it.nearLon, it.synthetic)
        }
    }

    // ---------------------------------------------------------------- dwp_haversine

    /** run-stats.sql's dwp_haversine: ST_Distance_Sphere's formula. */
    fun haversine(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val la1 = lat1 * PI / 180.0
        val lo1 = lon1 * PI / 180.0
        val la2 = lat2 * PI / 180.0
        val lo2 = lon2 * PI / 180.0
        val s1 = sin((la2 - la1) / 2.0)
        val s2 = sin((lo2 - lo1) / 2.0)
        val a = s1 * s1 + cos(la1) * cos(la2) * s2 * s2
        return 6371000.0 * (2.0 * atan2(sqrt(a), sqrt(1.0 - a)))
    }

    // ---------------------------------------------------------------- the stats

    fun stats(points: List<Point>, trim: Trim?, dropped: List<Double>, synth: List<Synth>, beaches: Beaches): Stats {
        val rp = runPoints(points, trim, synth)
        if (rp.isEmpty()) return Stats()
        val real = rp.filter { !it.synthetic }

        // first UPDATE: ts, duration, distance, average speed, max speed
        val ts = rp.minOf { it.tsi }
        val duration = rp.maxOf { it.tsi } - ts
        val distanceKm = rp.mapNotNull { it.distance }.maxOrNull()?.let { it / 1000 }
        val rd = real.mapNotNull { it.distance }
        val rt = real.map { it.tsi }
        val avg = if (rd.isEmpty() || rt.isEmpty()) null else {
            val dt = rt.max() - rt.min()
            if (dt == 0.0) null else 3.6 * (rd.max() - rd.min()) / dt
        }
        // run_top_speed, or none when no reading counts (all dropped, dwp #248)
        val maxSpeed = topSpeed(rp, dropped.map(::micros).toSet())?.value

        val (startBeach, endBeach) = ends(rp, beaches.edges)
        val course = course(rp, startBeach, endBeach, beaches.lines)
        val hr = foilingHr(rp)
        val maxDistance = rp.mapNotNull { p ->
            if (p.lat == null || p.lon == null || p.nearLat == null || p.nearLon == null) null
            else haversine(p.lat, p.lon, p.nearLat, p.nearLon)
        }.maxOrNull()?.takeIf { it <= 60000 }
        val best = bestKm(real)
        val islands = islands(real)

        return Stats(
            ts = ts, distanceKm = distanceKm, durationSec = duration, avgSpeedKmh = avg,
            maxSpeedKmh = maxSpeed, maxSpeed1k = best, maxDistance = maxDistance,
            minFoilingHr = hr?.first, avgFoilingHr = hr?.second,
            longestSegmentDistance = islands.longest?.distance,
            longestSegmentStart = islands.longest?.let { secs(it.startUs) },
            longestSegmentEnd = islands.longest?.let { secs(it.endUs) },
            paddleUpCount = islands.paddleUps, distanceToFirstPaddleUp = islands.firstPaddleUp,
            distanceOnFoil = islands.foilDistance, durationOnFoil = islands.foilDuration,
            courseStart = course?.let { secs(micros(it.startT)) }, courseEnd = course?.let { secs(micros(it.finishT)) },
            courseSec = course?.let { it.finishT - it.startT }, courseDistance = course?.let { it.finishD - it.startD },
            startBeach = startBeach, endBeach = endBeach,
        )
    }

    private class Box<T>(val value: T)

    /** run_top_speed (schema.sql): the fastest point no more than 6 km/h
     *  over the fastest other point within 2 s, dropped readings left out.
     *  null when no point counts: the run has no top speed (dwp #248). */
    private fun topSpeed(rp: List<RP>, dropped: Set<Long>): Box<Double?>? {
        val p = rp.filter { it.us !in dropped }
        if (p.isEmpty()) return null
        var any = false
        var best: Double? = null
        var lo = 0
        var hi = 0
        for (i in p.indices) {
            while (p[lo].us < p[i].us - 2_000_000) lo++
            while (hi < p.size && p[hi].us <= p[i].us + 2_000_000) hi++
            var near: Double? = null
            for (k in lo until hi) if (k != i) p[k].speed?.let { s -> near = if (near == null) s else max(near!!, s) }
            val s = p[i].speed
            val n = near
            val counts = n == null || (s != null && s <= n + 6)
            if (counts) {
                any = true
                if (s != null) best = if (best == null) s else max(best, s)
            }
        }
        return if (any) Box(best) else null
    }

    /** The start and end beaches: the nearest beach shape to the first and
     *  last points (planar in degrees, 0 inside a polygon), if within 10 km. */
    private fun ends(rp: List<RP>, edges: List<BeachEdge>): Pair<String?, String?> {
        val first = rp.first()
        val last = if (rp.size > 1) rp.last() else null
        return nearestBeach(first, edges) to last?.let { nearestBeach(it, edges) }
    }

    private class Near(val d2: Double, val px: Double, val py: Double)

    private fun nearestBeach(p: RP, edges: List<BeachEdge>): String? {
        val lat = p.lat ?: return null
        val lon = p.lon ?: return null
        // per beach and part: inside (odd crossings), nearest point
        data class Part(var crossings: Int = 0, var near: Near? = null)
        val parts = LinkedHashMap<String, LinkedHashMap<Int, Part>>()
        for (b in edges) {
            val dx = b.bx - b.ax
            val dy = b.by - b.ay
            val crosses = b.poly && ((b.ay > lon) != (b.by > lon)) && lat < b.ax + (lon - b.ay) * (b.bx - b.ax) / (b.by - b.ay)
            val den = dx * dx + dy * dy
            val raw = if (den == 0.0) 0.0 else ((lat - b.ax) * dx + (lon - b.ay) * dy) / den
            val t = max(0.0, min(1.0, raw))
            val px = b.ax + t * dx
            val py = b.ay + t * dy
            val d2 = (px - lat) * (px - lat) + (py - lon) * (py - lon)
            val part = parts.getOrPut(b.beach) { LinkedHashMap() }.getOrPut(b.part) { Part() }
            if (crosses) part.crossings++
            if (part.near == null || d2 < part.near!!.d2) part.near = Near(d2, px, py)
        }
        var best: Pair<String, Near>? = null
        for ((beach, ps) in parts) {
            val c = if (ps.values.any { it.crossings % 2 == 1 }) Near(0.0, lat, lon)
            else ps.values.mapNotNull { it.near }.minByOrNull { it.d2 } ?: continue
            if (best == null || c.d2 < best.second.d2) best = beach to c
        }
        val b = best ?: return null
        return if (haversine(lat, lon, b.second.px, b.second.py) <= 10000) b.first else null
    }

    class Course(val startT: Double, val startD: Double, val finishT: Double, val finishD: Double)

    /** Course time (#138): the first finish-line crossing at least 1 km of
     *  track after a start-line crossing, from the last such start crossing. */
    private fun course(rp: List<RP>, start: String?, end: String?, lines: List<CourseEdge>): Course? {
        if (start == null || end == null) return null
        val starts = lines.filter { it.kind == "start" && it.beach == start }
        val finishes = lines.filter { it.kind == "finish" && it.beach == end }
        if (starts.isEmpty() || finishes.isEmpty()) return null
        val steps = rp.filter { !it.synthetic && it.lat != null && it.lon != null }
        class Hit(val start: Boolean, val t: Double, val d: Double?)
        val hits = mutableListOf<Hit>()
        for (i in 1 until steps.size) {
            val p = steps[i - 1]
            val q = steps[i]
            val px = p.lat!!; val py = p.lon!!; val qx = q.lat!!; val qy = q.lon!!
            for ((isStart, es) in listOf(true to starts, false to finishes)) for (e in es) {
                if (!(max(px, qx) >= min(e.ax, e.bx) && min(px, qx) <= max(e.ax, e.bx) &&
                        max(py, qy) >= min(e.ay, e.by) && min(py, qy) <= max(e.ay, e.by))) continue
                val rx = qx - px; val ry = qy - py
                val sx = e.bx - e.ax; val sy = e.by - e.ay
                val wx = e.ax - px; val wy = e.ay - py
                val den = rx * sy - ry * sx
                if (den == 0.0) continue
                val t = (wx * sy - wy * sx) / den
                val u = (wx * ry - wy * rx) / den
                if (t > 0 && t <= 1 && u >= 0 && u <= 1) {
                    val d = if (p.distance == null || q.distance == null) null else p.distance + t * (q.distance - p.distance)
                    hits.add(Hit(isStart, p.tsi + t * (q.tsi - p.tsi), d))
                }
            }
        }
        var best: Course? = null
        for (f in hits.filter { !it.start }) {
            val fd = f.d ?: continue
            val s = hits.filter { it.start && it.t < f.t && it.d != null && fd - it.d >= 1000 }.maxByOrNull { it.t } ?: continue
            if (best == null || f.t < best.finishT) best = Course(s.t, s.d!!, f.t, fd)
        }
        return best
    }

    /** run_foiling_hr (schema.sql): heart rate over 15 km/h, without
     *  readings held stale (a stretch followed by one 25 or more higher). */
    private fun foilingHr(rp: List<RP>): Pair<Double, Double>? {
        val h = rp.filter { it.hr != null }.sortedWith(
            compareBy<RP>({ it.us }, { it.hr }, { it.speed ?: Double.MAX_VALUE }))
        if (h.isEmpty()) return null
        val next = arrayOfNulls<Int>(h.size)
        var i = 0
        while (i < h.size) {
            var j = i
            while (j + 1 < h.size && h[j + 1].hr == h[i].hr) j++
            val after = if (j + 1 < h.size) h[j + 1].hr else null
            for (k in i..j) next[k] = after
            i = j + 1
        }
        var n = 0
        var sum = 0L
        var lo = Int.MAX_VALUE
        for ((k, p) in h.withIndex()) {
            val s = p.speed ?: continue
            val hr = p.hr!!
            if (s > 15 && (next[k] == null || next[k]!! < hr + 25)) {
                n++; sum += hr; lo = min(lo, hr)
            }
        }
        return if (n == 0) null else lo.toDouble() to sum.toDouble() / n
    }

    /** Best km: the fastest span back to the last point at least 1000 m
     *  before each point, with no GPS jump in it (a step over 50 m + 30 m/s
     *  of its time, dwp #246); null when the run never covers a kilometer. */
    private fun bestKm(real: List<RP>): Double? {
        val pts = real.filter { it.distance != null }
        if (pts.none { it.distance!! >= 1000 }) return null
        // jumps[k]: how many jumps came before point k
        val jumps = IntArray(pts.size)
        for (k in 1 until pts.size) {
            val step = pts[k].distance!! - pts[k - 1].distance!!
            jumps[k] = jumps[k - 1] + if (step > 50 + 30 * (pts[k].tsi - pts[k - 1].tsi)) 1 else 0
        }
        // starts: each distance once, with its latest time and the jumps before it
        val latest = HashMap<Double, Pair<Double, Int>>()
        pts.forEachIndexed { k, p ->
            val was = latest[p.distance!!]
            if (was == null || p.tsi >= was.first) latest[p.distance] = p.tsi to jumps[k]
        }
        val starts = latest.entries.map { Triple(it.key, it.value.first, it.value.second) }.sortedBy { it.first }
        val ds = starts.map { it.first }.toDoubleArray()
        var best: Double? = null
        pts.forEachIndexed { k, e ->
            val target = e.distance!! - 1000
            // the greatest start distance <= target
            var lo = 0
            var hi = ds.size
            while (lo < hi) {
                val m = (lo + hi) ushr 1
                if (ds[m] <= target) lo = m + 1 else hi = m
            }
            if (lo == 0) return@forEachIndexed
            val (sd, st, sj) = starts[lo - 1]
            if (e.tsi > st && jumps[k] == sj) {
                val v = 3.6 * (e.distance - sd) / (e.tsi - st)
                best = best?.let { max(it, v) } ?: v
            }
        }
        return best
    }

    class Island(val fast: Boolean, val startUs: Long, val endUs: Long, val startD: Double?, val endD: Double?,
                 val distance: Double?, val duration: Double, val fastSec: Double)

    class Islands(val longest: Island?, val paddleUps: Int?, val firstPaddleUp: Double?,
                  val foilDistance: Double?, val foilDuration: Double?)

    /** Debounced on/off-foil islands (raw_islands, fast_islands_merged) and
     *  what run-stats.sql takes from them. */
    fun islandsOf(points: List<Point>): Islands =
        islands(points.map { RP(it.us, it.tsi, it.lat, it.lon, it.speed, it.hr, it.distance, null, null, false) })

    private fun islands(real: List<RP>): Islands {
        if (real.isEmpty()) return Islands(null, null, null, null, null)
        // raw islands: runs of the same fast (true, false or unknown)
        class Raw(val fast: Boolean?, val startUs: Long, val endUs: Long, val startD: Double?, val endD: Double?) {
            val sec get() = secs(endUs - startUs)
        }
        val raw = mutableListOf<Raw>()
        var i = 0
        fun fastOf(p: RP): Boolean? = p.speed?.let { it > 11 }
        while (i < real.size) {
            val f = fastOf(real[i])
            var j = i
            while (j + 1 < real.size && fastOf(real[j + 1]) == f) j++
            val ds = (i..j).mapNotNull { real[it].distance }
            raw.add(Raw(f, real[i].us, real[j].us, ds.minOrNull(), ds.maxOrNull()))
            i = j + 1
        }
        val eff = raw.mapIndexed { k, r ->
            when {
                r.fast == true -> true
                r.sec < 15 && k > 0 && k < raw.size - 1 -> true
                else -> false
            }
        }
        val merged = mutableListOf<Island>()
        i = 0
        while (i < raw.size) {
            var j = i
            while (j + 1 < raw.size && eff[j + 1] == eff[i]) j++
            val group = raw.subList(i, j + 1)
            val sd = group.mapNotNull { it.startD }.minOrNull()
            val ed = group.mapNotNull { it.endD }.maxOrNull()
            val s = group.minOf { it.startUs }
            val e = group.maxOf { it.endUs }
            merged.add(Island(eff[i], s, e, sd, ed, if (sd == null || ed == null) null else ed - sd,
                secs(e - s), group.sumOf { if (it.fast == true) it.sec else 0.0 }))
            i = j + 1
        }
        val fast = merged.filter { it.fast }
        val longest = fast.filter { it.distance != null }.maxByOrNull { it.distance!! }
            ?: fast.firstOrNull()?.takeIf { fast.all { f -> f.distance == null } }
        val ups = fast.filter { it.fastSec >= 30 }
        return Islands(
            longest = longest,
            paddleUps = ups.size.takeIf { it > 0 },
            firstPaddleUp = ups.minByOrNull { it.startUs }?.startD,
            foilDistance = if (fast.isEmpty()) null else fast.mapNotNull { it.distance }.takeIf { it.isNotEmpty() }?.sum(),
            foilDuration = if (fast.isEmpty()) null else fast.sumOf { it.duration },
        )
    }

}
