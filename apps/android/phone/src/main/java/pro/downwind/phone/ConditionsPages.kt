package pro.downwind.phone

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import pro.downwind.wear.feed.CamBand
import pro.downwind.wear.feed.CamShot
import pro.downwind.wear.feed.CamSite
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.ConditionsFiles
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Forecast
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.StationWind
import pro.downwind.wear.feed.TideCurve
import pro.downwind.wear.feed.TideSpot
import pro.downwind.wear.feed.TideTurn
import pro.downwind.wear.feed.WindHistory
import pro.downwind.wear.feed.WindQuality
import pro.downwind.wear.feed.WindReading
import pro.downwind.wear.feed.argbOrGrey
import pro.downwind.wear.record.Net
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.Locale
import kotlin.math.abs
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import pro.downwind.wear.feed.Units

// The conditions pages' cams, wind history and tides (dwp #109), from the
// files the site reads, cached on the phone with short timeouts: each page
// draws from the cache at once. Mirrors apps/apple/Phone/ConditionsPages.swift.

internal fun files(context: Context, dir: String, base: String) = SiteFiles(File(context.applicationContext.cacheDir, dir), base)

/** A file's cached copy at once, then the CDN's. */
internal suspend fun <T> cachedThenFresh(f: SiteFiles, path: String, parse: (String) -> T, take: (T) -> Unit) {
    withContext(Dispatchers.Default) { f.cached(path)?.let { parse(it.text) } }?.let(take)
    f.refresh(path)?.let { c -> take(withContext(Dispatchers.Default) { parse(c.text) }) }
}

/** A picture from the CDN, kept on disk: they never change once published. */
@Composable
private fun NetImage(url: String?, modifier: Modifier, crop: Boolean = false) {
    val context = LocalContext.current
    val bmp by produceState<Bitmap?>(null, url) {
        value = url?.let { loadImage(context, it) }
    }
    Box(modifier.background(Color.Black), contentAlignment = Alignment.Center) {
        val b = bmp
        if (b != null) Image(b.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = if (crop) ContentScale.Crop else ContentScale.Fit)
        else if (url != null) CircularProgressIndicator(Modifier.size(20.dp))
    }
}

/** A cam picture full screen: pinch to zoom, drag to pan, double-tap to zoom in or back out. */
@Composable
private fun ZoomImage(url: String, onClose: () -> Unit) {
    var scale by remember { mutableStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            NetImage(url, Modifier.fillMaxSize()
                .pointerInput(Unit) {
                    detectTransformGestures { _, p, z, _ ->
                        scale = (scale * z).coerceIn(1f, 8f)
                        pan = if (scale == 1f) Offset.Zero else pan + p
                    }
                }
                .pointerInput(Unit) {
                    detectTapGestures(onDoubleTap = {
                        if (scale > 1f) { scale = 1f; pan = Offset.Zero } else scale = 3f
                    })
                }
                .graphicsLayer(scaleX = scale, scaleY = scale, translationX = pan.x, translationY = pan.y))
            Text("Done", color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.align(Alignment.TopEnd).padding(16.dp)
                    .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(14.dp))
                    .clickable { onClose() }.padding(horizontal = 12.dp, vertical = 6.dp))
        }
    }
}

private val images = android.util.LruCache<String, Bitmap>(24)

private suspend fun loadImage(context: Context, url: String): Bitmap? = images.get(url) ?: withContext(Dispatchers.IO) {
    val file = File(File(context.cacheDir, "cam-images"), url.hashCode().toUInt().toString(16) + ".jpg")
    val bytes = if (file.exists()) file.readBytes() else runCatching {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 8000
            c.readTimeout = 8000
            if (c.responseCode != 200) null else c.inputStream.use { it.readBytes() }
        } finally {
            c.disconnect()
        }
    }.getOrNull()?.also { b -> file.parentFile?.mkdirs(); runCatching { file.writeBytes(b) } }
    bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }?.also { images.put(url, it) }
}

/** Cams · Wind · Tides, under a spot's numbers. */
@Composable
fun ConditionsLinks(spot: Spot, open: (String) -> Unit) {
    Column(Modifier.padding(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("cams" to "Cams", "wind" to "Wind", "tides" to "Tides").forEach { (k, label) ->
                Text(label, textAlign = TextAlign.Center, fontSize = 14.sp, color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.weight(1f).background(Card, RoundedCornerShape(10.dp)).clickable { open(k) }.padding(vertical = 8.dp))
            }
        }
    }
}

/** A plain link at the foot of a spot page to where people ride (heat map, replay). */
@Composable
fun WhereLink(open: () -> Unit) {
    Text("See where people ride →", fontSize = 14.sp, color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.clickable(onClick = open).padding(vertical = 12.dp))
}

/** A spot's cams: chips pick one, the big picture is the latest; the strip (or a swipe) goes back through the day. */
@Composable
fun CamsScreen(spot: Spot) {
    val context = LocalContext.current
    val cams = CamSite.of(spot)
    var site by rememberSaveable { mutableStateOf(CamSite.preferred(spot)) }
    var daysBack by rememberSaveable { mutableStateOf(0) }
    var shots by remember { mutableStateOf<List<CamShot>>(emptyList()) }
    var picked by remember { mutableStateOf<Double?>(null) }
    var loading by remember { mutableStateOf(true) }
    var zoomed by remember { mutableStateOf<String?>(null) }
    zoomed?.let { ZoomImage(it) { zoomed = null } }
    val cam = cams.firstOrNull { it.site == site } ?: cams[0]
    LaunchedEffect(cam.site, daysBack) {
        loading = true
        val f = files(context, "root", ConditionsFiles.ROOT)
        val day = StationWind.day(System.currentTimeMillis() / 1000.0 - daysBack * 86400)
        var motion = ""
        var imgs = ""
        if (cam.left != null) cachedThenFresh(f, ConditionsFiles.camMotion(cam.site, day), { it }) { motion = it }
        cachedThenFresh(f, ConditionsFiles.camImages(cam.site, day), { it }) { imgs = it }
        shots = CamShot.day(motion, imgs)
        loading = false
    }
    fun image(s: CamShot) = cam.kinds.firstNotNullOfOrNull { s.images[it] }
    val shown = shots.filter { image(it) != null }
    val shot = shown.firstOrNull { it.t == picked } ?: shown.lastOrNull()
    val strip = rememberLazyListState()
    LaunchedEffect(shown.size, cam.site) { if (shown.isNotEmpty()) strip.scrollToItem(shown.size - 1) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (cams.size > 1) {
            item {
                Row(Modifier.horizontalScroll(rememberScrollState())) {
                    cams.forEach { c ->
                        val on = c.site == cam.site
                        Text(c.name, fontSize = 13.sp, color = if (on) Color.White else Secondary,
                            modifier = Modifier.padding(end = 6.dp).background(if (on) MaterialTheme.colorScheme.primary else Card, RoundedCornerShape(14.dp))
                                .clickable { site = c.site; picked = null }.padding(horizontal = 12.dp, vertical = 6.dp))
                    }
                }
            }
        }
        if (shot == null) {
            item { Text(if (loading) "Loading…" else "No pictures ${if (daysBack == 0) "today" else "yesterday"}.", color = Secondary) }
        } else {
            item {
                var drag by remember { mutableStateOf(0f) }
                NetImage(image(shot), Modifier.fillMaxWidth().height(240.dp).clip(RoundedCornerShape(10.dp))
                    .clickable { zoomed = image(shot) }
                    .pointerInput(shown, shot.t) {
                        detectHorizontalDragGestures(onDragEnd = {
                            val i = shown.indexOf(shot)
                            val j = if (drag > 60) i - 1 else if (drag < -60) i + 1 else i
                            shown.getOrNull(j)?.let { picked = it.t }
                            drag = 0f
                        }) { _, d -> drag += d }
                    })
            }
            item { Text(caption(shot, cam, daysBack), fontWeight = FontWeight.SemiBold, fontSize = 14.sp) }
            item {
                LazyRow(state = strip, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    items(shown, key = { it.t }) { s ->
                        NetImage(image(s), Modifier.size(64.dp, 40.dp)
                            .border(2.dp, if (s.t == shot.t) MaterialTheme.colorScheme.primary else Color.Transparent)
                            .clickable { picked = s.t }, crop = true)
                    }
                }
            }
        }
        val measured = shots.filter { it.dx != null }
        if (cam.left != null && measured.size > 1) {
            item { SectionHeading("Water movement ${if (daysBack == 0) "today" else "yesterday"}") }
            item { Movement(measured, shot?.t, cam.left ?: "", cam.bands) }
        }
        item {
            Text(if (daysBack == 0) "Yesterday ›" else "‹ Today", color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.clickable { daysBack = if (daysBack == 0) 1 else 0; picked = null }.padding(vertical = 6.dp))
        }
        cam.url?.let { url ->
            item {
                val uri = LocalUriHandler.current
                Text("Open the live cam ↗", color = MaterialTheme.colorScheme.primary, fontSize = 14.sp,
                    modifier = Modifier.clickable { runCatching { uri.openUri(url) } })
            }
        }
    }
}

private fun caption(s: CamShot, cam: CamSite, daysBack: Int): String {
    val at = RunText.clock(s.t)
    val age = ((System.currentTimeMillis() / 1000.0 - s.t) / 60).toInt()
    val parts = mutableListOf(if (daysBack == 0 && age < 120) "$at · $age min ago" else at)
    val dx = s.dx
    if (dx != null && cam.left != null) {
        parts.add(String.format(Locale.US, "water %s %.1f px/s", if (dx < 0) "← ${cam.left}" else "→ ${cam.right}", abs(dx)))
        s.whitecaps?.takeIf { it > 0 }?.let { parts.add("$it whitecap${if (it == 1) "" else "s"}") }
    } else s.skipped?.let { parts.add("not measured ($it)") }
    return parts.joinToString(" · ")
}

/** dx over the day, toward `left` up (the site draws it reversed); the shown picture's moment marked. */
@Composable
private fun Movement(shots: List<CamShot>, at: Double?, left: String, bands: List<CamBand>) {
    val line = MaterialTheme.colorScheme.primary
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Text("↑ $left", color = Secondary, fontSize = 11.sp)
        Canvas(Modifier.fillMaxWidth().height(130.dp)) {
            val t0 = shots.first().t
            val t1 = maxOf(shots.last().t, t0 + 1)
            val m = maxOf(1.0, shots.maxOf { abs(it.dx ?: 0.0) })
            fun x(t: Double) = ((t - t0) / (t1 - t0)).toFloat() * size.width
            fun y(dx: Double) = (size.height / 2 + (dx / m).toFloat() * size.height / 2)
            bands.forEach { b ->
                val lo = maxOf(b.lo, -m)
                val hi = minOf(b.hi, m)
                if (hi > lo) drawRect(hex(b.color).copy(alpha = b.opacity.toFloat()), Offset(0f, y(lo)), Size(size.width, y(hi) - y(lo)))
            }
            drawLine(Color.Gray, Offset(0f, size.height / 2), Offset(size.width, size.height / 2))
            val p = Path()
            shots.forEachIndexed { i, s -> if (i == 0) p.moveTo(x(s.t), y(s.dx!!)) else p.lineTo(x(s.t), y(s.dx!!)) }
            drawPath(p, line, style = Stroke(2.dp.toPx()))
            at?.takeIf { it in t0..t1 }?.let { drawLine(Color(0xFFF59E0B), Offset(x(it), 0f), Offset(x(it), size.height), 2.dp.toPx()) }
        }
        Row {
            Text(RunText.clock(shots.first().t), color = Secondary, fontSize = 10.sp, modifier = Modifier.weight(1f))
            Text(RunText.clock(shots.last().t), color = Secondary, fontSize = 10.sp)
        }
        bands.chunked(3).forEach { row ->
            Row(Modifier.padding(top = 4.dp)) {
                row.forEach { b ->
                    Box(Modifier.padding(top = 2.dp, end = 4.dp).size(10.dp)
                        .background(hex(b.color).copy(alpha = minOf(1f, b.opacity.toFloat() * 2.5f)), RoundedCornerShape(2.dp)))
                    Text(b.label, color = Secondary, fontSize = 11.sp, modifier = Modifier.padding(end = 10.dp))
                }
            }
        }
    }
}

private fun hex(h: String): Color = Color((h.removePrefix("#").toLongOrNull(16) ?: 0x9498a0L) or 0xFF000000L)

/** The newest reading: an arrow (where the wind is going, as tall as the
 *  numbers beside it, colored like the arrows under the chart), speed, gust
 *  and direction. Gray, with its age spelled out, once it's stale. */
@Composable
private fun NewestReading(site: String, r: WindReading, now: Double, quality: WindQuality?) {
    val stale = now - r.t > WindHistory.STALE_AFTER
    val text = if (stale) Secondary else Color.White
    val arrow = if (stale) Secondary
        else r.wdir?.let { quality?.cls(site, it) }?.let { quality?.colors?.get(it) }?.let(::hex) ?: Color.White
    Column {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            r.wdir?.let { dir ->
                Text("↓", color = arrow, fontSize = 34.sp, fontWeight = FontWeight.Bold,
                    modifier = Modifier.alignByBaseline().rotate(dir.toFloat()))
            }
            Text(kn(r.wavg ?: 0.0), color = text, fontSize = 34.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.alignByBaseline())
            Text(windUnit() + (r.wgust?.let { " g${kn(it)}" } ?: ""), color = text, fontSize = 20.sp,
                modifier = Modifier.alignByBaseline())
            r.wdir?.let { dir ->
                val d = Math.round(dir).toInt()
                Text("${Compass.name(d)} ${d % 360}°", color = Secondary, fontSize = 18.sp, modifier = Modifier.alignByBaseline())
            }
        }
        if (stale) Text("Newest reading ${WindHistory.age(now - r.t)} old (${WindHistory.clock(r.t)})",
            color = Color(0xFFFF9F0A), fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
    }
}

/**
 * Each station's average (blue) and gust (grey) for 6 h, today or 3 days; the green band is its good-wind floor and up, the arrows the direction each hour colored by how good it is.
 * With Forecast on (kept), the lead station's chart runs on into the forecast (and any other station with its own, Kanaha): a dashed average with a band of its typical error and a class strip, as the site's forecast card. Daylight hours only, no gusts.
 */
@Composable
fun WindHistoryScreen(spot: Spot, forecast: Forecast?, stationForecasts: Map<String, Forecast> = emptyMap()) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("wind", Context.MODE_PRIVATE) }
    var span by rememberSaveable { mutableStateOf(WindHistory.Span.SIX_HOURS) }
    var showForecast by remember { mutableStateOf(prefs.getBoolean("forecast", true)) }
    val readings = remember { mutableStateMapOf<String, List<WindReading>>() }
    var quality by remember { mutableStateOf<WindQuality?>(null) }
    val now = System.currentTimeMillis() / 1000.0
    val w = WindHistory.window(span, now)
    val to = if (showForecast) WindHistory.ahead(span, now, FeedTime.instant(forecast?.sunset)?.epochSecond?.toDouble()) else w.to
    val fc = if (showForecast) WindHistory.forecastPoints(forecast, now, to) else emptyList()
    LaunchedEffect(Unit) {
        cachedThenFresh(files(context, "quality", ConditionsFiles.QUALITY_BASE), ConditionsFiles.QUALITY, { WindQuality.fromJson(it) }) {
            if (it != null) quality = it
        }
    }
    LaunchedEffect(span) {
        val f = files(context, "wind", StationWind.BASE)
        for ((site, _) in WindHistory.stations(spot)) {
            val all = mutableMapOf<String, List<WindReading>>()
            for (day in w.days) {
                cachedThenFresh(f, StationWind.path(site, day), { StationWind.fromCsv(it) }) { all[day] = it }
                readings[site] = w.days.flatMap { all[it] ?: emptyList() }
            }
        }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp)).padding(2.dp)) {
                WindHistory.Span.entries.forEach { s ->
                    val on = s == span
                    Text(s.label, textAlign = TextAlign.Center, fontSize = 13.sp, color = if (on) Color.White else Secondary,
                        modifier = Modifier.weight(1f).background(if (on) CardHigh else Color.Transparent, RoundedCornerShape(8.dp))
                            .clickable { span = s }.padding(vertical = 6.dp))
                }
            }
        }
        item {
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(horizontal = 12.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text("Forecast", modifier = Modifier.weight(1f))
                Switch(showForecast, { on -> showForecast = on; prefs.edit().putBoolean("forecast", on).apply() })
            }
        }
        WindHistory.stations(spot).forEachIndexed { i, (site, name) ->
            val rs = (readings[site] ?: emptyList()).filter { it.t >= w.from && it.t <= w.to }
            val own = if (i == 0) forecast else stationForecasts[site]
            val ahead = if (i == 0) fc else if (showForecast) WindHistory.forecastPoints(own, now, to) else emptyList()
            item {
                Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row {
                        Text(name, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        rs.lastOrNull()?.let { r -> Text("${WindHistory.age(now - r.t)} ago", color = Secondary, fontSize = 13.sp) }
                    }
                    if (rs.isEmpty() && ahead.isEmpty()) Text("No readings", color = Secondary)
                    else {
                        rs.lastOrNull()?.takeIf { it.wavg != null }?.let { NewestReading(site, it, now, quality) }
                        WindChart(rs, ahead, own?.typicalError ?: 0.0, w.from, to, now, quality?.stations?.get(site)?.floor,
                            if (showForecast && own == null && to > now) "No forecast here" else null)
                        TimeLabels(w.from, to)
                        val every = when (span) { WindHistory.Span.THREE_DAYS -> 6; WindHistory.Span.TODAY -> 2; else -> 1 }
                        Row(Modifier.fillMaxWidth()) {
                            WindHistory.arrows(rs, ahead, w.from, to, now, every).forEach { a ->
                                val c = a?.cls?.let { Color(it.argb) }
                                    ?: a?.let { quality?.cls(site, it.dir) }?.let { quality?.colors?.get(it) }?.let(::hex) ?: Secondary
                                Text(if (a == null) "" else "↓", color = c, textAlign = TextAlign.Center,
                                    modifier = Modifier.weight(1f).rotate((a?.dir ?: 0.0).toFloat()).graphicsLayer { alpha = if (a?.forecast == true) 0.55f else 1f })
                            }
                        }
                    }
                }
            }
        }
        item {
            Text(listOfNotNull(
                "Green band: the good-wind range for this station. Arrows: where the wind comes from, colored by how good it is.",
                forecast?.takeIf { showForecast }?.let {
                    "Dashed line: forecast average wind, shaded about how far off it usually is (±${String.format(Locale.US, "%.1f", it.typicalError)} kn); the strip and faded arrows are its wind class. Daylight hours only, no gusts."
                }).joinToString(" "), color = Secondary, fontSize = 12.sp)
        }
    }
}

/** Hours (or days, past a day and a half) under a wind chart, each at its place in time. */
@Composable
private fun TimeLabels(from: Double, to: Double) {
    BoxWithConstraints(Modifier.fillMaxWidth().height(14.dp)) {
        val width = maxWidth
        WindHistory.ticks(from, to).forEach { (t, label) ->
            val x = width * ((t - from) / (to - from)).toFloat()
            Text(label, color = Secondary, fontSize = 10.sp, textAlign = TextAlign.Center,
                modifier = Modifier.width(32.dp).offset(x = (x - 16.dp).coerceIn(0.dp, width - 32.dp)))
        }
    }
}

@Composable
private fun WindChart(
    rs: List<WindReading>, fc: List<WindHistory.ForecastPoint>, err: Double,
    from: Double, to: Double, now: Double, floor: Double?, note: String?,
) {
    val top = maxOf(25.0, (rs.mapNotNull { it.wgust }.maxOrNull() ?: 0.0) + 3, (fc.maxOfOrNull { it.avg } ?: 0.0) + err + 2)
    val avg = Color(0xFF4C9BFF)
    Box {
        Canvas(Modifier.fillMaxWidth().height(150.dp)) {
            val strip = 6.dp.toPx()
            val plot = size.height - strip - 2.dp.toPx()
            fun x(t: Double) = ((t - from) / (to - from)).toFloat() * size.width
            fun y(v: Double) = plot - (v / top).toFloat() * plot
            floor?.let { drawRect(Color(0x203CA951), Offset(0f, 0f), Size(size.width, y(it))) }
            if (to > now) drawRect(Color(0x0AFFFFFF), Offset(x(now), 0f), Size(size.width - x(now), plot))
            for (k in listOf(10.0, 20.0, 30.0, 40.0).filter { it < top }) drawLine(Color(0x33FFFFFF), Offset(0f, y(k)), Offset(size.width, y(k)))
            fun series(v: (WindReading) -> Double?, color: Color, width: Float) {
                val p = Path()
                var started = false
                rs.forEach { r -> v(r)?.let { if (!started) { p.moveTo(x(r.t), y(it)); started = true } else p.lineTo(x(r.t), y(it)) } }
                drawPath(p, color, style = Stroke(width))
            }
            series({ it.wgust }, Color.Gray, 1.dp.toPx())
            series({ it.wavg }, avg, 2.dp.toPx())
            for (seg in WindHistory.segments(fc)) {
                val band = Path()
                seg.forEachIndexed { i, h -> if (i == 0) band.moveTo(x(h.t), y(h.avg + err)) else band.lineTo(x(h.t), y(h.avg + err)) }
                seg.asReversed().forEach { h -> band.lineTo(x(h.t), y(maxOf(0.0, h.avg - err))) }
                band.close()
                drawPath(band, avg.copy(alpha = 0.18f))
                val line = Path()
                seg.forEachIndexed { i, h -> if (i == 0) line.moveTo(x(h.t), y(h.avg)) else line.lineTo(x(h.t), y(h.avg)) }
                drawPath(line, avg, style = Stroke(2.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(14f, 10f))))
                for (h in seg) {
                    val l = x(maxOf(now, h.t - 1800))
                    val r = x(minOf(to, h.t + 1800))
                    if (r > l) drawRect(Color(h.cls.argbOrGrey()), Offset(l, size.height - strip), Size(maxOf(1f, r - l - 1f), strip))
                }
            }
            if (now in from..to) drawLine(Color(0x80FFFFFF), Offset(x(now), 0f), Offset(x(now), plot), 1.dp.toPx())
        }
        if (note != null) {
            BoxWithConstraints(Modifier.fillMaxWidth().height(150.dp)) {
                val mid = maxWidth * (((now + to) / 2 - from) / (to - from)).toFloat()
                Text(note, color = Secondary, fontSize = 11.sp, textAlign = TextAlign.Center,
                    modifier = Modifier.width(120.dp).offset(x = (mid - 60.dp).coerceIn(0.dp, maxWidth - 120.dp), y = 60.dp))
            }
        }
    }
}

/** NOAA's highs and lows for a station, kept a day on the phone. */
private suspend fun tideTurns(context: Context, station: String, from: Double, to: Double): List<TideTurn> = withContext(Dispatchers.IO) {
    val dir = File(context.cacheDir, "tides")
    val file = File(dir, "$station-${StationWind.day(from)}.json")
    if (file.exists()) return@withContext TideTurn.noaa(file.readText())
    val url = TideSpot.noaaUrl(station, from, to) ?: return@withContext emptyList()
    val r = Net.get(url, 8000)
    val turns = if (r?.status == 200) TideTurn.noaa(r.body) else emptyList()
    if (turns.isNotEmpty()) { dir.mkdirs(); runCatching { file.writeText(r!!.body) } }
    // Offline: the newest kept copy still covers part of today.
    turns.ifEmpty {
        dir.listFiles { f -> f.name.startsWith("$station-") }?.maxByOrNull { it.name }?.let { TideTurn.noaa(it.readText()) } ?: emptyList()
    }
}

/** Every spot by region, today and tomorrow, with a line at now and the dashed "enough water" line where the spot has one (tides.js). */
@Composable
fun TidesScreen() {
    val context = LocalContext.current
    val turns = remember { mutableStateMapOf<String, List<TideTurn>>() }
    val today = Instant.now().atZone(FeedTime.hawaii).toLocalDate()
    val from = today.atStartOfDay(FeedTime.hawaii).toEpochSecond().toDouble()
    val to = today.plusDays(2).atStartOfDay(FeedTime.hawaii).toEpochSecond().toDouble()
    val now = System.currentTimeMillis() / 1000.0
    LaunchedEffect(Unit) {
        for (st in TideSpot.all.map { it.station }.distinct()) turns[st] = tideTurns(context, st, from, to)
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        TideSpot.all.map { it.region }.distinct().forEach { region ->
            item { SectionHeading(region) }
            TideSpot.all.filter { it.region == region }.forEach { spot ->
                item {
                    val ts = turns[spot.station] ?: emptyList()
                    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
                        Row(verticalAlignment = Alignment.Bottom) {
                            Text(spot.name, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                            Text(tideSummary(spot, ts, now), color = Secondary, fontSize = 12.sp)
                        }
                        if (ts.isEmpty()) Text("Tide predictions unavailable.", color = Secondary, fontSize = 12.sp)
                        else TideChart(spot, ts, from, to, now)
                    }
                }
            }
        }
        item { Text("NOAA predictions, ft above MLLW. Kept a day, so the page opens offline.", color = Secondary, fontSize = 12.sp) }
    }
}

/** "1.9 ft, rising · enough until 17:40", as the site's spot header. */
private fun tideSummary(spot: TideSpot, ts: List<TideTurn>, now: Double): String {
    val h = TideCurve.height(ts, now) ?: return ""
    val rising = (TideCurve.height(ts, now + 600) ?: h) > h
    var s = String.format(Locale.US, "%s, %s", Units.current.height(h), if (rising) "rising" else "falling")
    val enough = spot.enough
    if (enough != null) {
        TideCurve.crossings(ts, enough).firstOrNull { it.first > now }?.let { s += " · enough ${if (h >= enough) "until" else "from"} ${RunText.clock(it.first)}" }
    }
    return s
}

@Composable
private fun TideChart(spot: TideSpot, ts: List<TideTurn>, from: Double, to: Double, now: Double) {
    val pts = generateSequence(from) { it + 600 }.takeWhile { it <= to }.mapNotNull { t -> TideCurve.height(ts, t)?.let { t to it } }.toList()
    if (pts.isEmpty()) return
    val top = maxOf(3.0, pts.maxOf { it.second } + 0.4)
    val bottom = minOf(-0.3, pts.minOf { it.second } - 0.3)
    val blue = Color(0xFF4269D0)
    Canvas(Modifier.fillMaxWidth().height(110.dp).padding(top = 6.dp)) {
        fun x(t: Double) = ((t - from) / (to - from)).toFloat() * size.width
        fun y(v: Double) = size.height - ((v - bottom) / (top - bottom)).toFloat() * size.height
        val line = Path()
        pts.forEachIndexed { i, (t, h) -> if (i == 0) line.moveTo(x(t), y(h)) else line.lineTo(x(t), y(h)) }
        val area = Path().apply { addPath(line); lineTo(x(pts.last().first), size.height); lineTo(x(pts.first().first), size.height); close() }
        drawPath(area, blue.copy(alpha = 0.15f))
        drawPath(line, blue, style = Stroke(2.dp.toPx()))
        // Midnight between the two days.
        drawLine(Color(0x33FFFFFF), Offset(size.width / 2, 0f), Offset(size.width / 2, size.height))
        spot.enough?.let {
            drawLine(Color(0xFF3CA951), Offset(0f, y(it)), Offset(size.width, y(it)), 1.5.dp.toPx(),
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 8f)))
        }
        if (now in from..to) drawLine(Color.White, Offset(x(now), 0f), Offset(x(now), size.height), 1.5.dp.toPx())
    }
    Row { Text("Today", color = Secondary, fontSize = 10.sp, modifier = Modifier.weight(1f)); Text("Tomorrow", color = Secondary, fontSize = 10.sp, modifier = Modifier.weight(1f)) }
}
