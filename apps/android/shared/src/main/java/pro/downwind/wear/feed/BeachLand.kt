package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sqrt

/**
 * The land at each beach (#141), for asking a rider who has come ashore
 * whether to stop recording. Publish makes runs/beach-land.json from the
 * beaches and the detailed coastline (db/beach_land.py, which has the same
 * classify for tests): per beach a box, and the coast edges near it with the
 * land on their left. Fetched like the site's other files (SiteFiles), so
 * the last copy works offline. Keep in step with the Apple BeachLand.swift.
 */
@Serializable
data class BeachLand(val v: Int = 1, val beaches: List<Beach>) {
    @Serializable
    data class Beach(
        val name: String,
        /** south, west, north, east */
        val box: List<Double>,
        /** lat1, lon1, lat2, lon2 per edge, land on the left. */
        val edges: List<Double>,
    ) {
        fun holds(lat: Double, lon: Double) =
            box.size == 4 && box[0] <= lat && lat <= box[2] && box[1] <= lon && lon <= box[3]
    }

    sealed interface Place {
        /** More than SHORE up on land at this beach. */
        data class Land(val beach: String) : Place
        /** More than SHORE out on the water at this beach. */
        data class Water(val beach: String) : Place
        /** At the water's edge at this beach. */
        data class Shore(val beach: String) : Place
        /** Not at any beach: out on a run, or somewhere else. */
        data object Away : Place
    }

    /** Where a point is: the nearest coast edge of the beaches whose box holds it says how far from the shore, and its side says which. */
    fun place(lat: Double, lon: Double): Place {
        var bestD = Double.NaN
        var bestFacing = 0.0
        var bestLeft = false
        var bestName: String? = null
        val k = cos(Math.toRadians(lat))
        for (b in beaches) {
            if (!b.holds(lat, lon)) continue
            val e = b.edges
            var found = false
            var i = 0
            while (i + 3 < e.size) {
                val ax = (e[i + 1] - lon) * k
                val ay = e[i] - lat
                val bx = (e[i + 3] - lon) * k
                val by = e[i + 2] - lat
                i += 4
                val dx = bx - ax
                val dy = by - ay
                val l = dx * dx + dy * dy
                val t = if (l == 0.0) 0.0 else (-(ax * dx + ay * dy) / l).coerceIn(0.0, 1.0)
                val px = ax + t * dx
                val py = ay + t * dy
                val d = Math.round(sqrt(px * px + py * py) * M_PER_DEG * 1000) / 1000.0
                val cross = dx * -ay - dy * -ax
                // Of edges equally near (a shared corner), the one facing the point most.
                val facing = if (l == 0.0) 0.0 else abs(cross) / sqrt(l)
                if (bestName == null || d < bestD || (d == bestD && facing > bestFacing)) {
                    bestD = d; bestFacing = facing; bestLeft = cross > 0; bestName = b.name
                }
                found = true
            }
            if (!found && bestName == null) {
                bestD = Double.POSITIVE_INFINITY; bestLeft = false; bestName = b.name
            }
        }
        val name = bestName ?: return Place.Away
        if (bestD <= SHORE) return Place.Shore(name)
        return if (bestLeft) Place.Land(name) else Place.Water(name)
    }

    companion object {
        const val PATH = "beach-land.json"
        /** Within this of the coast it's neither land nor water: a fix on the sand, or GPS wobble. */
        const val SHORE = 25.0
        private const val M_PER_DEG = 111195.0
        private const val DAY_MS = 86_400_000L

        fun decode(text: String): BeachLand? = runCatching { runJson.decodeFromString(serializer(), text) }.getOrNull()

        /** The last copy fetched, if any (nothing to ask about without one). */
        fun cached(files: SiteFiles): BeachLand? = files.cached(PATH)?.let { decode(it.text) }

        /** The cached copy, refreshed from the CDN when it's over a day old. */
        suspend fun load(files: SiteFiles, maxAgeMs: Long = DAY_MS): BeachLand? {
            val old = files.cached(PATH)
            if (old != null && System.currentTimeMillis() - old.fetched < maxAgeMs) return decode(old.text)
            files.refresh(PATH)?.let { c -> decode(c.text)?.let { return it } }
            return old?.let { decode(it.text) }
        }
    }
}

/**
 * When to ask "Landed at Ka'a. Stop recording?" during a run (#141): once the
 * run has been out on the water, and the rider has then been up on land at a
 * beach for WAIT seconds. Asks once; it can ask again only after the run is
 * back on the water, so "Keep going" needs nothing else. It never stops a run.
 * Keep in step with the Apple LandAsk.
 */
class LandAsk {
    var armed = false
        private set
    private var awaySince: Double? = null
    private var landSince: Double? = null

    /** Takes a fix's place; the beach to ask about, once, when it's time. */
    fun take(t: Double, accuracy: Double?, place: BeachLand.Place): String? {
        if (accuracy != null && accuracy > MAX_ACCURACY) return null
        when (place) {
            is BeachLand.Place.Water -> {
                armed = true; awaySince = null; landSince = null
            }
            BeachLand.Place.Away -> {
                landSince = null
                if (!armed) {
                    val s = awaySince ?: t
                    awaySince = s
                    if (t - s >= AWAY_ARMS) armed = true
                }
            }
            is BeachLand.Place.Shore -> {
                landSince = null; awaySince = null
            }
            is BeachLand.Place.Land -> {
                awaySince = null
                if (!armed) return null
                val s = landSince ?: t
                landSince = s
                if (t - s >= WAIT) {
                    armed = false
                    landSince = null
                    return place.beach
                }
            }
        }
        return null
    }

    companion object {
        /** On land this long before asking. */
        const val WAIT = 60.0
        /** Out of every beach's box this long counts as out on the water too. */
        const val AWAY_ARMS = 300.0
        /** Fixes rougher than this say nothing. */
        const val MAX_ACCURACY = 25.0
    }
}
