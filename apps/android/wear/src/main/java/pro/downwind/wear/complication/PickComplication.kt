package pro.downwind.wear.complication

import android.app.PendingIntent
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationText
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.LongTextComplicationData
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.RangedValueComplicationData
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationDataTimeline
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import androidx.wear.watchface.complications.datasource.SuspendingTimelineComplicationDataSourceService
import androidx.wear.watchface.complications.datasource.TimeInterval
import androidx.wear.watchface.complications.datasource.TimelineEntry
import pro.downwind.wear.Pages
import pro.downwind.wear.feed.Daylight
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Pick
import pro.downwind.wear.feed.PickOption
import pro.downwind.wear.feed.RideWindow
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.WindClass
import pro.downwind.wear.feed.Units
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import java.time.Duration
import java.time.Instant

// "Today's pick": where and when the forecast looks best today, in the
// ranged value (peak kn on the ring), short text and long text types.
// Yesterday's pick shows nothing: the timeline blanks it at HST midnight.

class PickComplication : SuspendingTimelineComplicationDataSourceService() {
    override suspend fun onComplicationRequest(request: ComplicationRequest): ComplicationDataTimeline? {
        val now = Instant.now()
        val pick = FeedCache.recentSummary(fetch = Daylight.on(now))?.pick
        val today = pick?.takeIf { it.isToday(now) }
        val tap = Pages.tap(this, Pages.PICK)
        val default = PickData.data(today, request.complicationType, tap) ?: return null
        val midnight = now.atZone(FeedTime.hawaii).toLocalDate().plusDays(1).atStartOfDay(FeedTime.hawaii).toInstant()
        val blank = PickData.data(null, request.complicationType, tap) ?: return ComplicationDataTimeline(default, emptyList())
        val entries = if (today != null) {
            listOf(TimelineEntry(TimeInterval(midnight, midnight.plus(Duration.ofDays(1))), blank))
        } else {
            emptyList()
        }
        return ComplicationDataTimeline(default, entries)
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? {
        val stamp = Instant.now().atZone(FeedTime.hawaii)
        fun at(h: Int) = stamp.withHour(h).withMinute(0).withSecond(0).toOffsetDateTime().toString()
        val sample = Pick(
            stamp = stamp.toOffsetDateTime().toString(), spot = Spot.MALIKO, label = "Maliko",
            window = RideWindow(at(8), at(16), 20.6, at(12)), peakDir = 81, peakClass = WindClass.GOOD,
            others = listOf(PickOption(Spot.KIHEI, "Kīhei", RideWindow(at(12), at(17), 13.0, at(17)), 356, WindClass.GOOD)),
        )
        return PickData.data(sample, type)
    }
}

object PickData {
    /** "08–16" */
    fun hours(w: RideWindow): String = "${FeedTime.clock(w.from).take(2)}–${FeedTime.clock(w.to).take(2)}"

    fun otherLine(o: PickOption): String =
        o.window?.let { "${o.label} ${FeedTime.clock(it.from)}–${FeedTime.clock(it.to)} ~${kn(it.peak)} ${windUnit()}" } ?: "${o.label}: not rideable"

    /** For today's pick, or null for none (no forecast yet, or it's yesterday's). */
    fun data(pick: Pick?, type: ComplicationType, tap: PendingIntent? = null): ComplicationData? {
        val w = pick?.window
        val spot = pick?.spot
        val label = pick?.label
        val none = when {
            pick == null -> "No pick today"
            pick.dark -> "Dark"
            else -> "Nothing rideable"
        }
        val desc = plain(
            if (w != null && label != null) "Today's pick: $label ${FeedTime.clock(w.from)} to ${FeedTime.clock(w.to)}, about ${kn(w.peak)} ${Units.current.windLabel}"
            else "Today's pick: ${none.lowercase()}",
        )
        val deg = pick?.peakDir?.let { " $it°" } ?: ""
        return when (type) {
            ComplicationType.RANGED_VALUE -> RangedValueComplicationData.Builder(
                (w?.peak?.toFloat() ?: 0f).coerceIn(0f, Complications.MAX_KN), 0f, Complications.MAX_KN, desc,
            ).setText(plain(if (w != null && spot != null) spot.short else "–"))
                .setTitle(plain(w?.let { hours(it) } ?: "PICK"))
                .setTapAction(tap)
                .build()

            ComplicationType.SHORT_TEXT -> ShortTextComplicationData.Builder(
                plain(if (w != null && spot != null) spot.short else "–"), desc,
            ).setTitle(plain(w?.let { hours(it) } ?: "PICK")).setTapAction(tap).build()

            ComplicationType.LONG_TEXT -> {
                val text = if (w != null && label != null) {
                    "Pick: $label ${hours(w)} ~${kn(w.peak)} ${windUnit()}$deg ${pick?.peakClass?.label ?: ""}".trim()
                } else {
                    "Pick: $none"
                }
                LongTextComplicationData.Builder(plain(text), desc)
                    .setTapAction(tap)
                    .apply { pick?.others?.firstOrNull()?.let { setTitle(plain(otherLine(it))) } }
                    .build()
            }

            else -> null
        }
    }

    private fun plain(s: String): ComplicationText = PlainComplicationText.Builder(s).build()
}
