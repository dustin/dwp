package pro.downwind.wear.tile

import android.content.Context
import androidx.wear.protolayout.ActionBuilders
import androidx.wear.protolayout.ColorBuilders.argb
import androidx.wear.protolayout.DimensionBuilders.dp
import androidx.wear.protolayout.DimensionBuilders.expand
import androidx.wear.protolayout.DimensionBuilders.sp
import androidx.wear.protolayout.LayoutElementBuilders
import androidx.wear.protolayout.ModifiersBuilders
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
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.Daylight
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.Freshness
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.feed.WindClass
import pro.downwind.wear.feed.argbOrGrey
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import pro.downwind.wear.ui.MainActivity
import java.time.Duration
import java.time.Instant

// A tile per spot: speed, direction in degrees and compass, class, gust,
// run rating, and the reading's age. Tap opens the app.

internal const val RES_VERSION = "1"
internal const val WHITE = 0xFFFFFFFF.toInt()
internal const val GREY = 0xFFAAAAAA.toInt()

abstract class WindTile(private val spot: Spot) : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onTileRequest(requestParams: RequestBuilders.TileRequest): ListenableFuture<TileBuilders.Tile> =
        scope.future { WindTiles.tile(this@WindTile, spot, FeedCache.recent(spot), Instant.now()) }

    override fun onTileResourcesRequest(
        requestParams: RequestBuilders.ResourcesRequest,
    ): ListenableFuture<ResourceBuilders.Resources> =
        scope.future { ResourceBuilders.Resources.Builder().setVersion(RES_VERSION).build() }

    override fun onDestroy() {
        super.onDestroy()
        scope.cancel()
    }
}

class KiheiTile : WindTile(Spot.KIHEI)

class MalikoTile : WindTile(Spot.MALIKO)

object WindTiles {
    /**
     * An entry for every 5 minutes of the next hour, so the age counts up and
     * the reading dims at 15 minutes and goes at an hour even if the next
     * request is late. The system asks again after 15 minutes.
     */
    fun tile(context: Context, spot: Spot, feed: SpotFeed?, now: Instant): TileBuilders.Tile {
        val timeline = TimelineBuilders.Timeline.Builder()
        for (k in 0..12) {
            val start = now.plus(Duration.ofMinutes(5L * k))
            val validity = TimelineBuilders.TimeInterval.Builder().setStartMillis(start.toEpochMilli())
            validity.setEndMillis(if (k < 12) start.plus(Duration.ofMinutes(5)).toEpochMilli() else Long.MAX_VALUE)
            timeline.addTimelineEntry(
                TimelineBuilders.TimelineEntry.Builder()
                    .setValidity(validity.build())
                    .setLayout(
                        LayoutElementBuilders.Layout.Builder()
                            .setRoot(root(context, spot, feed, start))
                            .build(),
                    )
                    .build(),
            )
        }
        return TileBuilders.Tile.Builder()
            .setResourcesVersion(RES_VERSION)
            .setTileTimeline(timeline.build())
            .setFreshnessIntervalMillis(Daylight.wait(now, Duration.ofMinutes(15)).toMillis())
            .build()
    }

    private fun root(context: Context, spot: Spot, feed: SpotFeed?, now: Instant): LayoutElementBuilders.LayoutElement {
        val col = LayoutElementBuilders.Column.Builder()
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
        val lead = feed?.lead
        val fresh = Freshness.of(lead?.stamp, now)
        col.addContent(text(feed?.label ?: spot.label, 14f, GREY))
        when {
            feed == null -> col.addContent(text("Can't reach the feed", 14f, WHITE))
            lead == null || fresh == Freshness.GONE -> {
                col.addContent(text("No reading in the last hour", 14f, WHITE))
                lead?.let { col.addContent(text(Freshness.agoAndClock(it.stamp, now), 12f, WindClass.HARD.argb)) }
            }
            else -> {
                val stale = fresh == Freshness.STALE
                val color = if (stale) GREY else lead.windClass.argbOrGrey()
                col.addContent(text("${kn(lead.avg)} ${windUnit()}", 40f, color, bold = true))
                lead.dir?.let { d ->
                    col.addContent(text("${Compass.downwindArrow(d)} $d° ${Compass.name(d)}", 18f, if (stale) GREY else WHITE))
                }
                val detail = listOfNotNull(lead.windClass?.label, lead.gust?.let { "gust ${kn(it)}" })
                if (detail.isNotEmpty()) col.addContent(text(detail.joinToString(" · "), 13f, GREY))
                feed.rating?.takeIf { Freshness.of(it.stamp, now) != Freshness.GONE }?.let { r ->
                    val line = if (r.dark) "Dark: no run rating" else "Run ${r.score}/10${if (r.best) " · best bet" else ""}"
                    col.addContent(text(line, 13f, WHITE, bold = true))
                }
                col.addContent(spacer())
                val age = (if (stale) "Old: " else "") + Freshness.agoAndClock(lead.stamp, now)
                col.addContent(text(age, 12f, if (stale) WindClass.HARD.argb else WindClass.GOOD.argb))
            }
        }
        return openApp(context, col.build(), spot.file)
    }

    /** The content, filling the tile, opening the app on a tap. */
    fun openApp(context: Context, content: LayoutElementBuilders.LayoutElement, page: String): LayoutElementBuilders.LayoutElement =
        LayoutElementBuilders.Box.Builder()
            .setWidth(expand())
            .setHeight(expand())
            .setModifiers(
                ModifiersBuilders.Modifiers.Builder()
                    .setClickable(
                        ModifiersBuilders.Clickable.Builder()
                            .setId("open")
                            .setOnClick(
                                ActionBuilders.LaunchAction.Builder()
                                    .setAndroidActivity(
                                        ActionBuilders.AndroidActivity.Builder()
                                            .setPackageName(context.packageName)
                                            .setClassName(MainActivity::class.java.name)
                                            .addKeyToExtraMapping(
                                                Pages.EXTRA,
                                                ActionBuilders.AndroidStringExtra.Builder().setValue(page).build(),
                                            )
                                            .build(),
                                    )
                                    .build(),
                            )
                            .build(),
                    )
                    .build(),
            )
            .addContent(content)
            .build()

    fun spacer() = LayoutElementBuilders.Spacer.Builder().setHeight(dp(4f)).build()

    fun text(s: String, size: Float, color: Int, bold: Boolean = false) =
        LayoutElementBuilders.Text.Builder()
            .setText(s)
            .setMaxLines(2)
            .setFontStyle(
                LayoutElementBuilders.FontStyle.Builder()
                    .setSize(sp(size))
                    .setColor(argb(color))
                    .setWeight(
                        if (bold) LayoutElementBuilders.FONT_WEIGHT_BOLD else LayoutElementBuilders.FONT_WEIGHT_NORMAL,
                    )
                    .build(),
            )
            .build()
}
