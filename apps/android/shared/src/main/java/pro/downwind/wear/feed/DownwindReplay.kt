package pro.downwind.wear.feed

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sqrt

// The downwind replay (dwp #110): every hub rider's runs in a region, all
// started at the same moment and played sped up on one clock, as
// web/lib/components/downwind-replay.js plays publish's
// replay/region=<slug>/data.csv. Mirrors DownwindReplay.swift.

/** A run in the replay: seconds from its start, where it was then, and m/s to the next point. */
class ReplayRun(
    val id: Int,
    val rider: String,
    val start: Double,
    val t: DoubleArray,
    val lon: DoubleArray,
    val lat: DoubleArray,
    val v: DoubleArray,
) {
    val duration: Double get() = t.last()

    data class At(val lon: Double, val lat: Double, val v: Double, val i: Int)

    /** Where the run was at s (seconds from its start); null once it has finished. */
    fun at(s: Double): At? {
        if (t.size < 2 || s >= t.last()) return null
        if (s <= t[0]) return At(lon[0], lat[0], v[0], 0)
        var lo = 0
        var hi = t.size - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) / 2
            if (t[mid] <= s) lo = mid else hi = mid
        }
        val f = (s - t[lo]) / maxOf(t[lo + 1] - t[lo], 1.0)
        return At(lon[lo] + (lon[lo + 1] - lon[lo]) * f, lat[lo] + (lat[lo + 1] - lat[lo]) * f, v[lo], lo)
    }
}

object DownwindReplay {
    data class View(val west: Double, val south: Double, val east: Double, val north: Double)

    /** The spot's view, as trail-heatmap.js HEATMAP_SPOTS. */
    fun view(spot: Spot): View = when (spot) {
        Spot.KIHEI -> View(-156.495, 20.64, -156.405, 20.8)
        Spot.MALIKO -> View(-156.5, 20.88, -156.325, 20.96)
    }

    /** The file under the CDN's root (region_slug in publish). */
    fun path(spot: Spot): String = "replay/region=${if (spot == Spot.KIHEI) "kihei" else "maui-north-shore"}/data.csv"

    /**
     * run, rider, start (first row of a run only), t (s from its start), dx, dy (1e-5 degrees
     * from the point before; the first point absolute). Runs of one point are left out.
     */
    fun runs(csv: String): List<ReplayRun> {
        val rows = Csv.parse(csv)
        if (rows.isEmpty()) return emptyList()
        val col = Columns(rows[0])
        val out = ArrayList<ReplayRun>()
        var id: Int? = null
        var rider = ""
        var start = 0.0
        val t = ArrayList<Double>()
        val lon = ArrayList<Double>()
        val lat = ArrayList<Double>()
        var x = 0.0
        var y = 0.0
        fun finish() {
            val n = t.size
            if (id != null && n > 1) {
                val v = DoubleArray(n) { i ->
                    if (i == n - 1) 0.0 else {
                        val dx = (lon[i + 1] - lon[i]) * 111320 * cos(lat[i] * PI / 180)
                        val dy = (lat[i + 1] - lat[i]) * 110540
                        sqrt(dx * dx + dy * dy) / maxOf(t[i + 1] - t[i], 1.0)
                    }
                }
                out += ReplayRun(id!!, rider, start, t.toDoubleArray(), lon.toDoubleArray(), lat.toDoubleArray(), v)
            }
            t.clear(); lon.clear(); lat.clear()
        }
        for (row in rows.drop(1)) {
            val r = col.num(row, "run")?.toInt() ?: continue
            val s = col.num(row, "t") ?: continue
            val dx = col.num(row, "dx") ?: continue
            val dy = col.num(row, "dy") ?: continue
            if (r != id) {
                finish()
                id = r
                rider = col.text(row, "rider") ?: ""
                start = col.num(row, "start") ?: 0.0
                x = 0.0
                y = 0.0
            }
            x += dx
            y += dy
            t += s
            lon += x / 1e5
            lat += y / 1e5
        }
        finish()
        return out
    }

    /** The median run's length (s): it plays in the chosen seconds. */
    fun median(runs: List<ReplayRun>): Double {
        val d = runs.map { it.duration }.sorted()
        if (d.isEmpty()) return 1.0
        return if (d.size % 2 == 1) d[d.size / 2] else (d[d.size / 2 - 1] + d[d.size / 2]) / 2
    }

    /** Speed in 8 steps from 6 kn (0, blue) to 18 kn (7, red), as the site colors it. */
    fun speedStep(ms: Double): Int = (7 * ((ms * 1.944 - 6) / 12).coerceIn(0.0, 1.0)).roundToInt()

    /** The riders in the file, most runs first. */
    fun riders(runs: List<ReplayRun>): List<String> =
        runs.groupingBy { it.rider }.eachCount().entries
            .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).map { it.key }
}
