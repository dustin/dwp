package pro.downwind.wear.feed

import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/**
 * Riders nearby during a run (mockup "Nearby riders during a run", Dustin
 * 2026-12-05): the radar page and the Near field. Turned by the watch's
 * compass, so a rider on the right of the screen is to your right as you
 * look. Everyone live nearby counts, guests too. Mirrors
 * apps/apple/DwpFeed/Sources/DwpFeed/Radar.swift.
 */
object Radar {
    /** Ring distances to pick from (meters): the outer ring is the smallest that holds the nearest three. */
    val RINGS = listOf(250.0, 500.0, 1000.0, 2000.0, 5000.0, 10_000.0)
    /** Older than this: dim; than HOLLOW_AFTER: hollow with its age; than GONE_AFTER: not shown. */
    const val DIM_AFTER = 60.0
    const val HOLLOW_AFTER = 120.0
    const val GONE_AFTER = 15 * 60.0

    /** Who goes on the radar and in the Near field: live, fresh enough, with a known distance; nearest first. */
    fun riders(rows: List<OutRow>): List<OutRow> =
        rows.filter { it.meters != null && !it.ended && it.age <= GONE_AFTER }.sortedBy { it.meters }

    /** The outer ring for these riders (meters). */
    fun outer(rows: List<OutRow>): Double {
        val far = rows.mapNotNull { it.meters }.sorted().take(3).lastOrNull() ?: return RINGS[1]
        return RINGS.firstOrNull { it >= far } ?: RINGS.last()
    }

    /** Moving faster than this (m/s, about 6 km/h) up is the way you're going; slower than STOP_AT, the compass again. */
    const val MOVE_AT = 1.7
    const val STOP_AT = 1.1

    /** Which way is up: the GPS course while moving, else the compass; `moving` is the last answer's, so it doesn't flicker. */
    fun up(speed: Double?, course: Double?, compass: Double?, moving: Boolean): Pair<Double?, Boolean> {
        val s = speed ?: 0.0
        val now = course != null && (if (moving) s >= STOP_AT else s >= MOVE_AT)
        return (if (now) course else compass) to now
    }

    /** Degrees to turn something at `bearing` on a screen facing `heading`: 0 up, 90 right. North-up without a compass. */
    fun turn(bearing: Double, heading: Double?): Double {
        val d = (bearing - (heading ?: 0.0)) % 360
        return if (d < 0) d + 360 else d
    }

    /** Where a rider sits on a radar of radius 1 centered on (0, 0), y down; `edge`: past the outer ring, drawn on it. */
    data class Dot(val x: Double, val y: Double, val edge: Boolean)

    fun dot(meters: Double, bearing: Double, heading: Double?, outer: Double): Dot {
        val a = Math.toRadians(turn(bearing, heading))
        val r = min(1.0, meters / outer)
        return Dot(r * sin(a), -r * cos(a), meters > outer)
    }

    /** "250 m", "1 km" for a ring's label. */
    fun label(m: Double): String = if (m < 1000) "${m.toInt()} m" else "${(m / 1000).toInt()} km"
}

/**
 * A pin dropped this run (the stem button) where the track was then, for the
 * radar and the Last pin field (dwp #216). [n] counts pins from 1; [meters]
 * and [bearing] are from the last fix.
 */
data class DroppedPin(
    val n: Int,
    val t: Double,
    val lat: Double,
    val lon: Double,
    val meters: Double? = null,
    val bearing: Double? = null,
) {
    companion object {
        /** Pins over this far (seconds) from any fix aren't placed. */
        const val WITHIN = 60.0

        /**
         * The pressed pins (not escort messages, which have names) at the fix
         * nearest each in time, as the GPX places them. [fixes] in time order.
         */
        fun placed(pins: List<Pin>, fixes: List<Fix>): List<DroppedPin> {
            val here = fixes.lastOrNull() ?: return emptyList()
            val out = ArrayList<DroppedPin>()
            for (p in pins) {
                if (p.name != null) continue
                var lo = 0
                var hi = fixes.size
                while (lo < hi) {
                    val mid = (lo + hi) / 2
                    if (fixes[mid].t < p.t) lo = mid + 1 else hi = mid
                }
                val f = listOf(lo - 1, lo).filter { it in fixes.indices }.map { fixes[it] }
                    .minBy { kotlin.math.abs(it.t - p.t) }
                if (kotlin.math.abs(f.t - p.t) > WITHIN) continue
                out += DroppedPin(out.size + 1, p.t, f.lat, f.lon,
                    Geo.meters(here.lat, here.lon, f.lat, f.lon), Geo.bearing(here.lat, here.lon, f.lat, f.lon))
            }
            return out
        }
    }
}
