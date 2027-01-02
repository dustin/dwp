package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import kotlin.math.pow
import kotlin.math.roundToLong

/**
 * Private destination overrides (#136): someone watching a live run can say
 * where they think a rider is going, on their own phone. It changes only what
 * that person sees (the destination, distance to go and ETA); the rider and
 * everyone else keep the rider's own destination. An override belongs to one
 * session, so the rider's next run starts without it, and it's dropped after
 * [DestinationOverrides.KEEP] either way.
 *
 * The ETA comes from the trail the same way dwp-api's etaOver works it out for
 * the feed (api/src/Live/Feed.hs), rounded the same. Mirrors
 * apps/apple/DwpFeed/Sources/DwpFeed/DestinationOverride.swift and
 * web/lib/components/dest-override.js; all three run
 * testcases/destination-override.json.
 */
@Serializable
data class DestinationOverride(val session: String, val to: Destination, val t: Double)

object DestinationOverrides {
    /** Seconds of track the closing speed comes from. */
    const val WINDOW = 30.0

    /** Less track than this: distance only. */
    const val MIN_SPAN = 15.0

    /** m/s: closing slower than this gets no minutes. */
    const val CLOSING = 0.3

    /** An override older than this is gone. */
    const val KEEP = 24 * 3600.0

    /** The feed's eta for a trail (oldest first) and a destination. */
    fun eta(points: List<OutRider.Pt>, d: Destination): LiveFeed.Eta? {
        val last = points.lastOrNull() ?: return null
        var i = points.size - 1
        while (i > 0 && points[i - 1].t >= last.t - WINDOW) i--
        val first = points[i]
        val toGo = Geo.meters(last.lat, last.lon, d.lat, d.lon)
        val span = last.t - first.t
        if (span < MIN_SPAN) return LiveFeed.Eta(round(toGo / 1000, 2), null, null)
        val v = (Geo.meters(first.lat, first.lon, d.lat, d.lon) - toGo) / span
        return LiveFeed.Eta(
            round(toGo / 1000, 2), round(v * 3.6, 1),
            if (v > CLOSING) Math.round(toGo / v / 60).toInt() else null,
        )
    }

    /** The override for this rider's session now, if any. */
    fun of(all: Map<String, DestinationOverride>, rider: String, session: String, now: Double): DestinationOverride? =
        all[rider]?.takeIf { it.session == session && now - it.t < KEEP }

    /** Overrides with old ones dropped. */
    fun fresh(all: Map<String, DestinationOverride>, now: Double): Map<String, DestinationOverride> =
        all.filterValues { now - it.t < KEEP }

    /** Pick (or clear, null) a destination for a rider's session. */
    fun set(
        all: Map<String, DestinationOverride>, d: Destination?, rider: String, session: String, now: Double,
    ): Map<String, DestinationOverride> {
        val next = fresh(all, now).toMutableMap()
        if (d == null) next.remove(rider) else next[rider] = DestinationOverride(session, d, now)
        return next
    }

    /** A beach to pick, how far it is and whether it's the way they're going. */
    data class Choice(val beach: Beach, val meters: Double, val ahead: Boolean)

    /**
     * What the picker lists for a rider: beaches within [within] m of where they are, those ahead (within 90° of
     * their course over the last half minute) first, each part nearest first. Not moving: all by distance.
     */
    fun choices(t: LiveTrails.Trail, beaches: List<Beach>, within: Double = 30_000.0): List<Choice> =
        choices(t.points, beaches, within)

    /** The same from a rider's points (oldest first): the watch has only their last minute or so (OutRider.recent). */
    fun choices(points: List<OutRider.Pt>, beaches: List<Beach>, within: Double = 30_000.0): List<Choice> {
        val b = points.lastOrNull() ?: return emptyList()
        val a = points.lastOrNull { b.t - it.t >= 30 } ?: points.first()
        val course = if (Geo.meters(a.lat, a.lon, b.lat, b.lon) > 30) Geo.bearing(a.lat, a.lon, b.lat, b.lon) else null
        return beaches.mapNotNull { beach ->
            val m = Geo.meters(b.lat, b.lon, beach.lat, beach.lon)
            if (m > within) return@mapNotNull null
            val ahead = course?.let {
                Math.abs((Geo.bearing(b.lat, b.lon, beach.lat, beach.lon) - it + 540) % 360 - 180) <= 90
            } ?: true
            Choice(beach, m, ahead)
        }.sortedWith(compareBy<Choice> { !it.ahead }.thenBy { it.meters })
    }

    private fun round(x: Double, places: Int): Double {
        val m = 10.0.pow(places)
        return (x * m).roundToLong() / m
    }
}

/**
 * Show a phone's overrides: a rider with one for their session gets it as
 * destination and an ETA from their trail; the rest get their own back. Apply
 * after every take and when a pick changes.
 */
fun LiveTrails.applyPicks(overrides: Map<String, DestinationOverride>, now: Double): LiveTrails =
    copy(riders = riders.mapValues { (rider, t) ->
        val o = DestinationOverrides.of(overrides, rider, t.session, now)
        if (o != null) {
            t.copy(destination = o.to, eta = if (t.finished) null else DestinationOverrides.eta(t.points, o.to), picked = true)
        } else {
            t.copy(destination = t.ridersDestination, eta = t.ridersEta, picked = false)
        }
    })
