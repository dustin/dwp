package pro.downwind.wear.feed

import java.math.BigDecimal
import java.math.RoundingMode
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * db/gpxconvert/gpx_filter.py on the phone (dwp #176): a GPX track's
 * positions held through bad fixes, its speeds despiked, its distance
 * summed, as the server's importer makes them. Only what import.sql takes
 * is kept per point: time, filtered position, heart rate, final speed and
 * cumulative distance. testcases/runs/filtered/ is what it must match; the
 * stages and their reasons are documented in gpx_filter.py, and each
 * function here is the one of the same name there.
 *
 * Times are microseconds since the epoch, as Python's datetime holds them,
 * so every time difference is the same double the reference computes.
 */
object GpxFilter {
    /** gpx_filter.py's defaults (build_arg_parser). */
    data class Rules(
        val speedWindowS: Double = 2.0,
        val outlierRatio: Double = 2.5,
        val outlierMinM: Double = 5.0,
        val hdopMax: Double = 5.0,
        val hampelWindowS: Double = 12.0,
        val hampelZThresh: Double = 4.0,
        val hampelMinAbsKmh: Double = 8.0,
        val hampelMadFloorKmh: Double = 3.0,
        val hampelGapZThresh: Double = 2.5,
        val hampelGapRatio: Double = 1.5,
        val legHampelWindowS: Double = 6.0,
        val legHampelZThresh: Double = 3.0,
        val legHampelMinAbsKmh: Double = 6.0,
        val legHampelMadFloorKmh: Double = 4.0,
        val legHampelExclS: Double = 2.0,
        val maxAccelKmhS: Double = 20.0,
        val accelPeakSwingMult: Double = 2.0,
        val plateauFlankLoS: Double = 3.0,
        val plateauFlankHiS: Double = 10.0,
        val plateauSpikeKmh: Double = 8.0,
        val plateauMatchKmh: Double = 8.0,
        val absoluteMaxSpeedKmh: Double = 65.0,
        val glitchBuffer: Int = 3,
        val glitchContextS: Double = 10.0,
        val spikeLegs: Int = 3,
        val spikeRatio: Double = 1.6,
        val spikeMinAbsKmh: Double = 15.0,
    )

    data class Point(val us: Long, val lat: Double, val lon: Double, val ele: Double? = null,
                     val hr: Int? = null, val hdop: Double? = null)

    /** One filtered point: import.sql's columns (IMPORT_CSV_COLS). */
    data class Filtered(val us: Long, val lat: Double, val lon: Double, val hr: Int?,
                        val speedKmh: Double, val distanceM: Double) {
        val tsi: Double get() = us / 1e6
    }

    fun filter(gpx: ByteArray, rules: Rules = Rules()): List<Filtered> = run(parse(gpx), rules)

    // ---------------------------------------------------------------- GPX

    /** The track's points with a time, sorted by time (stable), as parse_gpx. */
    fun parse(data: ByteArray): List<Point> {
        val f = javax.xml.parsers.SAXParserFactory.newInstance()
        f.isNamespaceAware = false
        val h = Reader()
        f.newSAXParser().parse(java.io.ByteArrayInputStream(data), h)
        return h.out.sortedBy { it.us }
    }

    private class Reader : org.xml.sax.helpers.DefaultHandler() {
        val out = mutableListOf<Point>()
        private var depth = 0
        private var ptDepth = -1
        private var extDepth = -1
        private var lat = 0.0
        private var lon = 0.0
        private var us: Long? = null
        private var ele: Double? = null
        private var hr: Int? = null
        private var hdop: Double? = null
        private var field: String? = null
        private val text = StringBuilder()

        private fun local(q: String) = q.substringAfterLast(':')

        override fun startElement(uri: String?, localName: String?, qName: String, a: org.xml.sax.Attributes) {
            depth++
            val n = local(qName)
            if (n == "trkpt" && ptDepth < 0) {
                ptDepth = depth
                lat = a.getValue("lat").trim().toDouble()
                lon = a.getValue("lon").trim().toDouble()
                us = null; ele = null; hr = null; hdop = null
            } else if (ptDepth > 0) {
                if (depth == ptDepth + 1 && n == "extensions") extDepth = depth
                field = when {
                    depth == ptDepth + 1 && n in setOf("ele", "time", "hdop") -> n
                    extDepth > 0 && n == "hr" -> n
                    else -> null
                }
                // ElementTree's .text is the text before the first child
                text.setLength(0)
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            if (field != null) text.append(ch, start, length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String) {
            val n = local(qName)
            if (field != null && n == field) {
                val s = text.toString().trim()
                if (s.isNotEmpty()) when (field) {
                    "ele" -> ele = s.toDouble()
                    "time" -> us = parseTime(s)
                    "hdop" -> hdop = s.toDouble()
                    "hr" -> hr = s.toInt()
                }
                field = null
            }
            if (depth == extDepth) extDepth = -1
            if (depth == ptDepth) {
                us?.let { out.add(Point(it, lat, lon, ele, hr, hdop)) }
                ptDepth = -1
            }
            depth--
        }
    }

    /** ISO 8601, as datetime.fromisoformat after 'Z' becomes +00:00. No
     *  offset is taken as UTC. */
    fun parseTime(s: String): Long {
        val t = s.trim()
        val i = runCatching { OffsetDateTime.parse(t).toInstant() }
            .getOrElse { LocalDateTime.parse(t).toInstant(ZoneOffset.UTC) }
        return i.epochSecond * 1_000_000L + i.nano / 1000
    }

    // ---------------------------------------------------------------- geometry

    private const val EARTH_RADIUS_M = 6371000.0
    private const val DEG = PI / 180.0

    fun haversineM(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val phi1 = lat1 * DEG
        val phi2 = lat2 * DEG
        val dphi = (lat2 - lat1) * DEG
        val dl = (lon2 - lon1) * DEG
        val s1 = sin(dphi / 2)
        val s2 = sin(dl / 2)
        val a = s1 * s1 + cos(phi1) * cos(phi2) * s2 * s2
        return 2 * EARTH_RADIUS_M * asin(sqrt(a))
    }

    private fun secs(a: Long, b: Long): Double = (a - b).toDouble() / 1e6

    /** statistics.median */
    fun median(xs: DoubleArray, from: Int = 0, to: Int = xs.size): Double {
        val s = xs.copyOfRange(from, to)
        s.sort()
        val n = s.size
        return if (n % 2 == 1) s[n / 2] else (s[n / 2 - 1] + s[n / 2]) / 2
    }

    private fun median(xs: List<Double>): Double = median(xs.toDoubleArray())

    /** bisect.bisect_left / bisect_right */
    private fun bisectLeft(a: DoubleArray, x: Double): Int {
        var lo = 0
        var hi = a.size
        while (lo < hi) {
            val m = (lo + hi) ushr 1
            if (a[m] < x) lo = m + 1 else hi = m
        }
        return lo
    }

    private fun bisectRight(a: DoubleArray, x: Double): Int {
        var lo = 0
        var hi = a.size
        while (lo < hi) {
            val m = (lo + hi) ushr 1
            if (x < a[m]) hi = m else lo = m + 1
        }
        return lo
    }

    /** round(x, places): the double's exact value, half to even. */
    fun round(x: Double, places: Int): Double =
        BigDecimal(x).setScale(places, RoundingMode.HALF_EVEN).toDouble()

    // ---------------------------------------------------------------- stage 1+2

    class Cleaned(val us: LongArray, val lat: DoubleArray, val lon: DoubleArray, val outlier: BooleanArray)

    fun cleanPositions(points: List<Point>, r: Rules, maxPasses: Int = 3): Cleaned {
        val n = points.size
        val rawLat = DoubleArray(n) { points[it].lat }
        val rawLon = DoubleArray(n) { points[it].lon }
        val hdopOut = BooleanArray(n) { points[it].hdop?.let { h -> h > r.hdopMax } ?: false }
        val heldLat = rawLat.copyOf()
        val heldLon = rawLon.copyOf()
        var combined = BooleanArray(n)
        var prev: BooleanArray? = null
        repeat(max(1, maxPasses)) {
            val geo = BooleanArray(n)
            for (i in 1 until n - 1) {
                val direct = haversineM(heldLat[i - 1], heldLon[i - 1], heldLat[i + 1], heldLon[i + 1])
                val via = haversineM(heldLat[i - 1], heldLon[i - 1], rawLat[i], rawLon[i]) +
                    haversineM(rawLat[i], rawLon[i], heldLat[i + 1], heldLon[i + 1])
                if (via > r.outlierMinM && (direct == 0.0 || via > direct * r.outlierRatio)) geo[i] = true
            }
            combined = BooleanArray(n) { geo[it] || hdopOut[it] }
            var goodLat: Double? = null
            var goodLon = 0.0
            for (i in 0 until n) {
                if (combined[i] && goodLat != null) {
                    heldLat[i] = goodLat; heldLon[i] = goodLon
                } else {
                    heldLat[i] = rawLat[i]; heldLon[i] = rawLon[i]
                    goodLat = rawLat[i]; goodLon = rawLon[i]
                }
            }
            if (prev != null && combined.contentEquals(prev)) return Cleaned(
                LongArray(n) { points[it].us }, heldLat, heldLon, combined)
            prev = combined
        }
        return Cleaned(LongArray(n) { points[it].us }, heldLat, heldLon, combined)
    }

    // ---------------------------------------------------------------- stage 3

    fun instantSpeed(c: Cleaned, windowS: Double, distrust: BooleanArray?, maxReachS: Double = windowS * 5): DoubleArray {
        val n = c.us.size
        val t = c.us
        val speeds = DoubleArray(n)
        var j = 0
        for (i in 0 until n) {
            while (secs(t[i], t[j]) > windowS) j++
            var k = j
            if (distrust != null) {
                while (k < i && distrust[k]) k++
                if (k == i) {
                    k = j - 1
                    while (k >= 0 && distrust[k]) k--
                    if (k < 0 || secs(t[i], t[k]) > maxReachS) {
                        speeds[i] = 0.0
                        continue
                    }
                }
            }
            val dt = secs(t[i], t[k])
            speeds[i] = if (dt > 0) haversineM(c.lat[k], c.lon[k], c.lat[i], c.lon[i]) / dt * 3.6 else 0.0
        }
        return speeds
    }

    fun legSpeed(c: Cleaned): DoubleArray {
        val n = c.us.size
        val speeds = DoubleArray(n)
        for (i in 1 until n) {
            val dt = secs(c.us[i], c.us[i - 1])
            if (dt > 0) speeds[i] = haversineM(c.lat[i - 1], c.lon[i - 1], c.lat[i], c.lon[i]) / dt * 3.6
        }
        return speeds
    }

    // ---------------------------------------------------------------- stage 4a/4b

    fun hampel(us: LongArray, speeds: DoubleArray, windowS: Double, zThresh: Double, minAbsKmh: Double,
               madFloorKmh: Double, gapZThresh: Double? = null, gapRatio: Double = 1.5,
               force: BooleanArray? = null, exclS: Double = 0.0): Pair<DoubleArray, BooleanArray> {
        val n = speeds.size
        val epochs = DoubleArray(n) { us[it] / 1e6 }
        val out = speeds.copyOf()
        val flagged = BooleanArray(n)
        val medianDt = if (n > 1) median(DoubleArray(n - 1) { epochs[it + 1] - epochs[it] }) else 1.0
        for (i in 0 until n) {
            val lo = bisectLeft(epochs, epochs[i] - windowS)
            val hi = bisectRight(epochs, epochs[i] + windowS)
            val local: DoubleArray = if (exclS > 0) {
                val elo = bisectLeft(epochs, epochs[i] - exclS)
                val ehi = bisectRight(epochs, epochs[i] + exclS)
                // Python slices clamp: speeds[lo:elo] is empty when elo < lo
                val a = if (elo > lo) speeds.copyOfRange(lo, elo) else DoubleArray(0)
                val b = if (hi > ehi) speeds.copyOfRange(ehi, hi) else DoubleArray(0)
                a + b
            } else speeds.copyOfRange(lo, hi)
            if (local.size < 3) continue
            val med = median(local)
            val mad = median(DoubleArray(local.size) { abs(local[it] - med) })
            val madFloored = max(mad, madFloorKmh / 1.4826)
            val z = abs(speeds[i] - med) / (1.4826 * madFloored)
            var thresh = zThresh
            if (gapZThresh != null && i > 0 && medianDt > 0) {
                val dtIn = epochs[i] - epochs[i - 1]
                if (dtIn > medianDt * gapRatio) thresh = min(thresh, gapZThresh)
            }
            val forced = force != null && force[i]
            if (forced || (z > thresh && abs(speeds[i] - med) > minAbsKmh)) {
                out[i] = med
                flagged[i] = true
            }
        }
        return out to flagged
    }

    // ---------------------------------------------------------------- stage 5

    fun accelDespike(us: LongArray, speeds: DoubleArray, maxAccel: Double, maxDtS: Double = 3.0,
                     peakSwingMult: Double = 2.0): Pair<DoubleArray, BooleanArray> {
        val n = speeds.size
        val out = speeds.copyOf()
        val flagged = BooleanArray(n)
        for (i in 1 until n - 1) {
            val dtIn = secs(us[i], us[i - 1])
            val dtOut = secs(us[i + 1], us[i])
            if (dtIn <= 0 || dtOut <= 0 || dtIn > maxDtS || dtOut > maxDtS) continue
            val aIn = (speeds[i] - speeds[i - 1]) / dtIn
            val aOut = (speeds[i + 1] - speeds[i]) / dtOut
            val triggered = when {
                aIn > 0 && aOut < 0 -> (abs(aIn) > maxAccel || abs(aOut) > maxAccel) &&
                    aIn - aOut > peakSwingMult * maxAccel
                aIn < 0 && aOut > 0 -> abs(aIn) > maxAccel && abs(aOut) > maxAccel
                else -> false
            }
            if (triggered) {
                val frac = dtIn / (dtIn + dtOut)
                out[i] = speeds[i - 1] + (speeds[i + 1] - speeds[i - 1]) * frac
                flagged[i] = true
            }
        }
        return out to flagged
    }

    // ---------------------------------------------------------------- stage 6

    class Plateau(val speeds: DoubleArray, val flagged: BooleanArray, val pre: Array<Double?>, val post: Array<Double?>)

    fun plateauDespike(us: LongArray, speeds: DoubleArray, flankLoS: Double, flankHiS: Double,
                       spikeKmh: Double, matchKmh: Double): Plateau {
        val n = speeds.size
        val epochs = DoubleArray(n) { us[it] / 1e6 }
        val out = speeds.copyOf()
        val flagged = BooleanArray(n)
        val pres = arrayOfNulls<Double>(n)
        val posts = arrayOfNulls<Double>(n)
        for (i in 0 until n) {
            val preLo = bisectLeft(epochs, epochs[i] - flankHiS)
            val preHi = bisectRight(epochs, epochs[i] - flankLoS)
            val postLo = bisectLeft(epochs, epochs[i] + flankLoS)
            val postHi = bisectRight(epochs, epochs[i] + flankHiS)
            if (preHi <= preLo || postHi <= postLo) continue
            val pre = median(speeds, preLo, preHi)
            val post = median(speeds, postLo, postHi)
            pres[i] = pre
            posts[i] = post
            if (abs(pre - post) < matchKmh && abs(speeds[i] - pre) > spikeKmh && abs(speeds[i] - post) > spikeKmh) {
                out[i] = (pre + post) / 2.0
                flagged[i] = true
            }
        }
        return Plateau(out, flagged, pres, posts)
    }

    // ---------------------------------------------------------------- stage 7, 7b

    fun sanityCeiling(speeds: DoubleArray, pre: Array<Double?>, post: Array<Double?>, ceiling: Double): DoubleArray {
        val out = speeds.copyOf()
        for (i in speeds.indices) {
            if (speeds[i] > ceiling) {
                val a = pre[i]
                val b = post[i]
                out[i] = when {
                    a != null && b != null -> (a + b) / 2.0
                    a != null -> a
                    b != null -> b
                    else -> ceiling
                }
            }
        }
        return out
    }

    fun legSpikes(speeds: DoubleArray, legs: Int, ratio: Double, minAbsKmh: Double): BooleanArray {
        val n = speeds.size
        val out = BooleanArray(n)
        for (i in legs until n - legs) {
            val ref = max(median(speeds, i - legs, i), median(speeds, i + 1, i + 1 + legs))
            out[i] = speeds[i] > ratio * ref && speeds[i] - ref >= minAbsKmh
        }
        return out
    }

    fun glitchClamp(us: LongArray, speeds: DoubleArray, flagged: BooleanArray, buffer: Int, contextS: Double): DoubleArray {
        val n = speeds.size
        val near = BooleanArray(n)
        for (i in 0 until n) if (flagged[i]) for (k in max(0, i - buffer) until min(n, i + buffer + 1)) near[k] = true
        val out = speeds.copyOf()
        for (i in 0 until n) {
            if (!near[i]) continue
            var lo = i
            var hi = i
            while (lo > 0 && secs(us[i], us[lo - 1]) <= contextS) lo--
            while (hi < n - 1 && secs(us[hi + 1], us[i]) <= contextS) hi++
            var cap: Double? = null
            for (k in lo..hi) if (!near[k] && (cap == null || speeds[k] > cap)) cap = speeds[k]
            if (cap != null && speeds[i] > cap) out[i] = cap
        }
        return out
    }

    fun cumulativeDistance(c: Cleaned): DoubleArray {
        val n = c.us.size
        val dist = DoubleArray(n)
        var running = 0.0
        for (i in 1 until n) {
            running += haversineM(c.lat[i - 1], c.lon[i - 1], c.lat[i], c.lon[i])
            dist[i] = running
        }
        return dist
    }

    // ---------------------------------------------------------------- pipeline

    /** run_pipeline, the columns import.sql takes, rounded as the CSV is. */
    fun run(points: List<Point>, r: Rules = Rules()): List<Filtered> {
        if (points.isEmpty()) return emptyList()
        val c = cleanPositions(points, r)
        val us = c.us
        val leg = legSpeed(c)
        val (_, legFlag) = hampel(us, leg, r.legHampelWindowS, r.legHampelZThresh, r.legHampelMinAbsKmh,
            r.legHampelMadFloorKmh, exclS = r.legHampelExclS)
        val distrust = BooleanArray(us.size) { c.outlier[it] || legFlag[it] }
        val speed2s = instantSpeed(c, r.speedWindowS, distrust)
        val (sHampel, hampelFlag) = hampel(us, speed2s, r.hampelWindowS, r.hampelZThresh, r.hampelMinAbsKmh,
            r.hampelMadFloorKmh, gapZThresh = r.hampelGapZThresh, gapRatio = r.hampelGapRatio, force = legFlag)
        val (sAccel, _) = accelDespike(us, sHampel, r.maxAccelKmhS, peakSwingMult = r.accelPeakSwingMult)
        val p = plateauDespike(us, sAccel, r.plateauFlankLoS, r.plateauFlankHiS, r.plateauSpikeKmh, r.plateauMatchKmh)
        val sSane = sanityCeiling(p.speeds, p.pre, p.post, r.absoluteMaxSpeedKmh)
        val spike = legSpikes(leg, r.spikeLegs, r.spikeRatio, r.spikeMinAbsKmh)
        val glitch = BooleanArray(us.size) { c.outlier[it] || legFlag[it] || hampelFlag[it] || spike[it] }
        val final = glitchClamp(us, sSane, glitch, r.glitchBuffer, r.glitchContextS)
        val dist = cumulativeDistance(c)
        return List(us.size) { i ->
            Filtered(us[i], c.lat[i], c.lon[i], points[i].hr, round(final[i], 3), round(dist[i], 2))
        }
    }
}
