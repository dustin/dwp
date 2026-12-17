package pro.downwind.wear.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.ScalingLazyListScope
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material.Text
import pro.downwind.wear.feed.Buoy
import pro.downwind.wear.feed.BuoysFeed
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Freshness
import pro.downwind.wear.feed.Spectrum
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SwellTrend
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.one
import java.time.Instant
import kotlin.math.PI
import kotlin.math.sin

// Buoys and the spot list on the watch (dwp #87): the pick page opens
// Conditions (the spots) and Buoys (every buoy); a buoy opens its own screen.
// Every view leads with the dominant swell (height, period, direction), then
// kJ and whether it's building, then the spectrum. Centered for round
// screens. Mirrors apps/apple/Shared/BuoyViews.swift and the phone's Buoys.kt.

private val Body = 14.sp
private val Small = 12.sp
private val Tiny = 10.sp
private val Head = 16.sp
private val Kj = Color(0xFFFFD60A)
private val Card = Color(0xFF222222)

@Composable
private fun T(text: String, size: TextUnit = Body, color: Color = Color.White, bold: Boolean = false, modifier: Modifier = Modifier) =
    Text(
        text, modifier = modifier, fontSize = size, color = color, textAlign = TextAlign.Center,
        fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
    )

/** The web's direction colors (d3.interpolateSinebow over 0-360°, spectrum.js directionColor). */
fun directionColor(deg: Int): Color {
    val t = (0.5 - ((deg % 360 + 360) % 360) / 360.0) * PI
    fun c(x: Double): Float = sin(x).let { (it * it).toFloat() }
    return Color(c(t), c(t + PI / 3), c(t + 2 * PI / 3))
}

private val SwellTrend.color: Color
    get() = when (this) {
        SwellTrend.UP -> Color(0xFF30D158)
        SwellTrend.DOWN -> Color(0xFFFF9F0A)
        SwellTrend.STEADY -> Secondary
    }

/** "8.9 ft 14 s NW 309°" */
private fun buoyLine(h: Double?, p: Double?, d: Int?): String = listOfNotNull(
    h?.let { "${one(it)} ft" },
    p?.let { "${Math.round(it)} s" },
    d?.let { "${Compass.name(it)} $it°" },
).joinToString(" ")

/** "2172 kJ ↓" */
private fun kjLine(b: Buoy): String? = b.kj?.let { kj -> listOfNotNull("$kj kJ", b.swellTrend?.arrow).joinToString(" ") }

@Composable
private fun DirDot(dir: Int?, size: Dp = 8.dp) =
    Box(Modifier.size(size).background(dir?.let { directionColor(it) } ?: Secondary, CircleShape))

/** Energy by period, long periods on the left, each bar colored by the direction its energy comes from. */
@Composable
private fun SpectrumBars(spectrum: Spectrum, modifier: Modifier = Modifier, axis: Boolean = false) {
    val bins = spectrum.parsed
    val lo = Spectrum.FREQ_LO
    val hi = Spectrum.FREQ_HI
    val top = (bins.maxOfOrNull { it.energy } ?: 0.0).coerceAtLeast(1e-9)
    Column(modifier) {
        Canvas(Modifier.fillMaxWidth().weight(1f)) {
            if (bins.isEmpty()) return@Canvas
            val step = if (bins.size > 1) bins[1].freq - bins[0].freq else 0.005
            for (b in bins) {
                val x0 = ((b.freq - step / 2 - lo) / (hi - lo) * size.width).toFloat()
                val w = ((step / (hi - lo) * size.width).toFloat() - 1f).coerceAtLeast(1f)
                val h = (b.energy / top * size.height).toFloat()
                drawRect(directionColor(b.dir), Offset(x0, size.height - h), Size(w, h))
            }
            drawRect(Secondary.copy(alpha = 0.6f), Offset(0f, size.height - 1f), Size(size.width, 1f))
        }
        if (axis) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                T("20 s", Tiny, Secondary)
                T("10", Tiny, Secondary)
                T("5 s", Tiny, Secondary)
            }
        }
    }
}

/**
 * One buoy, centered: name, the dominant swell, kJ with its trend, its age,
 * and (when asked) a small spectrum. Offline: says since when.
 */
@Composable
private fun BuoyRow(b: Buoy, now: Instant, spectrum: Boolean = true) =
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(1.dp)) {
        T(b.label, Small, bold = true)
        if (b.isOffline(now)) {
            T(b.stamp?.let { "offline since ${Freshness.ago(it, now)}" } ?: "offline", Small, BadColor)
            return@Column
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            DirDot(b.dir)
            T(buoyLine(b.heightFt, b.period, b.dir), Small)
        }
        kjLine(b)?.let { T(it, Small, b.swellTrend?.color ?: Kj, bold = true) }
        b.stamp?.let { stamp ->
            T(listOfNotNull(Freshness.agoAndClock(stamp, now), b.swellTrend?.takeIf { it != SwellTrend.STEADY }?.word)
                .joinToString(" · "), Tiny, Secondary)
        }
        if (spectrum) b.spectrum?.let { SpectrumBars(it, Modifier.fillMaxWidth(0.8f).height(22.dp).padding(top = 2.dp)) }
    }

/** A tappable card around a row. */
@Composable
private fun Tappable(onClick: () -> Unit, content: @Composable () -> Unit) = Box(
    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(14.dp)).clickable(onClick = onClick).padding(8.dp),
    contentAlignment = Alignment.Center,
) { content() }

@Composable
private fun Screen(content: ScalingLazyListScope.() -> Unit) = ScalingLazyColumn(
    modifier = Modifier.fillMaxSize().background(Color.Black),
    state = rememberScalingLazyListState(),
    horizontalAlignment = Alignment.CenterHorizontally,
    contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 28.dp, bottom = 40.dp),
    verticalArrangement = Arrangement.spacedBy(6.dp),
    content = content,
)

/** The pick page's two buttons: Conditions and Buoys, each with a one-line peek. */
@Composable
fun MenuChip(title: String, detail: String, onClick: () -> Unit) = Tappable(onClick) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        T("$title ›", Body, bold = true)
        if (detail.isNotEmpty()) T(detail, Tiny, Secondary)
    }
}

/** "Kīhei 18 kn · Maliko 22 kn", fresh readings only. */
fun conditionsLine(ui: UiState, now: Instant): String = ui.order.mapNotNull { spot ->
    val lead = ui.feeds[spot]?.lead ?: return@mapNotNull null
    if (Freshness.of(lead.stamp, now) == Freshness.GONE) null else "${spot.label} ${kn(lead.avg)} kn"
}.joinToString(" · ")

/** The first live buoy's dominant swell and trend: "Waimea Bay 8.9 ft 14 s NW ↓". */
fun buoysLine(buoys: BuoysFeed?, now: Instant): String {
    val b = buoys?.buoys?.firstOrNull { !it.isOffline(now) } ?: return ""
    return listOfNotNull(b.label, buoyLine(b.heightFt, b.period, null), b.dir?.let { Compass.name(it) }, b.swellTrend?.arrow)
        .joinToString(" ")
}

/** The spots, the pick's first: each its lead reading, age and rating, opening its page. */
@Composable
fun ConditionsScreen(ui: UiState, now: Instant, open: (Spot) -> Unit) = Screen {
    item { T("Conditions", Head, bold = true) }
    item { StatusLine(ui.status(now)) }
    ui.order.forEach { spot ->
        item(key = spot.file) {
            Tappable({ open(spot) }) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    T(spot.label, Body, bold = true)
                    val feed = ui.feeds[spot]
                    val lead = feed?.lead?.takeIf { Freshness.of(it.stamp, now) != Freshness.GONE }
                    if (lead != null) {
                        T(listOfNotNull("${kn(lead.avg)} kn", lead.dir?.let { "${Compass.name(it)} $it°" }).joinToString(" "),
                            Small, classColor(lead.windClass))
                        T(Freshness.ago(lead.stamp, now), Tiny, Secondary)
                    } else {
                        T("No reading in the last hour", Tiny, Secondary)
                    }
                    feed?.rating?.let { T("Rating ${it.score}/10", Tiny, Secondary) }
                }
            }
        }
    }
}

/** Every live buoy, offline ones last; tap one for its screen. */
@Composable
fun BuoysScreen(buoys: BuoysFeed?, now: Instant, open: (String) -> Unit) = Screen {
    item { T("Buoys", Head, bold = true) }
    val all = buoys?.buoys.orEmpty()
    if (all.isEmpty()) item { T("No buoy data yet", Small, Secondary) }
    val (off, live) = all.partition { it.isOffline(now) }
    (live + off).forEach { b ->
        item(key = b.site) { Tappable({ open(b.site) }) { BuoyRow(b, now, spectrum = false) } }
    }
}

/** One buoy: the dominant swell big, kJ and its trend, the spectrum, the last 24 h of kJ, its swells. */
@Composable
fun BuoyScreen(b: Buoy?, now: Instant) = Screen {
    if (b == null) {
        item { T("No buoy data yet", Small, Secondary) }
        return@Screen
    }
    item { T(b.label, Head, bold = true) }
    // Buoys report every 30-60 min and reach us hours late: an age, not a warning.
    b.stamp?.let { item { T(Freshness.agoAndClock(it, now), Tiny, Secondary) } }
    if (b.isOffline(now)) {
        item { T(b.stamp?.let { "Offline since ${Freshness.ago(it, now)}" } ?: "Offline", Small, BadColor) }
        return@Screen
    }
    item {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                DirDot(b.dir, 11.dp)
                T(buoyLine(b.heightFt, b.period, null), 22.sp, bold = true)
            }
            T(listOfNotNull(b.dir?.let { "${Compass.name(it)} $it°" }, b.kj?.let { "$it kJ" }).joinToString(" · "), Small)
            b.swellTrend?.let { t ->
                T(listOfNotNull("${t.arrow} ${t.word}", b.kjThen?.let { "$it kJ 6 h ago" }).joinToString(" · "),
                    Small, t.color, bold = true)
            }
        }
    }
    b.spectrum?.let { s ->
        item { SpectrumBars(s, Modifier.fillMaxWidth().height(70.dp), axis = true) }
        item { T("spectrum as of ${FeedTime.clock(s.stamp)}", Tiny, Secondary) }
    }
    b.kjHistory?.takeIf { it.size > 1 }?.let { h ->
        item { T("kJ, last 24 h", Small, bold = true) }
        item { Sparkline(h.map { it.kj.toDouble() }, Kj, Modifier.fillMaxWidth(0.85f).height(32.dp)) }
        item { T("${h.minOf { it.kj }}–${h.maxOf { it.kj }} kJ", Tiny, Secondary) }
    }
    if (b.otherSwells.isNotEmpty()) {
        item { T("Swells", Small, bold = true) }
        b.otherSwells.forEach { s ->
            item {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    DirDot(s.dir)
                    T(listOfNotNull(buoyLine(s.heightFt, s.period, s.dir), s.kj?.let { "($it kJ)" }).joinToString(" "), Small)
                }
            }
        }
    }
}

/** A spot page's buoys (Maliko's), each tapping through to its screen when buoys.json has it as new. */
@Composable
fun SwellSection(buoys: List<Buoy>, full: BuoysFeed?, now: Instant, open: (String) -> Unit) =
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        T("Swell", Head, bold = true)
        buoys.forEach { b ->
            val f = full?.buoy(b.site)?.takeIf { (it.stamp ?: "") >= (b.stamp ?: "") }
            if (f != null) Tappable({ open(b.site) }) { BuoyRow(f, now) } else BuoyRow(b, now, spectrum = false)
        }
    }
