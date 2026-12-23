package pro.downwind.wear.feed

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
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
    fun path(spot: Spot): String = "replay/region=${regionSlug(spot)}/data.csv"

    /** The spot's region as publish's region_slug names it. */
    fun regionSlug(spot: Spot): String = if (spot == Spot.KIHEI) "kihei" else "maui-north-shore"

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

/** A heat map cell: its southwest corner, and how bright, 0 (fewest runs) to TrailHeatmap.LEVELS − 1. */
data class HeatCell(val lon: Double, val lat: Double, val level: Int)

/**
 * The spot's trail heat map, as web/lib/components/trail-heatmap.js draws
 * publish's heatmap/region=<slug>/data.csv: runs through each cell of one
 * grid over the globe, cell (i, j) with its southwest corner at
 * lon i·CELL − 180, lat j·CELL − 90. Mirrors TrailHeatmap.swift.
 */
object TrailHeatmap {
    /** publish's HEATMAP_CELL, in degrees. */
    const val CELL = 0.0002
    const val LEVELS = 16

    fun path(spot: Spot): String = "heatmap/region=${DownwindReplay.regionSlug(spot)}/data.csv"

    /** i, j, runs: each cell's brightness on the site's log scale, 1 run to the most. */
    fun cells(csv: String): List<HeatCell> {
        val rows = Csv.parse(csv)
        if (rows.isEmpty()) return emptyList()
        val col = Columns(rows[0])
        val raw = rows.drop(1).mapNotNull { row ->
            val i = col.num(row, "i") ?: return@mapNotNull null
            val j = col.num(row, "j") ?: return@mapNotNull null
            val n = col.num(row, "runs") ?: return@mapNotNull null
            Triple(i, j, n)
        }
        val top = ln(maxOf(2.0, raw.maxOfOrNull { it.third } ?: 2.0))
        return raw.map { (i, j, n) ->
            val norm = (0.12 + 0.88 * ln(maxOf(n, 1.0)) / top).coerceIn(0.12, 1.0)
            HeatCell(i * CELL - 180, j * CELL - 90, (norm * (LEVELS - 1)).roundToInt())
        }
    }

    private fun norm(level: Int) = level.toDouble() / (LEVELS - 1)

    /** The site's color for a level (d3's turbo at 0.15 + 0.8·t), r, g, b in 0…1. */
    fun rgb(level: Int): Triple<Double, Double, Double> {
        val t = 0.15 + 0.8 * norm(level)
        fun poly(vararg c: Double) = c.foldRight(0.0) { k, acc -> k + t * acc }.coerceIn(0.0, 1.0)
        return Triple(
            poly(0.13572138, 4.61539260, -42.66032258, 132.13108234, -152.94239396, 59.28637943),
            poly(0.09140261, 2.19418839, 4.84296658, -14.18503333, 4.27729857, 2.82956604),
            poly(0.10667330, 12.64194608, -60.58204836, 110.36276771, -89.90310912, 27.34824973),
        )
    }

    /** How opaque a level is drawn, as the site: the faintest still shows. */
    fun alpha(level: Int): Double = minOf(1.0, (90 + 255 * norm(level)) / 255)
}
