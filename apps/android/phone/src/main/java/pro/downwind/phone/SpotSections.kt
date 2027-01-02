package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.layout.layout
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.material3.TextButton
import androidx.compose.material3.AlertDialog
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.heightIn
import pro.downwind.wear.feed.BuoysFeed
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Forecast
import pro.downwind.wear.feed.ForecastDay
import pro.downwind.wear.feed.ForecastHour
import pro.downwind.wear.feed.Freshness
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.feed.Station
import pro.downwind.wear.feed.SurfAlert
import pro.downwind.wear.feed.SwellForecast
import pro.downwind.wear.feed.TideInfo
import pro.downwind.wear.feed.Water
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import pro.downwind.wear.feed.one
import pro.downwind.wear.feed.oneAbs
import java.time.Duration
import java.time.Instant
import kotlin.math.roundToInt
import androidx.compose.foundation.Canvas
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import pro.downwind.wear.feed.Units

// A spot's page: the run rating, the top and bottom stations side by side, Wailea water,
// tide, swell and forecast. Every number shows its age. Mirrors
// apps/apple/Shared/SpotViews.swift by way of the Wear OS app's SpotPage.kt
// (keep the three in step), laid out for a phone.

private val Small = 14.sp
private val Tiny = 12.sp
private val Body = 16.sp
private val Head = 20.sp

@Composable
private fun T(
    text: String,
    size: TextUnit = Body,
    color: Color = Color.White,
    bold: Boolean = false,
    modifier: Modifier = Modifier,
    align: TextAlign? = null,
) = Text(
    text,
    modifier = modifier,
    fontSize = size,
    color = color,
    fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
    textAlign = align ?: TextAlign.Start,
)

@Composable
private fun Heading(text: String) = T(text, Head, bold = true)

@Composable
private fun Divider() = Box(
    Modifier.fillMaxWidth().padding(vertical = 2.dp).height(1.dp).background(Secondary.copy(alpha = 0.3f)),
)

@Composable
private fun Section(content: @Composable () -> Unit) = Column(
    Modifier.fillMaxWidth(),
    horizontalAlignment = Alignment.Start,
    verticalArrangement = Arrangement.spacedBy(2.dp),
) { content() }

/**
 * Updating or can't: a small spinner or warning sign for the top bar. Always
 * the same size, so neither the page nor the record button beside it moves
 * when a refresh starts or ends.
 */
@Composable
fun StatusBadge(status: FetchStatus) {
    Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
        when {
            status.loading -> CircularProgressIndicator(Modifier.size(16.dp), color = Secondary, strokeWidth = 2.dp)
            status.failedAt != null -> T("⚠", Small, OldColor)
        }
    }
}

/** Surf alerts in force, one line each: red for a warning, orange for an advisory. Tap one for the original NWS text. */
@Composable
fun AlertLines(alerts: List<SurfAlert>, now: Instant) {
    if (alerts.isEmpty()) return
    var shown by remember { mutableStateOf<SurfAlert?>(null) }
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        alerts.forEach { a ->
            val color = if (a.warning == true) BadColor else Color(0xFFF59E0B)
            T(a.line(now) + (if (a.details() == null) "" else " ›"), Small, color, bold = true,
                modifier = if (a.details() == null) Modifier else Modifier.clickable { shown = a })
        }
    }
    shown?.let { a -> AlertDialogFor(a, now) { shown = null } }
}

/** The original NWS text of a surf alert, scrolling. */
@Composable
private fun AlertDialogFor(a: SurfAlert, now: Instant, onDismiss: () -> Unit) {
    val uri = LocalUriHandler.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("⚠ ${a.event}", color = if (a.warning == true) BadColor else Color(0xFFF59E0B), fontWeight = FontWeight.Bold) },
        text = {
            Column(Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(a.line(now).removePrefix("⚠ ${a.event} · ") + "\n" + a.issued(), fontSize = 13.sp, color = Secondary)
                (a.details() ?: "").split("\n\n").forEach { Text(it, fontSize = 15.sp) }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
        dismissButton = { a.url?.let { u -> TextButton(onClick = { uri.openUri(u) }) { Text("NWS Honolulu") } } },
    )
}

/** A spot's sections as list items, under the pick card and the spot picker. */
fun LazyListScope.spotItems(
    spot: Spot, feed: SpotFeed?, now: Instant, status: FetchStatus,
    buoys: BuoysFeed? = null, openConditions: (String) -> Unit = {}, openBuoy: (String) -> Unit = {},
) {
    if (feed == null) {
        item { Heading(spot.label) }
        item { CircularProgressIndicator(Modifier.size(28.dp)) }
        return
    }
    // Off screen for a while: dim until the refresh lands.
    val dim = if (status.behind && status.loading) 0.4f else 1f
    val alerts = feed.alerts(now)
    if (alerts.isNotEmpty()) item { AlertLines(alerts, now) }
    feed.swell?.headsUp(now)?.let { item { SwellHeadsUpLine(feed.swell, now) } }
    // The run prediction first, then the wind at both ends side by side;
    // the picker above already names the spot.
    item { Box(Modifier.alpha(dim)) { RatingCard(feed, now) } }
    item { Box(Modifier.alpha(dim)) { WindPair(feed.stations, now) } }
    // Wailea water right under the wind.
    feed.water?.let { w -> item { Divider() }; item { WaterSection(w, now) } }
    // Cams, wind history and tides (dwp #109): "cams", "wind" or "tides".
    item { ConditionsLinks(spot, openConditions) }
    item { Divider() }
    item { RunCard(spot, feed.counts, feed.forecast?.window?.let { FeedTime.clock(it.from) }, now) }
    feed.tide?.let { t -> item { Divider() }; item { TideSection(t, now) } }
    feed.buoys?.takeIf { it.isNotEmpty() }?.let { b -> item { Divider() }; item { SwellSection(b, buoys, now, openBuoy) } }
    feed.swell?.let { sw -> item { Divider() }; item { SwellForecastSection(sw, now) } }
    feed.forecast?.let { f -> item { Divider() }; forecastItems(f, now) }
    item { WhereLink { openConditions("replay") } }
}

// Now

/** The run prediction as a card: the score, ten bars filled to it, "best bet". Nothing once it's over an hour old. */
@Composable
fun RatingCard(feed: SpotFeed, now: Instant) {
    val r = feed.rating?.takeIf { Freshness.of(it.stamp, now) != Freshness.GONE } ?: return
    val color = when {
        r.dark -> Secondary
        r.score >= 7 -> LiveColor
        r.score >= 4 -> OldColor
        else -> BadColor
    }
    Column(
        Modifier.fillMaxWidth().background(color.copy(alpha = 0.18f), RoundedCornerShape(12.dp)).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (r.dark) {
            T("Dark: no run rating", Head, bold = true)
        } else {
            Row(verticalAlignment = Alignment.Bottom) {
                T("${r.score}", 40.sp, bold = true)
                T("/10", Body, Secondary, modifier = Modifier.padding(bottom = 6.dp))
                if (r.best) T(" · best bet", Small, LiveColor, bold = true, modifier = Modifier.padding(bottom = 7.dp))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                repeat(10) { i ->
                    Box(
                        Modifier.weight(1f).height(6.dp)
                            .background(if (i < r.score) color else Secondary.copy(alpha = 0.25f), RoundedCornerShape(2.dp)),
                    )
                }
            }
        }
        T("Run prediction", Small, Secondary)
    }
}

/** The spot's stations side by side: the first is the top of the run, the next the bottom (Kīhei and Wailea, Hoʻokipa and Kanaha). */
@Composable
fun WindPair(stations: List<Station>, now: Instant) = Section {
    Heading("Wind")
    if (stations.isEmpty()) {
        T("No station reading", Small, Secondary)
    } else {
        Row(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            stations.take(2).forEachIndexed { i, s ->
                StationCard(if (stations.size > 1) (if (i == 0) "TOP" else "BOTTOM") else null, s, now, Modifier.weight(1f))
            }
        }
    }
}

/** One station: its speed, gust and lull, an arrow downwind, direction and class, and the last hour. */
@Composable
private fun StationCard(role: String?, s: Station, now: Instant, modifier: Modifier) {
    val fresh = Freshness.of(s.stamp, now)
    Column(
        modifier.background(Card, RoundedCornerShape(12.dp)).padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        role?.let { T(it, Tiny, Secondary) }
        T(s.label, Body, bold = true)
        AgeLabel(s.stamp, now)
        if (fresh == Freshness.GONE) {
            T("No reading in the last hour", Small, Secondary)
        } else {
            if (fresh == Freshness.STALE) T("Old reading", Tiny, OldColor, bold = true)
            Column(Modifier.alpha(if (fresh == Freshness.STALE) 0.5f else 1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.weight(1f), verticalAlignment = Alignment.Bottom) {
                        T(kn(s.avg), 40.sp, bold = true)
                        T(" ${windUnit()}", Small, Secondary, modifier = Modifier.padding(bottom = 6.dp))
                    }
                    WindDial(s.dir, classColor(s.windClass), Modifier.size(40.dp))
                }
                gustLine(s).takeIf { it.isNotEmpty() }?.let { T(it, Small) }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    s.dir?.let { T("$it° ${Compass.name(it)}", Small) }
                    ClassBadge(s.windClass)
                }
                Sparkline(s.trend, classColor(s.windClass), Modifier.fillMaxWidth().height(24.dp))
            }
        }
    }
}

private fun gustLine(s: Station): String =
    listOfNotNull(s.gust?.let { "gust ${kn(it)}" }, s.lull?.let { "lull ${kn(it)}" }).joinToString(" · ")

@Composable
fun AgeLabel(stamp: String, now: Instant) {
    val fresh = Freshness.of(stamp, now)
    T(Freshness.agoAndClock(stamp, now), Tiny, if (fresh == Freshness.LIVE) LiveColor else OldColor)
}

// Forecast

/** Today's hours as their own rows (so the list scales nicely), then the coming days. */
private fun LazyListScope.forecastItems(forecast: Forecast, now: Instant) {
    item {
        Section {
            Heading("Forecast")
            T("Today to sunset ${FeedTime.clock(forecast.sunset)}", Small, bold = true)
            if (forecast.hours.isEmpty()) T("Dark, or nothing left for today", Small, Secondary)
        }
    }
    val top = maxOf(25.0, forecast.hours.maxOfOrNull { it.avg } ?: 0.0)
    forecast.hours.forEach { h -> item { HourRow(h, top) } }
    item {
        Section {
            val w = forecast.window
            if (w != null) {
                val d = forecast.hours.firstOrNull { it.ts == w.peakAt }?.dir
                T("Rideable ${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}, peak ~${kn(w.peak)} ${windUnit()}${d?.let { " $it°" } ?: ""}", Small, bold = true)
            } else if (forecast.hours.isNotEmpty()) {
                T("Not rideable for the rest of today", Small)
            }
        }
    }
    val days = forecast.days
    if (!days.isNullOrEmpty()) {
        days.forEach { d -> item { DaySection(d, now) } }
    } else {
        forecast.afternoons.forEach { a ->
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    T("${FeedTime.weekday(a.day, now)}  ${kn(a.avg)} ${windUnit()} ${a.dir}° ", Small)
                    ClassBadge(a.windClass)
                }
            }
        }
    }
    item { T("Typically within ${kn(forecast.typicalError)} ${windUnit()} of the forecast", Tiny, Secondary) }
}

@Composable
private fun HourRow(h: ForecastHour, top: Double) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        T(FeedTime.clock(h.ts), Tiny, Secondary, modifier = Modifier.width(48.dp))
        Box(Modifier.weight(1f).height(14.dp)) {
            Box(
                Modifier
                    .fillMaxWidth((h.avg / top).toFloat().coerceIn(0.02f, 1f))
                    .height(14.dp)
                    .background(classColor(h.windClass).copy(alpha = 0.6f), RoundedCornerShape(2.dp)),
            )
        }
        T(kn(h.avg), Tiny, modifier = Modifier.width(28.dp), align = TextAlign.End)
        T("${h.dir}°", Tiny, Secondary, modifier = Modifier.width(44.dp), align = TextAlign.End)
    }
}

/** A coming day: its afternoon, a strip of each daylight hour's class, and the rideable window. */
@Composable
fun DaySection(day: ForecastDay, now: Instant) = Section {
    T(FeedTime.weekday(day.day, now), Small, bold = true, modifier = Modifier.padding(top = 4.dp))
    Row(verticalAlignment = Alignment.CenterVertically) {
        day.afternoon?.let { a ->
            T("${kn(a.avg)} ${windUnit()} ${a.dir}° ", Small)
            ClassBadge(a.windClass)
        }
    }
    ClassStrip(day.hours)
    val w = day.window
    if (w != null) {
        val d = day.hours.firstOrNull { it.ts == w.peakAt }?.dir
        T("${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}, peak ~${kn(w.peak)} ${windUnit()}${d?.let { " $it°" } ?: ""}", Tiny)
    } else {
        T("Not rideable", Tiny, Secondary)
    }
}

/** One cell per daylight hour in its class color, with the first hour's time and the last's under it. */
@Composable
fun ClassStrip(hours: List<ForecastHour>) {
    if (hours.isEmpty()) return
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(1.dp)) {
            hours.forEach { h ->
                Box(
                    Modifier.weight(1f).height(8.dp)
                        .background(classColor(h.windClass).copy(alpha = if (h.windClass?.rideable == true) 1f else 0.45f)),
                )
            }
        }
        // First and last hour at the ends, noon under its own cell (unless
        // it's within two cells of an end).
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            Row(Modifier.fillMaxWidth()) {
                T(FeedTime.clock(hours.first().ts), 9.sp, Secondary, modifier = Modifier.weight(1f), align = TextAlign.Start)
                T(FeedTime.clock(hours.last().ts), 9.sp, Secondary)
            }
            val i = hours.indexOfFirst { FeedTime.clock(it.ts) == "12:00" }
            if (i > 1 && i < hours.size - 2) {
                val cell = (maxWidth - (hours.size - 1).dp) / hours.size
                val center = cell * i + i.dp + cell / 2
                T(
                    "12:00", 9.sp, Secondary,
                    modifier = Modifier.layout { m, c ->
                        val p = m.measure(c.copy(minWidth = 0))
                        layout(p.width, p.height) { p.place(center.roundToPx() - p.width / 2, 0) }
                    },
                )
            }
        }
    }
}

// Tide

/**
 * The height now (worked out from the turns, so it stays right however old
 * the file is), rising or falling, the next turns, and for Kaipukaihina
 * whether there's enough water.
 */
@Composable
fun TideSection(tide: TideInfo, now: Instant) = Section {
    val h = tide.height(now)
    Heading("Tide")
    if (h != null) {
        T("${Units.current.height(h.ft)} ${if (h.rising) "↑ rising" else "↓ falling"}", Small)
    } else {
        T("No prediction", Small, Secondary)
    }
    T(tide.spot, Tiny, Secondary)
    val enough = tide.enough
    if (enough != null && h != null) {
        T(enoughLine(tide, enough, h.ft, now), Small, if (h.ft >= enough) LiveColor else OldColor, bold = true)
    }
    tide.upcoming(now).take(2).forEach { t ->
        T("${if (t.high) "High" else "Low"} ${FeedTime.clock(t.ts)} · ${Units.current.height(t.ft)}", Small)
    }
}

/** "Enough water (1.5 ft) until 16:20" / "Under 1.5 ft until 23:29". */
private fun enoughLine(tide: TideInfo, enough: Double, height: Double, now: Instant): String {
    val change = tide.enoughChange?.takeIf { c -> (FeedTime.instant(c) ?: Instant.MIN) > now }
    val level = "${Units.current.height(enough)}"
    return if (height >= enough) {
        change?.let { "Enough water ($level) until ${FeedTime.clock(it)}" } ?: "Enough water ($level)"
    } else {
        change?.let { "Under $level until ${FeedTime.clock(it)}" } ?: "Under $level"
    }
}

// Water

private fun within3h(stamp: String, now: Instant): Boolean =
    FeedTime.instant(stamp)?.let { Duration.between(it, now) < Duration.ofHours(3) } ?: false

/**
 * The Wailea cam: which way the water is moving and how hard, and the latest
 * vision read, each with its age. Over 3 hours old isn't shown.
 */
@Composable
fun WaterSection(water: Water, now: Instant) = Section {
    Heading("Wailea water")
    val m = water.motion
    if (m != null && within3h(m.stamp, now)) {
        val dx = m.dx
        val toward = m.toward
        if (dx != null && toward != null) {
            val color = when {
                m.opposed == true -> BadColor
                m.carries == true -> LiveColor
                else -> Color.White
            }
            T("${oneAbs(dx)} px/s toward $toward", Small, color, bold = true)
            T(motionNote(m), Tiny, Secondary)
            m.down?.let { T("Cam down since ${FeedTime.clock(it)}", Tiny, OldColor) }
        } else {
            T("Not measured${m.skipped?.let { " ($it)" } ?: ""}", Small, Secondary)
        }
        T(Freshness.agoAndClock(m.stamp, now), Tiny, if (Freshness.of(m.stamp, now) == Freshness.LIVE) Secondary else OldColor)
    }
    val r = water.read
    if (r != null && within3h(r.stamp, now) && r.daylight) {
        val what = listOfNotNull(r.sea, r.shorebreak?.let { "shorebreak $it" }).joinToString(", ")
        if (what.isNotEmpty()) T(what.replaceFirstChar { it.uppercase() }, Small)
        r.description?.let { T(it, Tiny, Secondary) }
        T("Cam read ${Freshness.agoAndClock(r.stamp, now)}", Tiny, Secondary)
    }
    if (water.motion == null && water.read == null) T("No cam reading", Small, Secondary)
}

private fun motionNote(m: Water.Motion): String = buildList {
    m.share?.let { add("$it% of the moving water") }
    m.whitecaps?.let { add("$it whitecap${if (it == 1) "" else "s"}") }
    if (m.opposed == true) add("against the run") else if (m.carries == true) add("finish carries")
}.joinToString(" · ")


// Swell forecast (watch_feed.py swell_forecast; Apple: Shared/SwellForecastViews.swift)

private val SwellUpColor = Color(0xFFF59E0B)

/** "🌊 Big NNW swell · Mon 15 ft @ 18 s ›": tap for the whole heads-up. */
@Composable
fun SwellHeadsUpLine(swell: SwellForecast?, now: Instant) {
    val h = swell?.headsUp(now) ?: return
    var shown by remember { mutableStateOf(false) }
    T("🌊 ${h.short} ›", Small, SwellUpColor, bold = true, modifier = Modifier.clickable { shown = true })
    if (shown) AlertDialog(
        onDismissRequest = { shown = false },
        title = { Text("🌊 Big swell", color = SwellUpColor, fontWeight = FontWeight.Bold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(h.text, fontSize = 15.sp)
                Text("Open-water height off Pauwela, from the PacIOOS wave model.", fontSize = 13.sp, color = Secondary)
            }
        },
        confirmButton = { TextButton(onClick = { shown = false }) { Text("Done") } },
    )
}

/** A 6-day chart of the open-water height, then each day's biggest swell. */
@Composable
fun SwellForecastSection(swell: SwellForecast, now: Instant) = Section {
    // Only the north shore's has a "big" (buoy pages elsewhere don't).
    val big = swell.big
    Heading("Swell forecast")
    swell.headsUp(now)?.let { T(it.text, Small, SwellUpColor) }
    SwellChart(swell, big)
    swell.days.forEach { d ->
        val isBig = big != null && d.hs >= big
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            T(FeedTime.weekday(d.day, now), Small, modifier = Modifier.width(56.dp))
            T("${Units.current.heightWhole(d.hs)}", Small, if (isBig) SwellUpColor else Color.White, bold = isBig)
            T("  @ ${d.tp.roundToInt()} s", Small, Secondary)
            Spacer(Modifier.weight(1f))
            T("${Compass.downwindArrow(d.dp.roundToInt())} ${d.dp.roundToInt()}°", Small, Secondary)
        }
    }
    val model = if (swell.model?.contains("global") == true) "PacIOOS global wave model" else "PacIOOS wave model"
    val bigText = big?.let { " ${Units.current.heightWhole(it)} or more is big." } ?: ""
    T("Open-water height ${swell.where ?: "off Pauwela"} ($model), each day's biggest hour 06:00–18:00.$bigText",
        Tiny, Secondary)
}

/** Height over the forecast: the dashed line is "big", the dot the peak. */
@Composable
private fun SwellChart(swell: SwellForecast, big: Double?) {
    val pts = swell.hours.mapNotNull { h -> FeedTime.instant(h.t)?.let { it.epochSecond to h.hs } }
    if (pts.size < 2) return
    val line = Color(0xFF6EA8FE)
    Canvas(Modifier.fillMaxWidth().height(120.dp).padding(vertical = 4.dp)) {
        val t0 = pts.first().first.toFloat()
        val t1 = pts.last().first.toFloat()
        val top = maxOf((big ?: 0.0) + 3, kotlin.math.ceil(pts.maxOf { it.second } / 3) * 3 + 2).toFloat()
        fun x(t: Long) = (t - t0) / (t1 - t0) * size.width
        fun y(v: Double) = size.height * (1 - v.toFloat() / top)
        // A faint line at each Hawaiʻi midnight.
        var day = (pts.first().first + 10 * 3600) / 86400 * 86400 - 10 * 3600 + 86400
        while (day < pts.last().first) {
            drawLine(Color(0x33FFFFFF), Offset(x(day), 0f), Offset(x(day), size.height))
            day += 86400
        }
        if (big != null) drawLine(SwellUpColor, Offset(0f, y(big)), Offset(size.width, y(big)),
            strokeWidth = 2f, pathEffect = PathEffect.dashPathEffect(floatArrayOf(12f, 10f)))
        val path = Path().apply {
            pts.forEachIndexed { i, (t, v) -> if (i == 0) moveTo(x(t), y(v)) else lineTo(x(t), y(v)) }
        }
        drawPath(path, line, style = Stroke(width = 5f))
        val peak = pts.maxBy { it.second }
        drawCircle(SwellUpColor, 8f, Offset(x(peak.first), y(peak.second)))
    }
}
