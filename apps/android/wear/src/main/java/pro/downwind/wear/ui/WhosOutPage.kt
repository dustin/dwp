package pro.downwind.wear.ui

import androidx.compose.ui.platform.LocalContext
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.items
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material.Text
import kotlinx.coroutines.delay
import pro.downwind.wear.feed.EscortRow
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.OutRow
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.feed.Trust
import pro.downwind.wear.Pairing
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.RunPrefs

/**
 * Who's out, after Today's pick: everyone live now, nearest first, with an
 * arrow from here (turned by the compass when the watch has one) and how
 * far. Tap a rider for the big arrow. Polls only while on screen. Mirrors
 * apps/apple/App/WhosOut.swift.
 */
@Composable
fun WhosOutPage(me: String?, visible: Boolean) {
    DisposableEffect(visible) {
        if (visible) OutNow.start()
        onDispose { OutNow.stop() }
    }
    val out by OutNow.ui.collectAsState()
    var now by remember { mutableDoubleStateOf(System.currentTimeMillis() / 1000.0) }
    // Ages tick each second only while the page is up and settled.
    LaunchedEffect(visible) {
        while (visible) {
            now = System.currentTimeMillis() / 1000.0
            delay(1_000)
        }
    }
    var open by remember { mutableStateOf<String?>(null) }
    var asking by remember { mutableStateOf(false) }
    // Reading `out` here redraws on every poll, fix and heading change.
    val rows = out.let { OutNow.rows(now, me) }
    val shown = open?.let { id -> rows.firstOrNull { it.id == id } }
    if (open != null && asking) {
        AskScreen(open!!.substringBefore('/'), hasDestination = shown?.heading != null) { asking = false }
        return
    }
    if (open != null) {
        RiderView(open!!.substringBefore('/'), shown, out.heading, ask = { asking = true }) { open = null }
        return
    }
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 28.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text("OUT NOW", color = Secondary, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                if (out.failing) Text("Can't update", fontSize = 10.sp, color = OldColor)
            }
        }
        if (rows.isEmpty()) {
            item {
                Text(
                    if (out.polledAt == null && out.board.asOf == null) "Updating…" else "Nobody's out.",
                    fontSize = 13.sp, color = Secondary,
                )
            }
        } else if (OutNow.position() == null) {
            item { Text("Finding where you are…", fontSize = 10.sp, color = Secondary) }
        }
        items(rows, key = { it.id }) { r -> OutRowView(r, out.heading) { open = r.id } }
        val escorts = out.let { OutNow.escortRows(now) }
        if (escorts.isNotEmpty()) {
            item { Text("ESCORTS", color = Secondary, fontSize = 10.sp, fontWeight = FontWeight.SemiBold) }
            items(escorts, key = { "escort/" + it.escort.session }) { e -> EscortRowView(e) }
        }
    }
}

/** An escort (#68): its icon, title, who it's with, and how far which way. */
@Composable
internal fun EscortRowView(e: EscortRow) {
    Row(
        Modifier.fillMaxWidth().background(Color.White.copy(alpha = 0.05f), RoundedCornerShape(12.dp)).padding(6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(e.escort.icon, fontSize = 18.sp)
        Column(Modifier.weight(1f)) {
            Text(e.escort.title, fontSize = 13.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            e.escort.with?.let { Text(it, fontSize = 10.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            val where = listOfNotNull(e.bearing?.let { Geo.compass(it) }, "${OutText.age(e.age)} ago").joinToString(" · ")
            Text(where, fontSize = 10.sp, color = Secondary, maxLines = 1)
            // Its hints (Go wider, Hazard, Head here…) show during a run (#164); set here, no phone needed.
            val context = LocalContext.current
            val screen by RunPrefs.screen.collectAsState()
            val edits by RunPrefs.trustEdits.collectAsState()
            val crew by RunPrefs.crewRiders.collectAsState()
            val listed = Trust.apply(screen.trustedEscorts, edits)
            if (Trust.byCrew(listed, e.escort.name, crew, screen.trustCrews)) {
                // Trust my crews on the phone covers it.
                Text("✓ Trusted · crew", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF0A84FF),
                    modifier = Modifier.padding(top = 3.dp).padding(horizontal = 8.dp, vertical = 4.dp))
            } else {
                val trusted = Trust.has(listed, e.escort.name)
                Text(
                    if (trusted) "✓ Trusted" else "Trust hints", fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
                    color = if (trusted) Color.White else Color(0xFF0A84FF),
                    modifier = Modifier.padding(top = 3.dp)
                        .background(if (trusted) Color(0xFF0A3D7A) else Color.Transparent, RoundedCornerShape(8.dp))
                        .clickable {
                            RunPrefs.trust(e.escort.name, !trusted)
                            Pairing.tellPhone(context)
                        }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
        }
        e.meters?.let { m ->
            val d = Geo.distance(m)
            Column(horizontalAlignment = Alignment.End) {
                Text(d.first, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                Text(d.second, fontSize = 9.sp, color = Secondary)
            }
        }
    }
}

@Composable
internal fun OutRowView(r: OutRow, heading: Double?, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().alpha(if (r.faded) 0.5f else 1f)
            .background(Color.White.copy(alpha = 0.08f), RoundedCornerShape(12.dp))
            .clickable(onClick = onClick).padding(6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Pointer(r.bearing, heading, riderColor(r.rider), 28.dp)
        Column(Modifier.weight(1f)) {
            Text(r.rider.replaceFirstChar { it.uppercase() }, fontSize = 14.sp, fontWeight = FontWeight.Bold)
            Text(r.line, fontSize = 10.sp, color = Secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            r.heading?.let { Text(it, fontSize = 10.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        r.meters?.let { m ->
            val d = Geo.distance(m)
            Column(horizontalAlignment = Alignment.End) {
                Text(d.first, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                Text(d.second, fontSize = 9.sp, color = Secondary)
            }
        }
    }
}

/** One rider, big: which way and how far, where, how fast. Tap to go back. */
@Composable
private fun RiderView(rider: String, r: OutRow?, heading: Double?, ask: () -> Unit, back: () -> Unit) {
    Column(
        Modifier.fillMaxSize().clickable(onClick = back).padding(horizontal = 20.dp, vertical = 22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
    ) {
        val name = rider.replaceFirstChar { it.uppercase() }
        if (r == null) {
            Text("$name isn't out any more.", fontSize = 13.sp, textAlign = TextAlign.Center)
            return@Column
        }
        Text(name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        Text(OutText.age(r.age) + " ago", fontSize = 10.sp, color = if (r.age > 60) OldColor else Secondary)
        Pointer(r.bearing, heading, riderColor(rider), 72.dp)
        val m = r.meters
        if (m != null) {
            val d = Geo.distance(m)
            Row(verticalAlignment = Alignment.Bottom) {
                Text(d.first, fontSize = 26.sp, fontWeight = FontWeight.Bold)
                Text(" ${d.second}", fontSize = 12.sp, color = Secondary)
            }
        } else {
            Text("Finding where you are…", fontSize = 11.sp, color = Secondary)
        }
        Text(
            r.placeLine,
            fontSize = 11.sp, textAlign = TextAlign.Center,
        )
        r.heading?.let { Text(it, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center) }
        if (r.facts.isNotEmpty()) Text(r.facts, fontSize = 10.sp, color = Secondary, textAlign = TextAlign.Center)
        if (r.replayOf == null && !r.ended) AskButton(rider, ask) // #76
    }
}

/** An arrow from here toward the rider, turned by the watch's heading when it has a compass (else north-up). */
@Composable
private fun Pointer(bearing: Double?, heading: Double?, color: Color, size: Dp) {
    Box(Modifier.size(size), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            drawCircle(Color.White.copy(alpha = 0.08f))
            if (bearing == null) {
                drawCircle(color, radius = this.size.minDimension * 0.15f)
            } else {
                rotate((bearing - (heading ?: 0.0)).toFloat()) {
                    drawPath(arrowPath(Offset(center.x, center.y), this.size.width * 0.5f, this.size.height * 0.6f), color)
                }
            }
        }
        if (heading == null && bearing != null && size > 60.dp) {
            Text("N", fontSize = 9.sp, color = Secondary, modifier = Modifier.align(Alignment.TopCenter).padding(top = 2.dp))
        }
    }
}

private val palette = listOf(
    Color(0xFF3B82F6), Color(0xFFE8743B), Color(0xFF22C55E), Color(0xFFA855F7), Color(0xFFEC4899), Color(0xFF14B8A6), Color(0xFFEAB308),
)

/** The color picked for them on the phone (Rider colors), else one from the name (same hash as the Apple Watch). */
fun riderColor(rider: String): Color =
    RiderHue.of(rider, RunPrefs.riderColors.value)?.let { Color(it.argb) }
        ?: palette[rider.codePoints().toArray().fold(0) { h, c -> (h * 31 + c) % 1009 } % palette.size]
