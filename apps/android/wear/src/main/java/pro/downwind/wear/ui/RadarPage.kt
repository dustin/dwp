package pro.downwind.wear.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.rotary.onRotaryScrollEvent
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.feed.Radar
import pro.downwind.wear.feed.RunNow

/**
 * The radar page (mockup "Nearby riders during a run"): you in the middle,
 * each rider nearby where they are as you look (turned by the compass),
 * rings scaled to the nearest three; old positions dim, then go hollow
 * with their age; riders past the outer ring sit on it with their
 * distance. Scroll (crown) for who's out nearby. Mirrors RadarView in
 * apps/apple/Shared/Nearby.swift.
 */
@Composable
fun RadarPage(n: RunNow, active: Boolean) {
    // The crown or bezel scrolls it (a wet screen won't swipe): this page
    // takes rotary input while it's the one on screen.
    val scroll = rememberScrollState()
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    LaunchedEffect(active) { if (active) runCatching { focus.requestFocus() } }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val h = maxHeight
        Column(
            Modifier.fillMaxSize()
                .onRotaryScrollEvent { e -> scope.launch { scroll.animateScrollBy(e.verticalScrollPixels) }; true }
                .focusRequester(focus).focusable()
                .verticalScroll(scroll),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(Modifier.fillMaxWidth().height(h).padding(horizontal = 18.dp, vertical = 20.dp)) {
                RadarDial(n, Modifier.fillMaxSize())
            }
            Column(Modifier.padding(horizontal = 14.dp).padding(bottom = 36.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                n.nearby.forEach { r -> OutRowView(r, n.heading) {} }
                n.escorts.forEach { e -> EscortRowView(e) }
            }
        }
    }
}

@Composable
private fun RadarDial(n: RunNow, modifier: Modifier) {
    val riders = Radar.riders(n.nearby)
    val outer = Radar.outer(riders)
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Canvas(Modifier.weight(1f).fillMaxWidth()) {
            val r = size.minDimension / 2 - 8.dp.toPx()
            val c = center
            drawCircle(Color.White.copy(alpha = 0.25f), r, c, style = Stroke(1.dp.toPx()))
            drawCircle(Color.White.copy(alpha = 0.18f), r / 2, c, style = Stroke(1.dp.toPx()))
            val label = android.graphics.Paint().apply {
                color = android.graphics.Color.GRAY
                textSize = 9.sp.toPx()
                isAntiAlias = true
                textAlign = android.graphics.Paint.Align.CENTER
            }
            drawContext.canvas.nativeCanvas.apply {
                drawText(Radar.label(outer), c.x + r * 0.72f, c.y - r * 0.72f, label)
                drawText(Radar.label(outer / 2), c.x + r * 0.36f + 10.dp.toPx(), c.y - r * 0.36f, label)
            }
            // North: the N rides the ring to where north is as you look (the dots
            // are turned the same way); at the top only without a compass.
            val north = Math.toRadians(Radar.turn(0.0, n.heading))
            val nr = r + 2.dp.toPx()
            val nPaint = android.graphics.Paint(label).apply { color = android.graphics.Color.RED; isFakeBoldText = true }
            drawContext.canvas.nativeCanvas.drawText(
                "N", c.x + (nr * Math.sin(north)).toFloat(), c.y - (nr * Math.cos(north)).toFloat() + 3.dp.toPx(), nPaint,
            )
            drawPath(arrowPath(c, 12.dp.toPx(), 15.dp.toPx()), Color.White)
            // Escorts (#68): their icon, placed like a rider, under the riders.
            val icon = android.graphics.Paint().apply {
                textSize = 15.sp.toPx()
                isAntiAlias = true
                textAlign = android.graphics.Paint.Align.CENTER
            }
            n.escorts.forEach { e ->
                val m = e.meters ?: return@forEach
                val b = e.bearing ?: return@forEach
                val d = Radar.dot(m, b, n.heading, outer)
                val p = Offset(c.x + (d.x * r).toFloat(), c.y + (d.y * r).toFloat())
                icon.alpha = if (e.age > Radar.HOLLOW_AFTER) 128 else 255
                drawContext.canvas.nativeCanvas.apply {
                    drawText(e.escort.icon, p.x, p.y + 5.dp.toPx(), icon)
                    if (d.edge) Geo.distance(m).let { drawText("${it.first} ${it.second}", p.x, p.y + 17.dp.toPx(), label) }
                }
            }
            // Pins dropped this run (#216), like escorts: placed, not setting the rings; the last one numbered.
            n.pins.forEach { pin ->
                val m = pin.meters ?: return@forEach
                val b = pin.bearing ?: return@forEach
                val d = Radar.dot(m, b, n.heading, outer)
                val p = Offset(c.x + (d.x * r).toFloat(), c.y + (d.y * r).toFloat())
                icon.alpha = 255
                drawContext.canvas.nativeCanvas.apply {
                    drawText("📍", p.x, p.y + 5.dp.toPx(), icon)
                    when {
                        d.edge -> Geo.distance(m).let { drawText("${it.first} ${it.second}", p.x, p.y + 17.dp.toPx(), label) }
                        pin == n.pins.last() -> drawText("${pin.n}", p.x, p.y + 17.dp.toPx(), label)
                    }
                }
            }
            riders.reversed().forEach { row ->
                val m = row.meters ?: return@forEach
                val b = row.bearing ?: return@forEach
                val d = Radar.dot(m, b, n.heading, outer)
                val p = Offset(c.x + (d.x * r).toFloat(), c.y + (d.y * r).toFloat())
                val color = riderColor(row.rider)
                val hollow = row.age > Radar.HOLLOW_AFTER
                val dot = 9.dp.toPx()
                val alpha = if (row.age > Radar.DIM_AFTER && !hollow) 0.6f else 1f
                if (hollow) drawCircle(color, dot, p, style = Stroke(2.dp.toPx()))
                else drawCircle(color.copy(alpha = alpha), dot, p)
                val letter = android.graphics.Paint().apply {
                    this.color = if (hollow) color.toArgbInt() else android.graphics.Color.WHITE
                    textSize = 10.sp.toPx()
                    isFakeBoldText = true
                    isAntiAlias = true
                    textAlign = android.graphics.Paint.Align.CENTER
                }
                drawContext.canvas.nativeCanvas.apply {
                    drawText(row.rider.take(1).uppercase(), p.x, p.y + 3.5.dp.toPx(), letter)
                    val under = when {
                        d.edge -> Geo.distance(m).let { "${it.first} ${it.second}" }
                        hollow -> OutText.age(row.age)
                        else -> null
                    }
                    if (under != null) drawText(under, p.x, p.y + dot + 9.dp.toPx(), label)
                }
            }
        }
        val first = riders.firstOrNull()
        val footer = when {
            n.nearbyFailing && n.nearbyAt != null -> "Can't update · ${OutText.age(n.now - n.nearbyAt!!)}"
            first?.meters != null -> Geo.distance(first.meters!!).let {
                "${first.rider} ${it.first} ${it.second} · ${OutText.age(first.age)}"
            }
            n.nearbyAt == null -> if (n.nearbyFailing) "Can't update" else "Looking…"
            else -> "Nobody near"
        }
        Text(footer, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, textAlign = TextAlign.Center,
            color = if (n.nearbyFailing) OldColor else Color.White)
    }
}

private fun Color.toArgbInt(): Int =
    android.graphics.Color.argb((alpha * 255).toInt(), (red * 255).toInt(), (green * 255).toInt(), (blue * 255).toInt())

/**
 * The radar alone, for the run's stack of pages (#202): the crown moves
 * between pages now, so who's out has its own page under it.
 */
@Composable
fun RadarOnly(n: RunNow) {
    Box(Modifier.fillMaxSize().padding(horizontal = 18.dp, vertical = 20.dp)) {
        RadarDial(n, Modifier.fillMaxSize())
    }
}

/** Under the radar: who's out nearby, then the escorts, as many as fit, nearest first. */
@Composable
fun WhosOutRunPage(n: RunNow) {
    Column(
        Modifier.fillMaxSize().padding(horizontal = 20.dp, vertical = 26.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text("Who's out", fontSize = 10.sp, color = Color(0xFF9AA3AD))
        if (n.nearby.isEmpty() && n.escorts.isEmpty()) {
            Text("Nobody else out nearby", fontSize = 12.sp, color = Color(0xFF9AA3AD))
        }
        n.nearby.take(4).forEach { r -> OutRowView(r, n.heading) {} }
        if (n.nearby.size > 4) Text("+${n.nearby.size - 4} more", fontSize = 10.sp, color = Color(0xFF9AA3AD))
        n.escorts.take(2).forEach { e -> EscortRowView(e) }
    }
}
