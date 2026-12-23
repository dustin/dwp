package pro.downwind.phone

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import pro.downwind.wear.feed.ConditionsFiles
import pro.downwind.wear.feed.HeatCell
import pro.downwind.wear.feed.DownwindReplay
import pro.downwind.wear.feed.Land
import pro.downwind.wear.feed.ReplayRun
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.TrailHeatmap
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.pow

// Where people ride: the spot's trail heat map (the site's trail-heatmap.js),
// then the downwind replay (dwp #110): every hub rider's runs in a region, all
// started at once and played on one clock over the islands, as the site's
// downwind-replay.js. A median run plays in 5, 10 or 20 s; each run is a
// head with a short fading tail; it loops; drag the bar to scrub. Mirrors
// apps/apple/Phone/DownwindReplayView.swift.

/** Riders' colors as on the live map, by place in the riders list. */
private val RIDER_COLORS = listOf(0xFF3B82F6, 0xFFE8743B, 0xFF22C55E, 0xFFA855F7, 0xFFEAB308, 0xFFEC4899, 0xFF14B8A6, 0xFFF43F5E).map { Color(it) }
private val ICE = Color(0xFF9FD8FF)
/** hsl(200 − 190·i/7, 95%, 60%), as the site. */
private val SPEED_COLORS = (0 until 8).map { i -> Color.hsl((200 - 190 * i / 7.0).toFloat(), 0.95f, 0.6f) }
private const val BANDS = 5

private enum class ReplayMode(val label: String) { ONE("One color"), RIDER("Rider"), SPEED("Speed") }

/** The islands, once per process, off the main thread. */
private var islands: Land? = null

@Composable
fun DownwindReplayScreen(spot: Spot) {
    val context = LocalContext.current
    var runs by remember { mutableStateOf<List<ReplayRun>>(emptyList()) }
    var heat by remember { mutableStateOf<List<HeatCell>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var land by remember { mutableStateOf(islands) }
    // Paused until the map is mostly on screen (seen), then it plays on its own 2 s later.
    var playing by remember { mutableStateOf(false) }
    var seen by remember { mutableStateOf(false) }
    var touched by remember { mutableStateOf(false) }
    var secsPerRun by remember { mutableDoubleStateOf(10.0) }
    var mode by remember { mutableStateOf(ReplayMode.ONE) }
    var hidden by remember { mutableStateOf(setOf<String>()) }
    var simT by remember { mutableDoubleStateOf(0.0) }

    LaunchedEffect(spot) {
        cachedThenFresh(files(context, "root", ConditionsFiles.ROOT), DownwindReplay.path(spot), { DownwindReplay.runs(it) }) { runs = it }
        loading = false
    }
    LaunchedEffect(spot) {
        cachedThenFresh(files(context, "root", ConditionsFiles.ROOT), TrailHeatmap.path(spot), { TrailHeatmap.cells(it) }) { heat = it }
    }
    LaunchedEffect(Unit) {
        if (OtherRiders.riders.value.isEmpty()) OtherRiders.loadRiders(context)
        if (land == null) {
            land = withContext(Dispatchers.IO) {
                runCatching { context.assets.open("islands.json").bufferedReader().use { Land.decode(it.readText()) } }.getOrNull()
            }
            islands = land
        }
    }
    val median = remember(runs) { DownwindReplay.median(runs) }
    val longest = remember(runs) { runs.maxOfOrNull { it.duration } ?: 1.0 }
    val riders = remember(runs) { DownwindReplay.riders(runs) }
    val counts = remember(runs) { runs.groupingBy { it.rider }.eachCount() }
    val rate = median / secsPerRun
    LaunchedEffect(seen) {
        if (!seen) return@LaunchedEffect
        delay(2000)
        if (!touched) playing = true
    }
    LaunchedEffect(playing, rate, longest) {
        if (!playing) return@LaunchedEffect
        var last = -1L
        while (true) {
            withFrameNanos { now ->
                if (last >= 0) {
                    val loop = longest + 2.5 * rate
                    simT = (simT + (now - last) / 1e9 * rate) % loop
                }
                last = now
            }
        }
    }
    fun riderColor(r: String) = RIDER_COLORS[maxOf(0, riders.indexOf(r)) % RIDER_COLORS.size]

    val v = DownwindReplay.view(spot)
    val aspect = ((v.east - v.west) * cos((v.south + v.north) / 2 * PI / 180) / (v.north - v.south)).toFloat()
    BoxWithConstraints {
        // The heat map all on screen; the replay with room under it for the time bar (about 100 dp).
        val heatW: Dp = minOf(maxWidth - 32.dp, maxOf(200.dp, maxHeight - 32.dp) * aspect)
        val mapH: Dp = maxOf(200.dp, maxHeight - 32.dp - 100.dp)
        val mapW: Dp = minOf(maxWidth - 32.dp, mapH * aspect)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Heat map", fontSize = 17.sp, fontWeight = FontWeight.Bold)
            if (heat.isEmpty()) {
                Text(if (loading) "Loading…" else "No heat map yet.", color = Secondary, modifier = Modifier.padding(vertical = 40.dp))
            } else {
                Text("Every rider's runs: the brighter a spot, the more runs passed through it.", fontSize = 13.sp, color = Secondary)
                Canvas(Modifier.align(Alignment.CenterHorizontally).width(heatW).height(heatW / aspect).clip(RoundedCornerShape(10.dp))) {
                    drawBase(v, land)
                    val kx = size.width / (v.east - v.west)
                    val ky = size.height / (v.north - v.south)
                    // At least a pixel across, so the thinnest trails still show.
                    val cell = Size(maxOf((TrailHeatmap.CELL * kx).toFloat(), 1f), maxOf((TrailHeatmap.CELL * ky).toFloat(), 1f))
                    val paths = Array(TrailHeatmap.LEVELS) { Path() }
                    for (c in heat) {
                        if (c.lon < v.west || c.lon > v.east || c.lat < v.south || c.lat > v.north) continue
                        val o = Offset(((c.lon - v.west) * kx).toFloat(), ((v.north - c.lat - TrailHeatmap.CELL) * ky).toFloat())
                        paths[c.level].addRect(androidx.compose.ui.geometry.Rect(o, cell))
                    }
                    paths.forEachIndexed { level, p ->
                        val (r, g, b) = TrailHeatmap.rgb(level)
                        drawPath(p, Color(r.toFloat(), g.toFloat(), b.toFloat(), TrailHeatmap.alpha(level).toFloat()))
                    }
                }
            }
            Text("Every run at once", fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 8.dp))
            if (runs.isEmpty()) {
                Text(if (loading) "Loading the runs…" else "No runs to replay yet.", color = Secondary, modifier = Modifier.padding(vertical = 80.dp))
                return@Column
            }
            Text("${runs.size} runs, all started at once. A median run (${Math.round(median / 60)} min) plays in ${secsPerRun.toInt()} s; " +
                "the longest takes ${String.format(Locale.US, "%.1f", longest / median)}× as long.", fontSize = 13.sp, color = Secondary)
            val t = simT
            Canvas(Modifier.align(Alignment.CenterHorizontally).width(mapW).height(mapW / aspect).clip(RoundedCornerShape(10.dp))
                .onGloballyPositioned { c ->
                    if (!seen && c.size.height > 0 && c.boundsInWindow().height >= 0.75f * c.size.height) seen = true
                }) {
                val kx = size.width / (v.east - v.west)
                val ky = size.height / (v.north - v.south)
                fun x(lon: Double) = ((lon - v.west) * kx).toFloat()
                fun y(lat: Double) = ((v.north - lat) * ky).toFloat()
                drawBase(v, land)
                // One path per color and band, so a frame is a few strokes.
                val span = 1.5 * rate
                val tails = HashMap<Color, Array<Path>>()
                val heads = HashMap<Color, Path>()
                val cores = ArrayList<Offset>()
                for (r in runs) {
                    if (r.rider in hidden) continue
                    val h = r.at(t) ?: continue
                    val c = when (mode) {
                        ReplayMode.ONE -> ICE
                        ReplayMode.RIDER -> riderColor(r.rider)
                        ReplayMode.SPEED -> SPEED_COLORS[DownwindReplay.speedStep(h.v)]
                    }
                    val paths = tails.getOrPut(c) { Array(BANDS) { Path() } }
                    var px = x(h.lon)
                    var py = y(h.lat)
                    val head = Offset(px, py)
                    var j = h.i
                    for (b in 0 until BANDS) {
                        val t0 = t - span * (b + 1) / BANDS
                        paths[b].moveTo(px, py)
                        while (j >= 0 && r.t[j] > t0) {
                            val qx = x(r.lon[j])
                            val qy = y(r.lat[j])
                            if (abs(qx - px) + abs(qy - py) >= 3 * density) { paths[b].lineTo(qx, qy); px = qx; py = qy }
                            j--
                        }
                    }
                    heads.getOrPut(c) { Path() }.addOval(androidx.compose.ui.geometry.Rect(head, 4.dp.toPx()))
                    cores += head
                }
                for ((c, paths) in tails) paths.forEachIndexed { b, p ->
                    val a = 0.45 * (1 - b.toDouble() / BANDS).pow(2) + 0.04
                    drawPath(p, c.copy(alpha = a.toFloat()), style = Stroke(1.6.dp.toPx()))
                }
                for ((c, p) in heads) drawPath(p, c.copy(alpha = 0.3f))
                for (o in cores) drawCircle(Color.White, 1.4.dp.toPx(), o)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                val m = (t / 60).toInt()
                Text(String.format(Locale.US, "%d:%02d", m / 60, m % 60), fontSize = 20.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
                val shown = runs.count { it.rider !in hidden }
                Text("  ${runs.count { it.rider !in hidden && t < it.duration }} of $shown still out", fontSize = 13.sp, color = Secondary)
                Spacer(Modifier.weight(1f))
                Text(if (playing) "Pause" else "Play", color = MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                    modifier = Modifier.clickable {
                        touched = true
                        if (!playing && simT >= longest) simT = 0.0
                        playing = !playing
                    }.padding(8.dp))
            }
            Slider(value = t.coerceIn(0.0, longest).toFloat(), valueRange = 0f..longest.toFloat(), onValueChange = {
                touched = true
                playing = false
                simT = it.toDouble()
            })
            Pills(listOf(5.0, 10.0, 20.0).map { it to "${it.toInt()} s" }, secsPerRun) { secsPerRun = it }
            Pills(ReplayMode.entries.map { it to it.label }, mode) { mode = it }
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                riders.forEach { r ->
                    val on = r !in hidden
                    Row(verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.background(if (on) CardHigh else Card, RoundedCornerShape(50))
                            .clickable { hidden = if (on) hidden + r else hidden - r }.padding(horizontal = 10.dp, vertical = 5.dp)) {
                        Box(Modifier.size(8.dp).background(riderColor(r).copy(alpha = if (on) 1f else 0.4f), CircleShape))
                        Text(" ${OtherRiders.name(r)} ${counts[r] ?: 0}", fontSize = 12.sp, color = if (on) Color.White else Secondary)
                    }
                }
            }
        }
    }
}

/** The ocean, then the islands in view. */
private fun DrawScope.drawBase(v: DownwindReplay.View, land: Land?) {
    val kx = size.width / (v.east - v.west)
    val ky = size.height / (v.north - v.south)
    fun x(lon: Double) = ((lon - v.west) * kx).toFloat()
    fun y(lat: Double) = ((v.north - lat) * ky).toFloat()
    drawRect(Color(0xFF0D1C2E))
    val l = land ?: return
    val p = Path()
    for (r in l.rings) {
        var lo = 180.0; var hi = -180.0; var s = 90.0; var n = -90.0
        for (i in 0 until r.size - 1 step 2) {
            lo = minOf(lo, r[i]); hi = maxOf(hi, r[i]); s = minOf(s, r[i + 1]); n = maxOf(n, r[i + 1])
        }
        if (hi < v.west || lo > v.east || n < v.south || s > v.north) continue
        p.moveTo(x(r[0]), y(r[1]))
        for (i in 2 until r.size - 1 step 2) p.lineTo(x(r[i]), y(r[i + 1]))
        p.close()
    }
    drawPath(p, Color(0xFF383838))
}

@Composable
private fun <T> Pills(options: List<Pair<T, String>>, value: T, pick: (T) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        options.forEach { (o, label) ->
            Text(label, textAlign = TextAlign.Center, fontSize = 14.sp,
                color = if (o == value) Color.White else Secondary,
                modifier = Modifier.weight(1f).background(if (o == value) CardHigh else Card, RoundedCornerShape(8.dp))
                    .clickable { pick(o) }.padding(vertical = 7.dp))
        }
    }
}
