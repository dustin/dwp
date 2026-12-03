package pro.downwind.wear.feed

import java.time.Duration
import java.time.Instant
import java.time.LocalTime

/**
 * Background reloads (complications, tile refresh intervals) run only from
 * 05:30 to 19:30 HST, as on the Apple Watch; overnight they wait for 05:30.
 * Opening the app or a tile always fetches.
 */
object Daylight {
    private val start: LocalTime = LocalTime.of(5, 30)
    private val end: LocalTime = LocalTime.of(19, 30)

    fun on(now: Instant): Boolean {
        val t = now.atZone(FeedTime.hawaii).toLocalTime()
        return !t.isBefore(start) && !t.isAfter(end)
    }

    /** The next 05:30 HST after now. */
    fun nextStart(now: Instant): Instant {
        val z = now.atZone(FeedTime.hawaii)
        val today = z.toLocalDate().atTime(start).atZone(FeedTime.hawaii).toInstant()
        return if (today.isAfter(now)) today else today.atZone(FeedTime.hawaii).plusDays(1).toInstant()
    }

    /** How long a background refresh should wait: `every` in daylight, else until 05:30. */
    fun wait(now: Instant, every: Duration): Duration =
        if (on(now)) every else Duration.between(now, nextStart(now))
}
