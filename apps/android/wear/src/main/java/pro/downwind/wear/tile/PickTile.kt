package pro.downwind.wear.tile

import android.content.Context
import androidx.wear.protolayout.LayoutElementBuilders
import androidx.wear.protolayout.ResourceBuilders
import androidx.wear.protolayout.TimelineBuilders
import androidx.wear.tiles.RequestBuilders
import androidx.wear.tiles.TileBuilders
import androidx.wear.tiles.TileService
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.guava.future
import pro.downwind.wear.Pages
import pro.downwind.wear.complication.PickData
import pro.downwind.wear.feed.Daylight
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Pick
import pro.downwind.wear.feed.argbOrGrey
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import java.time.Duration
import java.time.Instant

/**
 * Today's pick as a tile: the spot, its window, the peak with degrees and
 * class, and the other spot's line. Blank after HST midnight until the
 * next day's pick arrives. Tap opens the app.
 */
class PickTile : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onTileRequest(requestParams: RequestBuilders.TileRequest): ListenableFuture<TileBuilders.Tile> =
        scope.future { tile(this@PickTile, FeedCache.recentSummary()?.pick, Instant.now()) }

    override fun onTileResourcesRequest(
        requestParams: RequestBuilders.ResourcesRequest,
    ): ListenableFuture<ResourceBuilders.Resources> =
        scope.future { ResourceBuilders.Resources.Builder().setVersion(RES_VERSION).build() }

    override fun onDestroy() {
        super.onDestroy()
        scope.cancel()
    }

    private fun tile(context: Context, pick: Pick?, now: Instant): TileBuilders.Tile {
        val midnight = now.atZone(FeedTime.hawaii).toLocalDate().plusDays(1).atStartOfDay(FeedTime.hawaii).toInstant()
        val today = pick?.takeIf { it.isToday(now) }
        val timeline = TimelineBuilders.Timeline.Builder()
            .addTimelineEntry(entry(context, today, null, midnight))
            .addTimelineEntry(entry(context, null, midnight, null))
            .build()
        return TileBuilders.Tile.Builder()
            .setResourcesVersion(RES_VERSION)
            .setTileTimeline(timeline)
            .setFreshnessIntervalMillis(Daylight.wait(now, Duration.ofMinutes(30)).toMillis())
            .build()
    }

    private fun entry(context: Context, pick: Pick?, from: Instant?, to: Instant?): TimelineBuilders.TimelineEntry {
        val validity = TimelineBuilders.TimeInterval.Builder()
            .setStartMillis(from?.toEpochMilli() ?: 0L)
            .setEndMillis(to?.toEpochMilli() ?: Long.MAX_VALUE)
        return TimelineBuilders.TimelineEntry.Builder()
            .setValidity(validity.build())
            .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(root(context, pick)).build())
            .build()
    }

    private fun root(context: Context, pick: Pick?): LayoutElementBuilders.LayoutElement {
        val t = WindTiles
        val col = LayoutElementBuilders.Column.Builder()
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
        col.addContent(t.text("TODAY'S PICK", 12f, GREY, bold = true))
        val w = pick?.window
        val label = pick?.label
        if (pick != null && w != null && label != null) {
            col.addContent(t.text(label, 28f, pick.peakClass.argbOrGrey(), bold = true))
            col.addContent(t.text("${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}", 18f, WHITE, bold = true))
            val peak = listOfNotNull("~${kn(w.peak)} ${windUnit()}", pick.peakDir?.let { "$it°" }, pick.peakClass?.label)
            col.addContent(t.text(peak.joinToString(" "), 14f, WHITE))
        } else {
            val none = when {
                pick == null -> "No forecast for today yet"
                pick.dark -> "Dark, see you tomorrow"
                else -> "Nothing looks rideable today"
            }
            col.addContent(t.text(none, 15f, WHITE))
        }
        pick?.others?.forEach {
            col.addContent(t.spacer())
            col.addContent(t.text(PickData.otherLine(it), 12f, GREY))
        }
        pick?.let { col.addContent(t.text("as of ${FeedTime.clock(it.stamp)}", 11f, GREY)) }
        return t.openApp(context, col.build(), Pages.PICK)
    }
}
