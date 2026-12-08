package pro.downwind.wear.feed

import java.time.Instant

/**
 * Which wind station is a run's top (where it starts) and which its end, for
 * the Wind top and Wind end fields. Hard-coded per spot for now: Kīhei runs go
 * from the Kīhei station to Wailea, Maliko runs from Hoʻokipa to Kanaha, and a
 * run going the other way swaps them. Which way: toward the destination when
 * there is one, else from the station the run started nearer. Mirrors
 * apps/apple/DwpFeed/Sources/DwpFeed/WindEnds.swift.
 */
object WindEnds {
    data class Site(val site: String, val label: String, val lat: Double, val lon: Double)

    /** Each spot's stations in the usual run's order: top, then end. */
    val sites: Map<Spot, Pair<Site, Site>> = mapOf(
        Spot.KIHEI to (Site("kihei", "Kīhei", 20.785, -156.466) to Site("wailea", "Wailea", 20.686, -156.443)),
        Spot.MALIKO to (Site("hookipa", "Hoʻokipa", 20.933, -156.357) to Site("kanaha", "Kanaha", 20.898, -156.437)),
    )

    /** Top and end for a run at [spot] that started at [start], heading to [dest]. */
    fun of(spot: Spot, start: Pair<Double, Double>?, dest: Pair<Double, Double>?): Pair<Site, Site>? {
        val (a, b) = sites[spot] ?: return null
        return if (reversed(a, b, start, dest)) b to a else a to b
    }

    /** Going from b's end toward a's. Positions along the a→b line, flat (fine over a few km). */
    internal fun reversed(a: Site, b: Site, start: Pair<Double, Double>?, dest: Pair<Double, Double>?): Boolean {
        if (start == null) return false
        val k = Math.cos(Math.toRadians(a.lat))
        val dx = (b.lon - a.lon) * k
        val dy = b.lat - a.lat
        fun along(p: Pair<Double, Double>) = ((p.second - a.lon) * k * dx + (p.first - a.lat) * dy) / (dx * dx + dy * dy)
        val s = along(start)
        if (dest != null) {
            val d = along(dest)
            if (Math.abs(d - s) > 0.1) return d < s
        }
        return s > 0.5
    }

    /** Both ends with their readings from the spot's feed; a station not reporting shows a dash. */
    fun winds(spot: Spot?, feed: SpotFeed?, start: Pair<Double, Double>?, dest: Pair<Double, Double>?, now: Double): Pair<WindAt?, WindAt?> {
        val ends = spot?.let { of(it, start, dest) } ?: return null to null
        fun at(s: Site): WindAt {
            val st = feed?.stations?.firstOrNull { it.site == s.site }
            val age = st?.let { FeedTime.instant(it.stamp)?.let { t -> now - t.epochSecond } }
            return WindAt(s.label, st?.avg, st?.dir, age)
        }
        return at(ends.first) to at(ends.second)
    }
}
