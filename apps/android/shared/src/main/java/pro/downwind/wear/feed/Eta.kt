package pro.downwind.wear.feed

/**
 * Arrival at the destination, worked out on the device (no signal needed) the
 * same way dwp-api's eta() does for followers (live/app_live.py): straight-line
 * distance to go, and how fast that shrank over the last [WINDOW] seconds; no
 * minutes unless they're closing faster than about 1 km/h.
 */
data class Eta(val name: String, val meters: Double, val kmh: Double?, val minutes: Int?) {
    companion object {
        const val WINDOW = 30.0

        fun of(fixes: List<Fix>, dest: Destination?): Eta? {
            if (dest == null) return null
            val last = fixes.lastOrNull() ?: return null
            val toGo = RunStats.meters(last.lat, last.lon, dest.lat, dest.lon)
            // The oldest fix in the window, from the end (a run has thousands).
            var i = fixes.size - 1
            while (i > 0 && fixes[i - 1].t >= last.t - WINDOW) i--
            val first = fixes[i]
            val dt = last.t - first.t
            if (dt < 15) return Eta(dest.name, toGo, null, null)
            val closing = (RunStats.meters(first.lat, first.lon, dest.lat, dest.lon) - toGo) / dt
            val minutes = if (closing > 0.3) Math.round(toGo / closing / 60).toInt() else null
            return Eta(dest.name, toGo, closing * 3.6, minutes)
        }
    }
}
