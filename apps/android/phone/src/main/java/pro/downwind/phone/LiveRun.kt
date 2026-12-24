package pro.downwind.phone

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.DestinationOverrides
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.LiveFeed
import pro.downwind.wear.feed.LiveMessage
import pro.downwind.wear.feed.LiveTrails
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.feed.Routes
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.record.OutNow
import java.util.Locale

// One live session (dwp #104), opened by tapping a rider's card on the
// Live map: the track so far with a dashed line to where they're headed,
// how far they've come and have to go, when they'll get there, their
// latest message and their speed so far. Everything comes from the live
// feed (OutNow), polled while the page shows. Once the run ends the page
// says so; the run itself shows on the rider's pages once it's imported.
// Mirrors the iPhone's LiveRun.swift.

/** The live feed polled while this is on screen (the Live tab's map does the same). */
@Composable
private fun PollLive() {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) OutNow.start() else if (e == Lifecycle.Event.ON_PAUSE) OutNow.stop()
        }
        lifecycle.addObserver(obs)
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) OutNow.start()
        onDispose {
            lifecycle.removeObserver(obs)
            OutNow.stop()
        }
    }
}

/** The server's clock, counted up each second since the last poll (as the live map does). */
@Composable
private fun liveNow(asOf: Double?, polledAt: Long?): Double {
    var tick by remember { mutableDoubleStateOf(System.currentTimeMillis() / 1000.0) }
    LaunchedEffect(Unit) {
        while (true) {
            tick = System.currentTimeMillis() / 1000.0
            delay(1_000)
        }
    }
    return (asOf ?: tick) + (polledAt?.let { tick - it / 1000.0 } ?: 0.0)
}

@Composable
fun LiveRunScreen(rider: String, fullMap: () -> Unit) {
    PollLive()
    val out by OutNow.ui.collectAsState()
    val now = liveNow(out.trails.asOf, out.polledAt)
    val t = out.trails.riders[rider]
    val st = t?.stats(now)
    if (t == null || st == null) {
        Text("${rider.replaceFirstChar { it.uppercase() }} isn't out any more. Their run shows on their page once it's imported.",
            color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    val speeds = remember(t.points.size, t.session) { t.speedSeries() }
    var picking by remember { mutableStateOf(false) }
    if (picking) DestinationPickDialog(t) { picking = false }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Box(Modifier.fillMaxWidth().height(260.dp)) {
            LiveTrackMap(t, interactive = false, onTap = fullMap, modifier = Modifier.fillMaxSize())
            LiveReadout(t, st, Modifier.align(Alignment.BottomStart).padding(8.dp))
            TextButton(onClick = fullMap, modifier = Modifier.align(Alignment.TopEnd)) {
                Text("⤢", color = Color.White, fontSize = 18.sp,
                    modifier = Modifier.background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(16.dp)).padding(horizontal = 8.dp))
            }
        }
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(LiveRunText.title(t), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f, fill = false))
                if (t.picked) YourGuessTag()
                LiveBadge(t)
            }
            Text(LiveRunText.started(t, st), color = Secondary, fontSize = 13.sp)
            t.place(st.speed, OutNow.beaches)?.let { Text(it, fontSize = 15.sp) }
            if (!t.finished) DestinationRow(t) { picking = true }
            GlanceGrid(LiveRunText.cards(t, st, now))
            t.message?.let { m ->
                SectionHeading("Message")
                Text(
                    LiveRunText.said(m), fontWeight = FontWeight.SemiBold, color = if (m.urgent) BadColor else Color.White,
                    modifier = Modifier.fillMaxWidth()
                        .background(if (m.urgent) BadColor.copy(alpha = 0.18f) else Color(0x33F59E0B), RoundedCornerShape(10.dp))
                        .padding(10.dp),
                )
            }
            if (speeds.size > 1) {
                SectionHeading("Speed so far")
                SpeedSoFar(speeds, RiderColor.of(t.rider), Modifier.fillMaxWidth().height(110.dp))
            }
            if (t.finished) {
                Text(
                    if (t.isReplay) "This replay has ended."
                    else "This run has ended. It shows on ${t.rider.replaceFirstChar { it.uppercase() }}'s pages once it's imported.",
                    color = Secondary, fontSize = 13.sp,
                )
            }
        }
    }
}

/** The live session's map full screen: pinch, rotate, Whole run, with the numbers at the bottom. */
@Composable
fun LiveRunMapScreen(rider: String, back: () -> Unit) {
    PollLive()
    val out by OutNow.ui.collectAsState()
    val now = liveNow(out.trails.asOf, out.polledAt)
    val t = out.trails.riders[rider]
    var recenter by remember { mutableIntStateOf(0) }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        if (t != null) LiveTrackMap(t, interactive = true, recenter = recenter, modifier = Modifier.fillMaxSize())
        Row(Modifier.align(Alignment.TopStart).fillMaxWidth().background(Color.Black.copy(alpha = 0.75f)).padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = back) { Text("‹", fontSize = 26.sp, color = Color.White) }
            Text(t?.let { LiveRunText.title(it) } ?: rider.replaceFirstChar { it.uppercase() },
                fontWeight = FontWeight.SemiBold, maxLines = 1, modifier = Modifier.weight(1f))
            t?.let { LiveBadge(it) }
            TextButton(onClick = { recenter++ }) { Text("Whole run") }
        }
        val st = t?.stats(now)
        if (t != null && st != null) {
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.75f))
                .padding(horizontal = 12.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(LiveRunText.cards(t, st, now).take(4).joinToString(" · ") { "${it.first} ${it.second}" }, fontSize = 14.sp)
                LiveReadout(t, st, Modifier)
            }
        }
    }
}

private val GuessColor = Color(0xFFFFD60A)

private fun cap(s: String) = s.replaceFirstChar { it.uppercase() }

/** YOUR GUESS beside a destination this phone picked (#136). */
@Composable
private fun YourGuessTag() {
    Text("YOUR GUESS", fontSize = 10.sp, fontWeight = FontWeight.Bold, color = Color.Black,
        modifier = Modifier.background(GuessColor, RoundedCornerShape(5.dp)).padding(horizontal = 5.dp, vertical = 1.dp))
}

/** "→ Kanahā · 3.2 km · 25 min   Change"; with this phone's own pick, what the rider set and a way back to it (#136). */
@Composable
private fun DestinationRow(t: LiveTrails.Trail, change: () -> Unit) {
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(LiveFeed.Eta.text(t.destination, t.eta) ?: "No destination", fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, modifier = Modifier.weight(1f))
            TextButton(onClick = change) { Text(if (t.destination == null) "Set" else "Change") }
        }
        if (t.picked) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("${cap(t.rider)} set ${t.ridersDestination?.name ?: "none"} · ", color = Secondary, fontSize = 13.sp)
                TextButton(onClick = { OutNow.pick(null, t.rider) }) { Text("Use ${cap(t.rider)}'s", fontSize = 13.sp) }
            }
        }
    }
}

/** Where's Walter going? This phone's own pick of a rider's destination for this run (#136): beaches the way they're heading first, the rider's own marked. Only this phone sees it. */
@Composable
private fun DestinationPickDialog(t: LiveTrails.Trail, close: () -> Unit) {
    val name = cap(t.rider)
    val own = t.ridersDestination
    val choices = remember(t.session, t.points.size / 10) {
        DestinationOverrides.choices(t, OutNow.beaches).filter { it.beach.name != own?.name }
    }
    fun choose(d: Destination?) {
        OutNow.pick(d, t.rider)
        close()
    }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Where's $name going?") },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                Text("Only you see this. $name and everyone else still see ${own?.name ?: "no destination"}.",
                    fontSize = 14.sp, color = Secondary, modifier = Modifier.padding(bottom = 8.dp))
                PickRow(own?.name ?: "None", if (own == null) "$name hasn't set one" else "$name's pick", !t.picked) { choose(null) }
                for (c in choices) {
                    val (n, unit) = Geo.distance(c.meters)
                    PickRow(c.beach.name, "$n $unit" + if (c.ahead) "" else " back",
                        t.picked && t.destination?.name == c.beach.name) { choose(Destination(c.beach)) }
                }
                Text("Beaches ahead of them first, by distance. Lasts for this run.", fontSize = 12.sp, color = Secondary,
                    modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } },
    )
}

@Composable
private fun PickRow(name: String, note: String, chosen: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(name, fontSize = 16.sp, color = Color.White)
        Spacer(Modifier.weight(1f))
        if (chosen) Text("✓  ", color = GuessColor, fontSize = 16.sp)
        Text(note, fontSize = 13.sp, color = Secondary)
    }
}

/** LIVE in red while they're out; REPLAY or FINISHED after. */
@Composable
private fun LiveBadge(t: LiveTrails.Trail) {
    val (text, bg) = when {
        t.isReplay -> "REPLAY" to Color(0xFFFFD60A)
        t.finished -> "FINISHED" to Color(0xFF6B6B70)
        else -> "LIVE" to Color(0xFFE03131)
    }
    Text(text, fontSize = 10.sp, fontWeight = FontWeight.Bold, color = if (t.isReplay) Color.Black else Color.White,
        modifier = Modifier.background(bg, RoundedCornerShape(5.dp)).padding(horizontal = 6.dp, vertical = 1.dp))
}

/** "Updated 12s ago · 24.8 km/h · 147 bpm" over the map. */
@Composable
private fun LiveReadout(t: LiveTrails.Trail, st: LiveTrails.Stats, modifier: Modifier) {
    val quiet = !t.finished && st.age > LiveTrails.QUIET
    Text(
        listOfNotNull(
            if (quiet) "No signal for ${OutText.age(st.age)}" else "Updated ${OutText.age(st.age)} ago",
            if (t.finished) null else st.speed?.let { String.format(Locale.US, "%.1f km/h", it * 3.6) },
            st.hr?.let { "$it bpm" },
        ).joinToString(" · "),
        fontSize = 12.sp, color = if (quiet) OldColor else Color.White,
        modifier = modifier.background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(8.dp)).padding(horizontal = 8.dp, vertical = 4.dp),
    )
}

/** Speed so far (m/s in, km/h drawn), in the rider's color. */
@Composable
private fun SpeedSoFar(speeds: List<Pair<Double, Double>>, color: Color, modifier: Modifier) {
    val t0 = speeds.first().first
    val t1 = speeds.last().first
    val top = (speeds.maxOf { it.second } * 3.6).coerceAtLeast(1.0)
    Canvas(modifier.background(Card, RoundedCornerShape(10.dp)).padding(8.dp)) {
        val w = size.width
        val h = size.height
        val path = Path()
        speeds.forEachIndexed { i, (t, v) ->
            val x = ((t - t0) / (t1 - t0).coerceAtLeast(1.0) * w).toFloat()
            val y = (h - v * 3.6 / top * h).toFloat()
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        drawPath(path, color, style = Stroke(width = 3f))
    }
}

/**
 * The track so far in the rider's color, broken where they had no fix, a dot
 * where they are and, while they're out, a dashed line to where they're
 * headed. Framed on the first fix and on Whole run; a still map (the page's)
 * reframes as the track grows.
 */
@Composable
private fun LiveTrackMap(t: LiveTrails.Trail, interactive: Boolean, modifier: Modifier, onTap: () -> Unit = {}, recenter: Int = 0) {
    val context = LocalContext.current
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    val color = hex(RiderColor.of(t.rider))
    // Courses (#169): the one this rider follows always, every one when the live map shows them.
    val routesOn = remember { context.getSharedPreferences("liveMap", android.content.Context.MODE_PRIVATE).getBoolean("routes", false) }
    var routes by remember { mutableStateOf(Routes.last?.routes ?: emptyList()) }
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) { Routes.load(SiteFiles(context.applicationContext.cacheDir)) }?.let { routes = it.routes }
    }
    LaunchedEffect(map, routes, t.route?.id) {
        val style = map?.style ?: return@LaunchedEffect
        (style.getSource("routes") as? GeoJsonSource)?.setGeoJson(routesJson(routes.filter { routesOn || it.route == t.route?.id }))
    }
    Box(modifier) {
        SatelliteMap(Modifier.fillMaxSize(), gestures = interactive) { m, style ->
            addRouteLayers(style)
            for (id in listOf("trail", "own-line", "own", "dest-line", "dest", "head")) style.addSource(GeoJsonSource(id, EMPTY))
            style.addLayer(LineLayer("trail-casing", "trail").withProperties(
                PropertyFactory.lineColor("#000000"), PropertyFactory.lineOpacity(0.35f), PropertyFactory.lineWidth(6f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
            style.addLayer(LineLayer("trail-line", "trail").withProperties(
                PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3.5f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
            // The rider's own destination, faded, when this phone picked another (#136).
            style.addLayer(LineLayer("own-dash", "own-line").withProperties(
                PropertyFactory.lineColor("#FFFFFF"), PropertyFactory.lineOpacity(0.3f), PropertyFactory.lineWidth(2f),
                PropertyFactory.lineDasharray(arrayOf(2.5f, 2f))))
            style.addLayer(CircleLayer("own-dot", "own").withProperties(
                PropertyFactory.circleColor("#2B8A3E"), PropertyFactory.circleRadius(5f), PropertyFactory.circleOpacity(0.45f),
                PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(1.5f)))
            // Yellow when it's this phone's pick.
            style.addLayer(LineLayer("dest-dash", "dest-line").withProperties(
                PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineOpacity(0.85f), PropertyFactory.lineWidth(2f),
                PropertyFactory.lineDasharray(arrayOf(2.5f, 2f))))
            style.addLayer(CircleLayer("dest-dot", "dest").withProperties(
                PropertyFactory.circleColor(Expression.get("color")), PropertyFactory.circleRadius(5f),
                PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(1.5f)))
            style.addLayer(CircleLayer("head-dot", "head").withProperties(
                PropertyFactory.circleColor(Expression.get("color")), PropertyFactory.circleRadius(8f),
                PropertyFactory.circleOpacity(Expression.get("opacity")),
                PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(2.5f)))
            map = m
        }
        // The page's map takes no touches itself: a tap opens it full screen.
        if (!interactive) Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { onTap() } })
    }
    var framed by remember { mutableStateOf(-1) }
    LaunchedEffect(map, t, recenter) {
        val m = map ?: return@LaunchedEffect
        val style = m.style ?: return@LaunchedEffect
        val last = t.points.lastOrNull() ?: return@LaunchedEffect
        val dest = t.destination?.takeIf { !t.finished }
        (style.getSource("trail") as? GeoJsonSource)?.setGeoJson(geo(t.lines.map { line ->
            feature(lineOf(line.map { it.lat to it.lon }), mapOf("color" to color))
        }))
        val own = t.ridersDestination?.takeIf { t.picked && !t.finished && it != dest }
        (style.getSource("own-line") as? GeoJsonSource)?.setGeoJson(geo(listOfNotNull(own?.let {
            feature(lineOf(listOf(last.lat to last.lon, it.lat to it.lon)))
        })))
        (style.getSource("own") as? GeoJsonSource)?.setGeoJson(geo(listOfNotNull(own?.let { feature(pointOf(it.lat, it.lon)) })))
        val destColor = mapOf("color" to if (t.picked) "#FFD60A" else "#FFFFFF")
        (style.getSource("dest-line") as? GeoJsonSource)?.setGeoJson(geo(listOfNotNull(dest?.let {
            feature(lineOf(listOf(last.lat to last.lon, it.lat to it.lon)), destColor)
        })))
        (style.getSource("dest") as? GeoJsonSource)?.setGeoJson(geo(listOfNotNull(dest?.let {
            feature(pointOf(it.lat, it.lon), mapOf("color" to if (t.picked) "#FFD60A" else "#2B8A3E"))
        })))
        val head = if (t.message?.urgent == true) "#E03131" else color
        (style.getSource("head") as? GeoJsonSource)?.setGeoJson(geo(listOf(
            feature(pointOf(last.lat, last.lon), mapOf("color" to head), opacity = if (t.finished) 0.6 else 1.0))))
        // Interactive: framed once and on Whole run, so pinching sticks. The page's: every update.
        if (!interactive || framed != recenter) {
            framed = recenter
            val all = t.points.map { it.lat to it.lon } + listOfNotNull(dest?.let { it.lat to it.lon })
            if (all.size > 1) {
                val b = LatLngBounds.Builder()
                all.forEach { b.include(LatLng(it.first, it.second)) }
                val pad = (32 * context.resources.displayMetrics.density).toInt()
                runCatching { m.moveCamera(CameraUpdateFactory.newLatLngBounds(b.build(), pad)) }
            } else {
                runCatching { m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(last.lat, last.lon), 14.0)) }
            }
        }
    }
}

private const val EMPTY = """{"type":"FeatureCollection","features":[]}"""

private fun lineOf(points: List<Pair<Double, Double>>) = buildJsonObject {
    put("type", "LineString")
    putJsonArray("coordinates") { points.forEach { (lat, lon) -> add(buildJsonArray { add(JsonPrimitive(lon)); add(JsonPrimitive(lat)) }) } }
}

private fun pointOf(lat: Double, lon: Double) = buildJsonObject {
    put("type", "Point")
    putJsonArray("coordinates") { add(JsonPrimitive(lon)); add(JsonPrimitive(lat)) }
}

private fun feature(geometry: JsonObject, props: Map<String, String> = emptyMap(), opacity: Double? = null) =
    buildJsonObject {
        put("type", "Feature")
        put("geometry", geometry)
        putJsonObject("properties") {
            props.forEach { (k, v) -> put(k, v) }
            opacity?.let { put("opacity", it) }
        }
    }

private fun geo(features: List<JsonObject>): String = buildJsonObject {
    put("type", "FeatureCollection")
    putJsonArray("features") { features.forEach { add(it) } }
}.toString()

object LiveRunText {
    /** "Maliko → Kanahā", or the rider's name with neither known. */
    fun title(t: LiveTrails.Trail): String {
        val parts = listOfNotNull(t.spot?.let { s -> Spot.entries.firstOrNull { it.file == s }?.label }, t.destination?.name)
        return if (parts.isEmpty()) t.rider.replaceFirstChar { it.uppercase() } else parts.joinToString(" → ")
    }

    /** "Started 13:31 · on the water 31:05 · F4 Hammerhead 593". */
    fun started(t: LiveTrails.Trail, st: LiveTrails.Stats): String {
        val start = t.started ?: t.points.firstOrNull()?.t ?: st.last.t
        val length = if (t.finished) "ended " + RunText.clock(t.ended ?: st.last.t) else "on the water " + RunText.duration(st.seconds)
        return listOfNotNull("Started " + RunText.clock(start), length, t.foil).joinToString(" · ")
    }

    /** So far, to go, ETA; speed now, average, max of the last 5 min, heart rate. */
    fun cards(t: LiveTrails.Trail, st: LiveTrails.Stats, now: Double): List<Pair<String, String>> = buildList {
        add("So far" to String.format(Locale.US, "%.1f km", st.meters / 1000))
        val e = t.eta
        if (!t.finished && e != null) {
            add("To go" to String.format(Locale.US, "%.1f km", e.km))
            e.minutes?.let { add("ETA" to RunText.clock(now + it * 60.0)) }
        }
        if (!t.finished) st.speed?.let { add("Speed" to String.format(Locale.US, "%.1f km/h", it * 3.6)) }
        if (st.seconds > 0) add("Avg" to String.format(Locale.US, "%.1f km/h", st.meters / st.seconds * 3.6))
        st.max5?.let { add("Max 5′" to String.format(Locale.US, "%.1f km/h", it * 3.6)) }
        st.hr?.let { add("HR" to "$it") }
    }

    /** "Going to be a while · 13:58". */
    fun said(m: LiveMessage): String = "${m.text} · ${RunText.clock(m.t)}"
}
