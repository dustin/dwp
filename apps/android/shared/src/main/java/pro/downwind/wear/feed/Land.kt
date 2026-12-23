package pro.downwind.wear.feed

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * The island outlines, for the run screen's Land field (#119): how far to the nearest coast and which way.
 * islands.json is the site's web/lib/data/islands.json (db/islands/islands-geojson.py writes both), bundled in
 * the assets from the Apple package's Resources, so it works offshore with no phone or network. The math is the
 * live map's landDistance (land-distance.js), planar around the point; testcases/land-distance.json holds all
 * the copies to it. Mirrors Land.swift.
 */
class Land(rings: List<List<List<Double>>>) {
    /** Each ring as flat lon, lat pairs, and its box (south, west, north, east) to skip rings that can't be nearer. */
    internal val rings: List<DoubleArray>
    private val boxes: List<DoubleArray>

    init {
        val kept = rings.filter { it.size >= 2 }
        this.rings = kept.map { r -> DoubleArray(r.size * 2) { i -> r[i / 2][i % 2] } }
        boxes = kept.map { r ->
            doubleArrayOf(r.minOf { it[1] }, r.minOf { it[0] }, r.maxOf { it[1] }, r.maxOf { it[0] })
        }
    }

    /** Meters to the coast (0 on land), and degrees from north to the nearest coast point (null on land). */
    data class Nearest(val meters: Double, val bearing: Double?)

    fun nearest(lat: Double, lon: Double): Nearest? {
        if (rings.isEmpty()) return null
        val kx = KX * cos(lat * PI / 180)
        val ky = KY
        var best = Double.POSITIVE_INFINITY
        var bx0 = 0.0
        var by0 = 0.0
        for ((k, ring) in rings.withIndex()) {
            val box = boxes[k]
            // Farther than the best so far even at the box's nearest edge: nothing in it is nearer.
            val ex = max(0.0, max(box[1] - lon, lon - box[3])) * kx
            val ey = max(0.0, max(box[0] - lat, lat - box[2])) * ky
            if (sqrt(ex * ex + ey * ey) > best) continue
            var inside = false
            val n = ring.size / 2
            var j = n - 1
            for (i in 0 until n) {
                val ax = (ring[2 * j] - lon) * kx
                val ay = (ring[2 * j + 1] - lat) * ky
                val bx = (ring[2 * i] - lon) * kx
                val by = (ring[2 * i + 1] - lat) * ky
                if ((ay > 0) != (by > 0) && 0.0 < ((ax - bx) * (0 - by)) / (ay - by) + bx) inside = !inside
                val dx = bx - ax
                val dy = by - ay
                val l2 = dx * dx + dy * dy
                val t = if (l2 > 0) max(0.0, min(1.0, -(ax * dx + ay * dy) / l2)) else 0.0
                val px = ax + t * dx
                val py = ay + t * dy
                val d = sqrt(px * px + py * py)
                if (d < best) { best = d; bx0 = px; by0 = py }
                j = i
            }
            if (inside) return Nearest(0.0, null)
        }
        val b = atan2(bx0, by0) * 180 / PI
        return Nearest(best, if (b < 0) b + 360 else b)
    }

    companion object {
        const val KX = 111320.0
        const val KY = 110540.0

        /** From islands.json (a GeoJSON FeatureCollection of Polygons; the outer ring of each). */
        fun decode(text: String): Land? = runCatching {
            Land(Json.parseToJsonElement(text).jsonObject["features"]!!.jsonArray.mapNotNull { f ->
                f.jsonObject["geometry"]?.jsonObject?.get("coordinates")?.jsonArray?.firstOrNull()?.jsonArray?.map { p ->
                    p.jsonArray.map { it.jsonPrimitive.double }
                }
            })
        }.getOrNull()
    }
}

/** Where the rider is, for the Land and Beach fields: the nearest coast and the nearest beach, from the last fix. */
data class Whereabouts(
    val land: Land.Nearest?,
    val beach: String?,
    val beachMeters: Double?,
    val beachBearing: Double?,
) {
    companion object {
        fun of(lat: Double, lon: Double, land: Land?, beaches: List<Beach>): Whereabouts {
            val b = beaches.minByOrNull { Geo.meters(lat, lon, it.lat, it.lon) }
            return Whereabouts(
                land?.nearest(lat, lon), b?.name,
                b?.let { Geo.meters(lat, lon, it.lat, it.lon) }, b?.let { Geo.bearing(lat, lon, it.lat, it.lon) },
            )
        }
    }
}
