package pro.downwind.wear.feed

import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * db/nearest_land.py on the phone (dwp #176): each trackpoint's nearest
 * point on land, for the automatic trim and the furthest from land. The
 * coastline is runs/run-rules.json's (RunRules.coast), which is what the
 * server finds it on; the grid search is nearest_land.py's Coast, step for
 * step, so the answers are the server's (RunCorpusTest checks them against
 * the corpus's stored points).
 */
class NearestLand(islands: List<List<DoubleArray>>) {
    private companion object {
        const val CELL = 0.01
        const val MAX_RINGS = 150
        const val FAR_CELL = 0.1
        const val BLOCK = MAX_RINGS + 1
        const val M_PER_DEG_MIN = 6371000.0 * PI / 180.0 * 0.86

        /** Python's float // (floatobject.c float_floor_div). */
        fun floorDiv(vx: Double, wx: Double): Double {
            var mod = vx % wx
            var div = (vx - mod) / wx
            if (mod != 0.0 && ((wx < 0) != (mod < 0))) {
                mod += wx
                div -= 1.0
            }
            return if (div != 0.0) {
                var f = floor(div)
                if (div - f > 0.5) f += 1.0
                f
            } else Math.copySign(0.0, vx / wx)
        }

        fun cell(v: Double): Int = floorDiv(v, CELL).toInt()

        /** nearest_land.haversine: ST_Distance_Sphere's formula. */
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
    }

    private val n = islands.size
    private val isl: IntArray
    private val ax: DoubleArray
    private val ay: DoubleArray
    private val bx: DoubleArray
    private val by: DoubleArray
    private val grid = HashMap<Long, MutableList<Int>>()
    private val rows = HashMap<Int, MutableList<Int>>()
    private val blocks = HashSet<Long>()
    private val far = HashMap<Long, Pair<Double, Double>>()

    private fun key(i: Int, j: Int): Long = (i.toLong() shl 32) or (j.toLong() and 0xffffffffL)

    init {
        val e = ArrayList<DoubleArray>()
        val owner = ArrayList<Int>()
        for ((k, rings) in islands.withIndex()) for (ring in rings) {
            val m = ring.size / 2
            for (p in 0 until m) {
                val q = (p + 1) % m
                e.add(doubleArrayOf(ring[2 * p], ring[2 * p + 1], ring[2 * q], ring[2 * q + 1]))
                owner.add(k)
            }
        }
        isl = owner.toIntArray()
        ax = DoubleArray(e.size) { e[it][0] }
        ay = DoubleArray(e.size) { e[it][1] }
        bx = DoubleArray(e.size) { e[it][2] }
        by = DoubleArray(e.size) { e[it][3] }
        for (k in e.indices) {
            val i0 = min(cell(ax[k]), cell(bx[k]))
            val i1 = max(cell(ax[k]), cell(bx[k]))
            val j0 = min(cell(ay[k]), cell(by[k]))
            val j1 = max(cell(ay[k]), cell(by[k]))
            for (j in j0..j1) {
                rows.getOrPut(j) { ArrayList() }.add(k)
                for (i in i0..i1) grid.getOrPut(key(i, j)) { ArrayList() }.add(k)
            }
        }
        for (g in grid.keys) {
            val i = (g shr 32).toInt()
            val j = g.toInt()
            blocks.add(key(Math.floorDiv(i, BLOCK), Math.floorDiv(j, BLOCK)))
        }
    }

    private class C(val d2: Double, val px: Double, val py: Double)

    private fun closest(x: Double, y: Double, k: Int): C {
        val dx = bx[k] - ax[k]
        val dy = by[k] - ay[k]
        val l = dx * dx + dy * dy
        var t = if (l == 0.0) 0.0 else ((x - ax[k]) * dx + (y - ay[k]) * dy) / l
        t = if (t < 0) 0.0 else if (t > 1) 1.0 else t
        val px = ax[k] + t * dx
        val py = ay[k] + t * dy
        return C((px - x) * (px - x) + (py - y) * (py - y), px, py)
    }

    private fun crosses(x: Double, y: Double, k: Int): Boolean =
        (ay[k] > y) != (by[k] > y) && x < ax[k] + (y - ay[k]) * (bx[k] - ax[k]) / (by[k] - ay[k])

    fun inside(x: Double, y: Double): Boolean {
        val c = IntArray(n)
        for (k in rows[cell(y)] ?: emptyList()) if (crosses(x, y, k)) c[isl[k]]++
        return c.any { it % 2 == 1 }
    }

    /** (lat, lon) of the nearest land, the point itself on land. */
    fun nearest(lat: Double, lon: Double): Pair<Double, Double> {
        val x = lat
        val y = lon
        if (inside(x, y)) return lat to lon
        val ci = cell(x)
        val cj = cell(y)
        val bi = Math.floorDiv(ci, BLOCK)
        val bj = Math.floorDiv(cj, BLOCK)
        var near = false
        for (di in -1..1) for (dj in -1..1) if (key(bi + di, bj + dj) in blocks) near = true
        if (!near) {
            val fk = key(Math.rint(x / FAR_CELL).toInt(), Math.rint(y / FAR_CELL).toInt())
            return far.getOrPut(fk) { scan(x, y, HashMap()) }
        }
        val best = HashMap<Int, C>()
        val seen = HashSet<Int>()
        var win: Triple<Double, Double, Double>? = null
        for (r in 0..MAX_RINGS + 1) {
            win?.let { if (it.first < (r - 1) * CELL * M_PER_DEG_MIN) return it.second to it.third }
            if (r > MAX_RINGS) break
            for (i in ci - r..ci + r) {
                val js = if (i == ci - r || i == ci + r) (cj - r..cj + r).toList() else listOf(cj - r, cj + r)
                for (j in js) for (k in grid[key(i, j)] ?: emptyList()) {
                    if (!seen.add(k)) continue
                    val c = closest(x, y, k)
                    val b = best[isl[k]]
                    if (b == null || c.d2 < b.d2) best[isl[k]] = c
                }
            }
            if (best.isNotEmpty()) win = pick(x, y, best)
        }
        return scan(x, y, best)
    }

    /** min((haversine, px, py)) over the islands' planar nearest points. */
    private fun pick(x: Double, y: Double, best: Map<Int, C>): Triple<Double, Double, Double> {
        var w: Triple<Double, Double, Double>? = null
        for (c in best.values) {
            val t = Triple(haversine(x, y, c.px, c.py), c.px, c.py)
            if (w == null || t.first < w.first || (t.first == w.first &&
                    (t.second < w.second || (t.second == w.second && t.third < w.third)))) w = t
        }
        return w!!
    }

    private fun scan(x: Double, y: Double, best: HashMap<Int, C>): Pair<Double, Double> {
        for (k in isl.indices) {
            val c = closest(x, y, k)
            val b = best[isl[k]]
            if (b == null || c.d2 < b.d2) best[isl[k]] = c
        }
        val w = pick(x, y, best)
        return w.second to w.third
    }
}
