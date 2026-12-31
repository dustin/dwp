package pro.downwind.wear.complication

import android.app.PendingIntent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.drawable.Icon
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationText
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.CountUpTimeReference
import androidx.wear.watchface.complications.data.LongTextComplicationData
import androidx.wear.watchface.complications.data.MonochromaticImage
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.RangedValueComplicationData
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.data.TimeDifferenceComplicationText
import androidx.wear.watchface.complications.data.TimeDifferenceStyle
import androidx.wear.watchface.complications.datasource.ComplicationDataTimeline
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import androidx.wear.watchface.complications.datasource.SuspendingTimelineComplicationDataSourceService
import androidx.wear.watchface.complications.datasource.TimeInterval
import androidx.wear.watchface.complications.datasource.TimelineEntry
import pro.downwind.wear.Pages
import pro.downwind.wear.Runs
import pro.downwind.wear.record.RunUploads
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.Daylight
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Freshness
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Station
import pro.downwind.wear.feed.WindClass
import pro.downwind.wear.feed.Units
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.knGust
import java.time.Duration
import java.time.Instant
import java.util.concurrent.TimeUnit

// Complications per spot (Kīhei, Maliko), in the shapes watch faces offer:
// ranged value (speed on a 0–35 kn ring), short text and long text. Every
// one shows the direction in degrees. Readings 15–60 min old are marked
// with "~" (short) or "Old:" (long); older ones show "–". The timeline
// switches between those on its own, so it stays honest between updates.

abstract class WindComplication(private val spot: Spot) : SuspendingTimelineComplicationDataSourceService() {
    override suspend fun onComplicationRequest(request: ComplicationRequest): ComplicationDataTimeline? {
        val now = Instant.now()
        // Overnight, no fetch: only what the app or a tile last got.
        val lead = FeedCache.recent(spot, fetch = Daylight.on(now))?.lead
        // Daytime updates also send any run events still waiting, without
        // holding up the complication.
        if (Daylight.on(now)) {
            Runs.get(this).kick()
            RunUploads.kick() // a recorded run still on its way
        }
        return Complications.timeline(spot, lead, request.complicationType, now, Pages.tap(this, spot.file))
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? {
        val sample = Station(
            site = spot.file, label = spot.label, stamp = Instant.now().atZone(FeedTime.hawaii).toOffsetDateTime().toString(),
            avg = 17.0, gust = 23.0, dir = 345, windClass = WindClass.MAGIC,
        )
        return Complications.data(spot, sample, type, Freshness.LIVE, preview = true)
    }
}

class KiheiComplication : WindComplication(Spot.KIHEI)

class MalikoComplication : WindComplication(Spot.MALIKO)

object Complications {
    const val MAX_KN = 35f

    fun timeline(spot: Spot, lead: Station?, type: ComplicationType, now: Instant, tap: PendingIntent? = null): ComplicationDataTimeline? {
        val t = FeedTime.instant(lead?.stamp)
        if (lead == null || t == null) return ComplicationDataTimeline(data(spot, null, type, Freshness.GONE, tap = tap) ?: return null, emptyList())
        val staleAt = t.plus(Freshness.LIVE_FOR)
        val goneAt = t.plus(Freshness.STALE_FOR)
        val bands = listOf(
            Triple(Instant.EPOCH, staleAt, Freshness.LIVE),
            Triple(staleAt, goneAt, Freshness.STALE),
            Triple(goneAt, goneAt.plus(Duration.ofDays(1)), Freshness.GONE),
        )
        val current = Freshness.of(lead.stamp, now)
        val default = data(spot, lead, type, current, tap = tap) ?: return null
        val entries = bands.filter { it.first > now }.mapNotNull { (start, end, fresh) ->
            data(spot, lead, type, fresh, tap = tap)?.let { TimelineEntry(TimeInterval(start, end), it) }
        }
        return ComplicationDataTimeline(default, entries)
    }

    fun data(spot: Spot, lead: Station?, type: ComplicationType, fresh: Freshness, preview: Boolean = false, tap: PendingIntent? = null): ComplicationData? {
        val s = lead?.takeIf { fresh != Freshness.GONE }
        val stale = fresh == Freshness.STALE
        val speed = s?.let { (if (stale) "~" else "") + kn(it.avg) } ?: "–"
        // The spot's name only in the picker's preview, so the face keeps room.
        val deg = (if (preview) "${spot.short} " else "") + (s?.dir?.let { "$it°" } ?: "kn")
        val desc = plain(
            if (s == null) "${spot.label}: no recent wind reading"
            else "${spot.label} ${kn(s.avg)} ${Units.current.windLabel}${s.gust?.let { " gusting ${kn(it)}" } ?: ""}${s.dir?.let { " from $it degrees" } ?: ""}${if (stale) ", old reading" else ""}",
        )
        val arrow = s?.dir?.let { MonochromaticImage.Builder(arrowIcon(it)).build() }
        return when (type) {
            ComplicationType.RANGED_VALUE -> RangedValueComplicationData.Builder(
                (s?.avg?.toFloat() ?: 0f).coerceIn(0f, MAX_KN), 0f, MAX_KN, desc,
            ).setText(plain(speed)).setTitle(plain(deg)).setTapAction(tap).apply { arrow?.let { setMonochromaticImage(it) } }.build()

            ComplicationType.SHORT_TEXT -> ShortTextComplicationData.Builder(plain(speed), desc)
                .setTitle(plain(deg)).setTapAction(tap).apply { arrow?.let { setMonochromaticImage(it) } }.build()

            ComplicationType.LONG_TEXT -> {
                val text = if (s == null) {
                    "${spot.label} –"
                } else {
                    val dir = s.dir?.let { " $it° ${Compass.name(it)}" } ?: ""
                    "${if (stale) "Old: " else ""}${spot.label} ${knGust(s.avg, s.gust)}$dir ${s.windClass?.label ?: ""}".trim()
                }
                LongTextComplicationData.Builder(plain(text), desc)
                    .setTapAction(tap)
                    .apply { s?.let { setTitle(ageText(it)) } }
                    .apply { arrow?.let { setMonochromaticImage(it) } }
                    .build()
            }

            else -> null
        }
    }

    private fun plain(s: String): ComplicationText = PlainComplicationText.Builder(s).build()

    /** "11:38 · 4m", the reading's HST time and an age that counts up on its own. */
    private fun ageText(s: Station): ComplicationText {
        val t = FeedTime.instant(s.stamp) ?: return plain("")
        return TimeDifferenceComplicationText.Builder(TimeDifferenceStyle.SHORT_SINGLE_UNIT, CountUpTimeReference(t))
            .setMinimumTimeUnit(TimeUnit.MINUTES)
            .setText("${FeedTime.clock(s.stamp)} · ^1")
            .build()
    }

    /** An arrow pointing downwind (from + 180°), white on clear; the watch face tints it. */
    private fun arrowIcon(from: Int): Icon {
        val n = 48
        val bmp = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.rotate((from + 180).toFloat(), n / 2f, n / 2f)
        val w = n * 0.5f
        val h = n * 0.9f
        val x = (n - w) / 2
        val y = (n - h) / 2
        val p = Path().apply {
            moveTo(x + w / 2, y)
            lineTo(x + w, y + h * 0.45f)
            lineTo(x + w * 0.62f, y + h * 0.45f)
            lineTo(x + w * 0.62f, y + h)
            lineTo(x + w * 0.38f, y + h)
            lineTo(x + w * 0.38f, y + h * 0.45f)
            lineTo(x, y + h * 0.45f)
            close()
        }
        c.drawPath(p, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        return Icon.createWithBitmap(bmp)
    }
}
