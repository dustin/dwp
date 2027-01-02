package pro.downwind.phone

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.Canvas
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
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import android.content.Context
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.Buoy
import pro.downwind.wear.feed.BuoysFeed
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Freshness
import pro.downwind.wear.feed.Spectrum
import pro.downwind.wear.feed.SwellTrend
import pro.downwind.wear.feed.one
import java.time.Instant
import kotlin.math.PI
import kotlin.math.sin
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import pro.downwind.wear.feed.Swell
import pro.downwind.wear.record.HeadingSensor
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sqrt
import pro.downwind.wear.feed.Units

// Buoys on the phone (dwp #87): the Buoys tab's list and a buoy's screen.
// Every view leads with the dominant swell (height, period, direction), then
// kJ and whether it's building, then the spectrum. Mirrors
// apps/apple/Shared/BuoyViews.swift (keep the two in step).

private val Small = 14.sp
private val Tiny = 12.sp
private val Head = 20.sp
private val Kj = Color(0xFFFFD60A)

@Composable
private fun T(text: String, size: TextUnit = 16.sp, color: Color = Color.White, bold: Boolean = false, modifier: Modifier = Modifier) =
    Text(text, modifier = modifier, fontSize = size, color = color, fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal)

/**
 * The web's direction colors (d3.interpolateSinebow over 0-360°,
 * web/lib/components/spectrum.js directionColor), so a swell is the same
 * color here as on downwind.pro.
 */
fun directionColor(deg: Int): Color {
    val t = (0.5 - ((deg % 360 + 360) % 360) / 360.0) * PI
    fun c(x: Double): Float = sin(x).let { (it * it).toFloat() }
    return Color(c(t), c(t + PI / 3), c(t + 2 * PI / 3))
}

val SwellTrend.color: Color
    get() = when (this) {
        SwellTrend.UP -> Color(0xFF30D158)
        SwellTrend.DOWN -> Color(0xFFFF9F0A)
        SwellTrend.STEADY -> Secondary
    }

/** "8.9 ft 14 s NW 309°" */
fun buoyLine(h: Double?, p: Double?, d: Int?): String = listOfNotNull(
    h?.let { "${Units.current.height(it)}" },
    p?.let { "${Math.round(it)} s" },
    d?.let { "${Compass.name(it)} $it°" },
).joinToString(" ")

@Composable
private fun DirDot(dir: Int?, size: Dp = 9.dp) =
    Box(Modifier.size(size).background(dir?.let { directionColor(it) } ?: Secondary, CircleShape))

/** "2172 kJ ↓", the arrow colored by the trend. */
@Composable
private fun KJLabel(b: Buoy, size: TextUnit = Small) {
    val kj = b.kj ?: return
    Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        T("$kj kJ", size, Kj, bold = true)
        b.swellTrend?.let { T(it.arrow, size, it.color, bold = true) }
    }
}

/**
 * Energy by period, long periods on the left, each bar colored by the
 * direction its energy comes from (the web's spectrum, frequency axis).
 */
@Composable
fun SpectrumBars(spectrum: Spectrum, modifier: Modifier = Modifier, axis: Boolean = false) {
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
            BoxWithConstraints(Modifier.fillMaxWidth().height(14.dp)) {
                val width = maxWidth
                listOf(20, 14, 10, 7, 5).forEachIndexed { i, p ->
                    val x = width * ((1.0 / p - lo) / (hi - lo)).toFloat()
                    T(if (i == 0) "$p s" else "$p", 10.sp, Secondary, modifier = Modifier.offset(x = x - 6.dp))
                }
            }
        }
    }
}

/**
 * One buoy in a list: name and kJ with its trend, the dominant swell, its
 * age, and a small spectrum. Offline: says since when.
 */
@Composable
fun BuoyRow(b: Buoy, now: Instant, spectrum: Boolean = true) {
    if (b.isOffline(now)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            T(b.label, Small, bold = true, modifier = Modifier.weight(1f))
            T(b.stamp?.let { "offline since ${Freshness.ago(it, now)}" } ?: "offline", Small, BadColor)
        }
        return
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            T(b.label, Small, bold = true, modifier = Modifier.weight(1f))
            KJLabel(b)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            DirDot(b.dir)
            T(buoyLine(b.heightFt, b.period, b.dir), Small)
        }
        b.stamp?.let { stamp ->
            Row {
                T(Freshness.agoAndClock(stamp, now), Tiny, Secondary)
                b.swellTrend?.takeIf { it != SwellTrend.STEADY }?.let { T(" · ${it.word}", Tiny, it.color) }
            }
        }
        if (spectrum) b.spectrum?.let { SpectrumBars(it, Modifier.fillMaxWidth().height(28.dp).padding(top = 2.dp)) }
    }
}

/** The Buoys tab: every live buoy, offline ones last; tap one for its screen. */
fun LazyListScope.buoyItems(buoys: BuoysFeed?, now: Instant, open: (String) -> Unit) {
    val all = buoys?.buoys.orEmpty()
    if (all.isEmpty()) {
        item { T("No buoy data yet", Small, Secondary) }
        return
    }
    val (off, live) = all.partition { it.isOffline(now) }
    (live + off).forEach { b ->
        item(key = "buoy-${b.site}") {
            Box(
                Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp))
                    .clickable { open(b.site) }.padding(12.dp),
            ) { BuoyRow(b, now) }
        }
    }
}

/**
 * One buoy: the dominant swell big, kJ and its trend, the spectrum, the last
 * 24 h of kJ, its swells, and a link to its web page.
 */
@Composable
fun BuoyScreen(site: String) {
    HoldFeeds()
    val ui by Store.ui.collectAsState()
    val now = ui.now
    val b = ui.buoys?.buoy(site)
    val context = LocalContext.current
    // The compass runs only while this screen (and so its rose) is up.
    val where = rememberBearings()
    val heading = where.heading
    var northUp by rememberRoseNorthUp()
    val roseHeading = if (northUp) null else heading
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (b == null) {
            item { T("No buoy data yet", Small, Secondary) }
            return@LazyColumn
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                b.where?.let { T(it, Small, Secondary) }
                // Buoys report every 30-60 min and reach us hours late: an age, not a warning.
                b.stamp?.let { T(Freshness.agoAndClock(it, now), Tiny, Secondary) }
                BuoyFrom.of(b, where.here)?.let { BuoyFromLine(it, heading) }
            }
        }
        if (b.isOffline(now)) {
            item { T(b.stamp?.let { "Offline since ${Freshness.ago(it, now)}" } ?: "Offline", color = BadColor) }
        } else {
            item {
                Column(
                    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        DirDot(b.dir, 14.dp)
                        T(buoyLine(b.heightFt, b.period, null), 32.sp, bold = true)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        b.dir?.let { T("${Compass.name(it)} $it°", Small) }
                        b.kj?.let { T("· $it kJ", Small, Kj, bold = true) }
                    }
                    b.swellTrend?.let { t ->
                        T(listOfNotNull("${t.arrow} ${t.word}", b.kjThen?.let { "$it kJ 6 h ago" }).joinToString(" · "),
                            Small, t.color, bold = true)
                    }
                }
            }
            b.spectrum?.let { s ->
                item { T("Spectrum", Head, bold = true) }
                item {
                    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp)) {
                        SpectrumBars(s, Modifier.fillMaxWidth().height(150.dp), axis = true)
                        T("as of ${FeedTime.clock(s.stamp)}", Tiny, Secondary)
                    }
                }
            }
            b.kjHistory?.takeIf { it.size > 1 }?.let { h ->
                item { T("kJ, last 24 h", Head, bold = true) }
                item {
                    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp)) {
                        Sparkline(h.map { it.kj.toDouble() }, Kj, Modifier.fillMaxWidth().height(80.dp))
                        Row(Modifier.fillMaxWidth()) {
                            T(FeedTime.clock(h.first().stamp), Tiny, Secondary)
                            Spacer(Modifier.weight(1f))
                            T("${h.minOf { it.kj }}–${h.maxOf { it.kj }} kJ", Tiny, Secondary)
                            Spacer(Modifier.weight(1f))
                            T("now", Tiny, Secondary)
                        }
                    }
                }
            }
            if (b.otherSwells.isNotEmpty()) {
                item { T("Swells", Head, bold = true) }
                item {
                    Column(
                        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        b.otherSwells.forEach { s ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                DirDot(s.dir)
                                T(buoyLine(s.heightFt, s.period, s.dir), Small)
                                s.kj?.let { T("($it kJ)", Small, Secondary) }
                            }
                        }
                    }
                }
            }
            val rose = roseSwells(b)
            if (rose.isNotEmpty()) {
                item { T("Rose", Head, bold = true) }
                item {
                    Column(
                        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        val from = BuoyFrom.of(b, where.here)
                        // Tap the rose to switch between compass-turned and north-up.
                        BuoyRose(rose, roseHeading, Modifier.fillMaxWidth(0.95f).clickable { northUp = !northUp }, buoy = from)
                        T(facingLine(roseHeading, from), Tiny, Secondary)
                    }
                }
            }
        }
        // The model's forecast at the buoy, offline or not.
        b.forecast?.let { f -> item { SwellForecastSection(f, now) } }
        item {
            T("Full page on downwind.pro ›", Small, Color(0xFF0A84FF), modifier = Modifier.clickable {
                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://downwind.pro/buoy/${b.site}.html")))
            }.padding(vertical = 8.dp))
        }
    }
}

/**
 * A spot page's buoys (Maliko's): each a row with kJ, trend and spectrum
 * (from buoys.json when it has the buoy as new), tapping through to its screen.
 */
@Composable
fun SwellSection(buoys: List<Buoy>, full: BuoysFeed?, now: Instant, open: (String) -> Unit) = Column(
    Modifier.fillMaxWidth(),
    verticalArrangement = Arrangement.spacedBy(8.dp),
) {
    T("Swell", Head, bold = true)
    buoys.forEach { b ->
        val f = full?.buoy(b.site)?.takeIf { (it.stamp ?: "") >= (b.stamp ?: "") }
        if (f != null) {
            Box(Modifier.fillMaxWidth().clickable { open(b.site) }) { BuoyRow(f, now) }
        } else {
            BuoyRow(b, now, spectrum = false)
        }
    }
}

// Rose

/** Which way the device faces (null without a compass) and where it is (null without a fix), while on screen. */
/** Whether the buoy rose is north-up instead of turned with the compass; kept on the device. */
@Composable
fun rememberRoseNorthUp(): MutableState<Boolean> {
    val prefs = LocalContext.current.getSharedPreferences("buoys", Context.MODE_PRIVATE)
    val state = remember { mutableStateOf(prefs.getBoolean("rose-north-up", false)) }
    return object : MutableState<Boolean> by state {
        override var value: Boolean
            get() = state.value
            set(v) { state.value = v; prefs.edit().putBoolean("rose-north-up", v).apply() }
    }
}

data class Bearings(val heading: Double?, val here: Pair<Double, Double>?)

@Composable
fun rememberBearings(): Bearings {
    val context = LocalContext.current
    var heading by remember { mutableStateOf<Double?>(null) }
    var here by remember { mutableStateOf<Pair<Double, Double>?>(null) }
    DisposableEffect(Unit) {
        val s = HeadingSensor(context, onPosition = { lat, lon -> here = lat to lon }) { heading = it }
        s.start()
        onDispose { s.stop() }
    }
    return Bearings(heading, here)
}

/** Where a buoy is from here: meters and bearing, or null without both positions. */
data class BuoyFrom(val meters: Double, val bearing: Double) {
    /** "200 km" */
    val distance: String get() = Geo.distance(meters).let { (n, u) -> "$n $u" }

    companion object {
        fun of(b: Buoy, here: Pair<Double, Double>?): BuoyFrom? {
            val (la, lo) = here ?: return null
            val lat = b.lat ?: return null
            val lon = b.lon ?: return null
            return BuoyFrom(Geo.meters(la, lo, lat, lon), Geo.bearing(la, lo, lat, lon))
        }
    }
}

/** The swells to draw: the buoy's swells past the whole sea, else its dominant one. */
fun roseSwells(b: Buoy): List<Swell> {
    if (b.otherSwells.isNotEmpty()) return b.otherSwells
    val h = b.heightFt ?: return emptyList()
    val p = b.period ?: return emptyList()
    val d = b.dir ?: return emptyList()
    return listOf(Swell(h, p, d, b.kj))
}

/**
 * The swells as arrows coming in from their directions, distance out by
 * period (rings at 5, 10, 15 s, more if needed), width by kJ, colored by
 * direction (as the spectrum). Turned so up is the way the device faces,
 * with only a small grey N for north; north-up without a heading.
 */
@Composable
fun BuoyRose(swells: List<Swell>, heading: Double?, modifier: Modifier = Modifier, labels: Boolean = true, buoy: BuoyFrom? = null) {
    val measurer = rememberTextMeasurer()
    val grey = Color(0xFF888888)
    Canvas(modifier.aspectRatio(1f)) {
        val s = minOf(size.width, size.height)
        val c = Offset(size.width / 2, size.height / 2)
        val r = s / 2 - 14.dp.toPx()
        val ringMax = maxOf(15.0, Math.ceil((swells.maxOfOrNull { it.period } ?: 0.0) / 5) * 5)
        val scale = r / ringMax
        val up = heading ?: 0.0
        fun pt(deg: Double, d: Double): Offset {
            val t = Math.toRadians(deg - up)
            return Offset((c.x + d * sin(t)).toFloat(), (c.y - d * cos(t)).toFloat())
        }
        fun label(text: String, at: Offset, color: Color, sizeSp: Int) {
            val l = measurer.measure(text, TextStyle(color = color, fontSize = sizeSp.sp))
            drawText(l, topLeft = Offset(at.x - l.size.width / 2f, at.y - l.size.height / 2f))
        }
        var ring = 5.0
        while (ring <= ringMax) {
            drawCircle(Color.White.copy(alpha = 0.12f), radius = (ring * scale).toFloat(), center = c, style = Stroke(1.dp.toPx()))
            if (labels) label("${ring.toInt()}s", Offset(c.x + 10.dp.toPx(), (c.y - ring * scale + 7.dp.toPx()).toFloat()), grey, 9)
            ring += 5
        }
        // North: a short tick and a small grey N, nothing louder.
        drawLine(grey, pt(0.0, r - 2.0), pt(0.0, r + 2.0), 1.5.dp.toPx())
        label("N", pt(0.0, r + 9.dp.toPx().toDouble()), grey, if (labels) 10 else 9)
        // The way the device faces, when the compass says.
        if (heading != null) {
            drawPath(Path().apply {
                moveTo(c.x - 4.dp.toPx(), 1f)
                lineTo(c.x + 4.dp.toPx(), 1f)
                lineTo(c.x, 7.dp.toPx())
                close()
            }, grey.copy(alpha = 0.7f))
        }
        val top = (swells.mapNotNull { it.kj }.maxOrNull() ?: 1).coerceAtLeast(1).toDouble()
        // Biggest last, on top.
        swells.sortedBy { it.kj ?: 0 }.forEach { sw ->
            val from = pt(sw.dir.toDouble(), sw.period * scale)
            val to = pt(sw.dir.toDouble(), maxOf(sw.period * scale - r * 0.45, sw.period * scale / 2))
            val w = (2 + 5 * sqrt((sw.kj ?: 0) / top)).dp.toPx()
            val a = atan2(to.y - from.y, to.x - from.x)
            val head = w * 2.2f
            val color = directionColor(sw.dir)
            drawLine(color, from, Offset(to.x - cos(a) * head * 0.6f, to.y - sin(a) * head * 0.6f), w, cap = StrokeCap.Round)
            drawPath(Path().apply {
                moveTo(to.x, to.y)
                lineTo(to.x - cos(a - 0.5f) * head, to.y - sin(a - 0.5f) * head)
                lineTo(to.x - cos(a + 0.5f) * head, to.y - sin(a + 0.5f) * head)
                close()
            }, color)
            if (labels) label("${one(sw.heightFt)}′ ${Math.round(sw.period)}s", pt(sw.dir.toDouble(), sw.period * scale + 12.dp.toPx()), Color.White, 10)
        }
        // Where the buoy is: a blue diamond on the rim, with its distance.
        buoy?.let { from ->
            val m = pt(from.bearing, r.toDouble())
            val k = 6.dp.toPx()
            drawPath(Path().apply {
                moveTo(m.x, m.y - k)
                lineTo(m.x + k, m.y)
                lineTo(m.x, m.y + k)
                lineTo(m.x - k, m.y)
                close()
            }, Blue)
            if (labels) label(from.distance, pt(from.bearing, (r - 16.dp.toPx()).toDouble()), Blue, 10)
        }
        drawCircle(grey, radius = 2.dp.toPx(), center = c)
    }
}

private val Blue = Color(0xFF0A84FF)

/** The arrow to the buoy (turned with the compass), its distance and which way: "➤ 200 km WNW 295° from you". */
@Composable
fun BuoyFromLine(from: BuoyFrom, heading: Double?, long: Boolean = true) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Canvas(Modifier.size(12.dp)) {
            val turn = Math.toRadians(from.bearing - (heading ?: 0.0))
            val c = Offset(size.width / 2, size.height / 2)
            fun at(a: Double, d: Float) = Offset((c.x + d * sin(turn + a)).toFloat(), (c.y - d * cos(turn + a)).toFloat())
            val r = size.minDimension / 2
            drawPath(Path().apply {
                val tip = at(0.0, r)
                moveTo(tip.x, tip.y)
                val l = at(2.5, r)
                lineTo(l.x, l.y)
                val m = at(Math.PI, r * 0.35f)
                lineTo(m.x, m.y)
                val rr = at(-2.5, r)
                lineTo(rr.x, rr.y)
                close()
            }, Blue)
        }
        T(from.distance, Small, bold = true)
        val dir = Geo.compass(from.bearing)
        T(if (long) "$dir ${Math.round(from.bearing).toInt() % 360}° from you" else dir, Small, Secondary)
    }
}

/** "▲ facing NE 40°", or that the rose is north-up. */
fun facingLine(heading: Double?, buoy: BuoyFrom? = null): String = listOfNotNull(
    heading?.let { h -> val d = Math.round(h).toInt() % 360; "▲ facing ${Compass.name(d)} $d°" } ?: "North up",
    buoy?.let { "◆ buoy ${it.distance} ${Geo.compass(it.bearing)}" },
).joinToString(" · ")
