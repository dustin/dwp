package pro.downwind.phone

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.FillLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.EscortTrail
import pro.downwind.wear.feed.escortsShown
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.LiveTrails
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.feed.Routes
import pro.downwind.wear.feed.RunText
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.RunPrefs
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToInt
import pro.downwind.wear.feed.Units

// Everyone live on one map, like downwind.pro/live.html
// (web/lib/components/live-map.js) and the iPhone's LiveMap.swift: each
// rider's whole trail in their color, broken where the device had no fix,
// a dot at the head (faded after a minute without signal), and a card each
// with speed, max of the last 5 min, heart rate, distance and time out,
// and how far and which way they are from you. Tap a card for that
// rider's live session page (LiveRun.kt, #104; while recording it
// centers the map on them); the arrow opens the big
// arrow page. Your own position comes from
// the phone and never leaves it. Polling and the trails are OutNow's
// (apps/android/shared), the data LiveTrails.kt.
//
// Routes (#160, runs/routes.json) can be drawn too (#169): the corridor
// lightly shaded between dashed edges, the start and finish areas. Off
// unless asked for (Show routes in the panel); kept between visits. The
// panel's Show routes shows only while a route is in the map's view (#231).
//
// Escorts (#68, Escort.kt): an icon with a short grey dashed tail, and
// their own cards under the riders'. Anyone can become one from the bar
// at the top of the panel.

/** Satellite imagery (Esri World Imagery, no key), like the site's satellite map. */
internal val SATELLITE_STYLE = """
{
  "version": 8,
  "sources": {
    "imagery": {
      "type": "raster",
      "tiles": ["https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"],
      "tileSize": 256,
      "maxzoom": 19,
      "attribution": "Imagery © Esri, Maxar, Earthstar Geographics"
    }
  },
  "layers": [{"id": "imagery", "type": "raster", "source": "imagery"}]
}
""".trimIndent()

internal fun hex(c: Color): String = String.format("#%06X", c.toArgb() and 0xFFFFFF)

private val hst = ZoneId.of("Pacific/Honolulu")
private val clock get() = DateTimeFormatter.ofPattern(Units.current.clockPattern, Locale.US).withZone(hst)
private val dayClock get() = DateTimeFormatter.ofPattern(Units.current.dateTimePattern, Locale.US).withZone(hst)

private fun at(f: DateTimeFormatter, t: Double): String = f.format(Instant.ofEpochMilli((t * 1000).toLong()))

/** The trails as GeoJSON lines and the heads (and me) as points. */
private fun geojson(trails: List<LiveTrails.Trail>, now: Double, me: Pair<Double, Double>?): Pair<String, String> {
    val lines = buildJsonObject {
        put("type", "FeatureCollection")
        putJsonArray("features") {
            for (t in trails) for (line in t.lines) add(
                buildJsonObject {
                    put("type", "Feature")
                    putJsonObject("properties") { put("color", hex(RiderColor.of(t.rider))) }
                    putJsonObject("geometry") {
                        put("type", "LineString")
                        put("coordinates", JsonArray(line.map { p -> buildJsonArray { add(JsonPrimitive(p.lon)); add(JsonPrimitive(p.lat)) } }))
                    }
                },
            )
        }
    }
    val points = buildJsonObject {
        put("type", "FeatureCollection")
        putJsonArray("features") {
            for (t in trails) {
                val p = t.points.lastOrNull() ?: continue
                add(
                    buildJsonObject {
                        put("type", "Feature")
                        val urgent = t.message?.urgent == true
                        putJsonObject("properties") {
                            put("color", if (urgent) "#FF3B30" else hex(RiderColor.of(t.rider)))
                            put("opacity", if (!urgent && (t.finished || now - p.t > LiveTrails.QUIET)) 0.55 else 1.0)
                            put("off", t.offCourse) // off the route they picked (#170)
                            // their map emoji inside a bigger dot; "!" asking for help
                            markOf(t)?.let { put("mark", "mark-$it") }
                        }
                        putJsonObject("geometry") {
                            put("type", "Point")
                            putJsonArray("coordinates") { add(JsonPrimitive(p.lon)); add(JsonPrimitive(p.lat)) }
                        }
                    },
                )
            }
            if (me != null) add(
                buildJsonObject {
                    put("type", "Feature")
                    putJsonObject("properties") {
                        put("color", "#0A84FF")
                        put("opacity", 1.0)
                        put("me", true)
                    }
                    putJsonObject("geometry") {
                        put("type", "Point")
                        putJsonArray("coordinates") { add(JsonPrimitive(me.second)); add(JsonPrimitive(me.first)) }
                    }
                },
            )
        }
    }
    return lines.toString() to points.toString()
}

/** A circle of r meters around (lat, lon) as a ring of [lon, lat]s. */
private fun circle(lat: Double, lon: Double, r: Double, n: Int = 48): JsonArray {
    val k = kotlin.math.cos(Math.toRadians(lat))
    return buildJsonArray {
        for (i in 0..n) {
            val a = 2 * Math.PI * i / n
            add(buildJsonArray {
                add(JsonPrimitive(lon + r * kotlin.math.sin(a) / (111_320 * k)))
                add(JsonPrimitive(lat + r * kotlin.math.cos(a) / 110_540))
            })
        }
    }
}

/**
 * The routes as GeoJSON (#169), as live.html draws them: kind area (the corridor), edge (each edge) and spot
 * (the start and finish areas, with end start or finish).
 */
internal fun routesJson(routes: List<Routes.Route>): String = buildJsonObject {
    put("type", "FeatureCollection")
    putJsonArray("features") {
        fun ll(pts: List<List<Double>>) = pts.map { p -> buildJsonArray { add(JsonPrimitive(p[1])); add(JsonPrimitive(p[0])) } }
        fun feature(kind: String, type: String, coords: JsonArray, end: String? = null) = add(
            buildJsonObject {
                put("type", "Feature")
                putJsonObject("properties") { put("kind", kind); if (end != null) put("end", end) }
                putJsonObject("geometry") { put("type", type); put("coordinates", coords) }
            },
        )
        for (r in routes) {
            if (r.left.isEmpty() || r.right.isEmpty()) continue
            val left = ll(r.left)
            val right = ll(r.right)
            feature("area", "Polygon", JsonArray(listOf(JsonArray(left + right.reversed() + left.first()))))
            feature("edge", "LineString", JsonArray(left))
            feature("edge", "LineString", JsonArray(right))
            for ((end, s) in listOf("start" to r.start, "finish" to r.finish)) {
                feature("spot", "Polygon", JsonArray(listOf(circle(s.lat, s.lon, if (s.r > 0) s.r else 200.0))), end)
            }
        }
    }
}.toString()

/** Escorts' tails as GeoJSON lines and their heads as points with an icon name. */
private fun escortJson(escorts: List<EscortTrail>, mine: String? = null, me: Pair<Double, Double>? = null): Pair<String, String> {
    val lines = buildJsonObject {
        put("type", "FeatureCollection")
        putJsonArray("features") {
            for (e in escorts) for (line in e.lines) add(
                buildJsonObject {
                    put("type", "Feature")
                    putJsonObject("properties") {}
                    putJsonObject("geometry") {
                        put("type", "LineString")
                        put("coordinates", JsonArray(line.map { p -> buildJsonArray { add(JsonPrimitive(p.lon)); add(JsonPrimitive(p.lat)) } }))
                    }
                },
            )
        }
    }
    val heads = buildJsonObject {
        put("type", "FeatureCollection")
        putJsonArray("features") {
            for (e in escorts) {
                // Its placed hints (#164): a hazard, a place to head for.
                for (h in e.escort.hints) {
                    if (!h.showable) continue
                    val lat = h.lat ?: continue
                    val lon = h.lon ?: continue
                    add(
                        buildJsonObject {
                            put("type", "Feature")
                            putJsonObject("properties") { put("icon", "escort-" + h.symbol) }
                            putJsonObject("geometry") {
                                put("type", "Point")
                                putJsonArray("coordinates") { add(JsonPrimitive(lon)); add(JsonPrimitive(lat)) }
                            }
                        },
                    )
                }
                // Your own escort sits where this phone is, in place of the blue dot.
                val p = (if (e.escort.session == mine) me else null)
                    ?: e.points.lastOrNull()?.let { it.lat to it.lon } ?: continue
                add(
                    buildJsonObject {
                        put("type", "Feature")
                        putJsonObject("properties") { put("icon", "escort-" + e.escort.icon) }
                        putJsonObject("geometry") {
                            put("type", "Point")
                            putJsonArray("coordinates") { add(JsonPrimitive(p.second)); add(JsonPrimitive(p.first)) }
                        }
                    },
                )
            }
        }
    }
    return lines.toString() to heads.toString()
}

/** What shows inside a rider's dot: "!" asking for help, else their map emoji. */
internal fun markOf(t: LiveTrails.Trail): String? = if (t.message?.urgent == true) "!" else t.emoji

/** An emoji as a map icon (the style has no glyphs for text). */
/** A rider's mark for inside their dot: no shadow, and "!" in bold white. */
internal fun markBitmap(mark: String, px: Int): android.graphics.Bitmap {
    val b = android.graphics.Bitmap.createBitmap(px, px, android.graphics.Bitmap.Config.ARGB_8888)
    val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        textSize = px * 0.85f
        textAlign = android.graphics.Paint.Align.CENTER
        color = android.graphics.Color.WHITE
        typeface = android.graphics.Typeface.DEFAULT_BOLD
    }
    android.graphics.Canvas(b).drawText(mark, px / 2f, px / 2f - (paint.descent() + paint.ascent()) / 2, paint)
    return b
}

internal fun emojiBitmap(emoji: String, px: Int): android.graphics.Bitmap {
    val b = android.graphics.Bitmap.createBitmap(px, px, android.graphics.Bitmap.Config.ARGB_8888)
    val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        textSize = px * 0.8f
        textAlign = android.graphics.Paint.Align.CENTER
        setShadowLayer(px * 0.08f, 0f, 0f, android.graphics.Color.BLACK)
    }
    android.graphics.Canvas(b).drawText(emoji, px / 2f, px / 2f - (paint.descent() + paint.ascent()) / 2, paint)
    return b
}

@Composable
fun LiveMapScreen(focus: String? = null, openRun: ((rider: String) -> Unit)? = null, openRider: (rider: String, session: String) -> Unit) {
    val context = LocalContext.current
    val out by OutNow.ui.collectAsState()
    var tick by remember { mutableDoubleStateOf(System.currentTimeMillis() / 1000.0) }
    LaunchedEffect(Unit) {
        while (true) {
            tick = System.currentTimeMillis() / 1000.0
            delay(1_000)
        }
    }
    // Where you are needs location; the map works without it.
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        OutNow.stop()
        OutNow.start()
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        // Polls only while the map is on screen.
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) OutNow.start() else if (e == Lifecycle.Event.ON_PAUSE) OutNow.stop()
        }
        lifecycle.addObserver(obs)
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) OutNow.start()
        if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            ask.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
        }
        onDispose {
            lifecycle.removeObserver(obs)
            OutNow.stop()
        }
    }
    // The server's clock, counted up since the last poll (as the web page does).
    val now = (out.trails.asOf ?: tick) + (out.polledAt?.let { tick - it / 1000.0 } ?: 0.0)
    val trails = out.trails.shown
    val escorts = out.trails.escortsShown
    val me = OutNow.position()
    val escortUi by Escort.ui.collectAsState()
    // Escorting: you show as your escort icon, not the blue dot as well.
    val mine = if (escortUi.on) Escort.session else null
    val mineShown = mine != null && escorts.any { it.escort.session == mine }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var fitted by remember { mutableStateOf(false) }
    val prefs = remember { context.getSharedPreferences("liveMap", android.content.Context.MODE_PRIVATE) }
    var routesOn by remember { mutableStateOf(prefs.getBoolean("routes", false)) }
    // The copy in memory at first (nothing read from disk while drawing), then the cached or fetched one.
    var routes by remember { mutableStateOf(Routes.last?.routes ?: emptyList()) }
    // The cached copy (the app reads it at start), so Show routes knows whether a route is in view while off.
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) { Routes.load(SiteFiles(context.applicationContext.cacheDir)) }?.let { routes = it.routes }
    }
    // What the map shows as of the camera's last stop: Show routes is there only while a route is in it (#231).
    var shown by remember { mutableStateOf<LatLngBounds?>(null) }
    DisposableEffect(map) {
        val m = map
        val idle = MapLibreMap.OnCameraIdleListener { shown = m?.projection?.visibleRegion?.latLngBounds }
        m?.addOnCameraIdleListener(idle)
        idle.onCameraIdle()
        onDispose { m?.removeOnCameraIdleListener(idle) }
    }
    val routesInView = shown?.let { v -> routes.any { routeIn(it, v) } } == true

    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            MapLibreView(Modifier.fillMaxSize()) { m -> map = m }
            val isAdmin by Runs.get(context).isAdmin.collectAsState()
            val adminData by AdminStore.data.collectAsState()
            LaunchedEffect(isAdmin) { if (isAdmin) AdminStore.refresh(context) }
            val escorting = Escort.ui.collectAsState().value.on
            // Push off stops Need help alerts too: an admin watching the map must see it.
            val pushOff = isAdmin && adminData?.push?.off == true
            if (pushOff || escorting) {
                Column(Modifier.align(Alignment.TopCenter).padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (pushOff) PushOffBanner(adminData?.push?.since)
                    // How the escort's last message is doing, over the map for a while (#171).
                    if (escorting) SendBanner(escorts.firstOrNull { it.escort.session == Escort.session }?.escort, now)
                }
            }
            val m = map
            LaunchedEffect(m, routesOn, routes) {
                val style = m?.style ?: return@LaunchedEffect
                (style.getSource("routes") as? GeoJsonSource)?.setGeoJson(routesJson(if (routesOn) routes else emptyList()))
            }
            LaunchedEffect(m, trails, escorts, me, mine, now.toLong() / 5) {
                val style = m?.style ?: return@LaunchedEffect
                val (lines, points) = geojson(trails, now, if (mineShown) null else me)
                (style.getSource("trails") as? GeoJsonSource)?.setGeoJson(lines)
                (style.getSource("heads") as? GeoJsonSource)?.setGeoJson(points)
                // Each escort's icon as a map image, made the first time it shows.
                val px = (28 * context.resources.displayMetrics.density).toInt()
                (escorts.map { it.escort.icon } + escorts.flatMap { e -> e.escort.hints.filter { it.lat != null }.map { it.symbol } }).distinct().forEach { i ->
                    if (style.getImage("escort-$i") == null) style.addImage("escort-$i", emojiBitmap(i, px))
                }
                // Riders' map emoji (and "!"), smaller, to sit inside their dots.
                val small = (15 * context.resources.displayMetrics.density).toInt()
                trails.mapNotNull(::markOf).distinct().forEach { i ->
                    if (style.getImage("mark-$i") == null) style.addImage("mark-$i", markBitmap(i, small))
                }
                val (tails, heads) = escortJson(escorts, mine, me)
                (style.getSource("escort-tails") as? GeoJsonSource)?.setGeoJson(tails)
                (style.getSource("escorts") as? GeoJsonSource)?.setGeoJson(heads)
                val on = focus?.let { f -> trails.firstOrNull { it.rider.equals(f, ignoreCase = true) } }?.points?.lastOrNull()
                if (!fitted && on != null) {
                    // A tapped alert: centered on that rider.
                    fitted = true
                    runCatching { m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(on.lat, on.lon), 14.0)) }
                } else if (!fitted && trails.isNotEmpty()) {
                    fitted = true
                    val all = trails.flatMap { it.points }
                    if (all.size > 1) {
                        val b = LatLngBounds.Builder()
                        all.forEach { b.include(LatLng(it.lat, it.lon)) }
                        runCatching { m.moveCamera(CameraUpdateFactory.newLatLngBounds(b.build(), 80)) }
                    }
                }
            }
        }
        Panel(trails, escorts, now, me, out.failing, out.polledAt, out.heading, openRun, openRider, routesOn, routesInView, {
            routesOn = !routesOn
            prefs.edit().putBoolean("routes", routesOn).apply()
        }) { lat, lon ->
            map?.animateCamera(CameraUpdateFactory.newLatLngZoom(LatLng(lat, lon), 14.0))
        }
    }
}

/** A route's corridor or ends overlap the map's view (#231). */
internal fun routeIn(r: Routes.Route, v: LatLngBounds): Boolean {
    val pts = r.left + r.right + listOf(listOf(r.start.lat, r.start.lon), listOf(r.finish.lat, r.finish.lon))
    if (pts.isEmpty()) return false
    return pts.minOf { it[0] } <= v.latitudeNorth && pts.maxOf { it[0] } >= v.latitudeSouth &&
        pts.minOf { it[1] } <= v.longitudeEast && pts.maxOf { it[1] } >= v.longitudeWest
}

/** The courses' layers (#169), fed by the "routes" source with routesJson: under everything else on a map. */
internal fun addRouteLayers(style: Style) {
    style.addSource(GeoJsonSource("routes", """{"type":"FeatureCollection","features":[]}"""))
    style.addLayer(
        FillLayer("route-area", "routes").withFilter(Expression.eq(Expression.get("kind"), "area")).withProperties(
            PropertyFactory.fillColor("#FACC15"), PropertyFactory.fillOpacity(0.1f),
        ),
    )
    val spotColor = Expression.match(Expression.get("end"), Expression.literal("#F8FAFC"), Expression.stop("start", "#22C55E"))
    style.addLayer(
        FillLayer("route-spots", "routes").withFilter(Expression.eq(Expression.get("kind"), "spot")).withProperties(
            PropertyFactory.fillColor(spotColor), PropertyFactory.fillOpacity(0.18f),
        ),
    )
    style.addLayer(
        LineLayer("route-spot-rims", "routes").withFilter(Expression.eq(Expression.get("kind"), "spot")).withProperties(
            PropertyFactory.lineColor(spotColor), PropertyFactory.lineWidth(1.5f), PropertyFactory.lineOpacity(0.8f),
        ),
    )
    style.addLayer(
        LineLayer("route-edges", "routes").withFilter(Expression.eq(Expression.get("kind"), "edge")).withProperties(
            PropertyFactory.lineColor("#FACC15"), PropertyFactory.lineWidth(2f), PropertyFactory.lineOpacity(0.85f),
            PropertyFactory.lineDasharray(arrayOf(3f, 2f)), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        ),
    )
}

/** The live map's MapLibre map: the trail and head layers on SatelliteMap. */
@Composable
private fun MapLibreView(modifier: Modifier, ready: (MapLibreMap) -> Unit) {
    SatelliteMap(modifier) { m, style ->
        addRouteLayers(style) // under everything else (#169)
        style.addSource(GeoJsonSource("trails", """{"type":"FeatureCollection","features":[]}"""))
        style.addSource(GeoJsonSource("heads", """{"type":"FeatureCollection","features":[]}"""))
        style.addSource(GeoJsonSource("escort-tails", """{"type":"FeatureCollection","features":[]}"""))
        style.addSource(GeoJsonSource("escorts", """{"type":"FeatureCollection","features":[]}"""))
        style.addLayer(
            LineLayer("trails-casing", "trails").withProperties(
                PropertyFactory.lineColor("#000000"), PropertyFactory.lineOpacity(0.35f), PropertyFactory.lineWidth(6f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
            ),
        )
        style.addLayer(
            LineLayer("trails-line", "trails").withProperties(
                PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3.5f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
            ),
        )
        style.addLayer(
            LineLayer("escort-tails-line", "escort-tails").withProperties(
                PropertyFactory.lineColor("#CBD5E1"), PropertyFactory.lineOpacity(0.8f), PropertyFactory.lineWidth(2.5f),
                PropertyFactory.lineDasharray(arrayOf(2f, 1.5f)),
            ),
        )
        style.addLayer(
            SymbolLayer("escorts-icon", "escorts").withProperties(
                PropertyFactory.iconImage(Expression.get("icon")), PropertyFactory.iconAllowOverlap(true),
                PropertyFactory.iconIgnorePlacement(true),
            ),
        )
        // An escort placing a Hazard or Head here (#164): the tap is the place.
        m.addOnMapClickListener { ll ->
            val m = Escort.ui.value.placing ?: return@addOnMapClickListener false
            Escort.send(m, ll.latitude to ll.longitude)
            true
        }
        style.addLayer(
            CircleLayer("heads-off", "heads").withProperties(
                PropertyFactory.circleRadius(Expression.switchCase(Expression.has("mark"), Expression.literal(17f), Expression.literal(12f))),
                PropertyFactory.circleOpacity(0f),
                PropertyFactory.circleStrokeColor("#FF9500"), PropertyFactory.circleStrokeWidth(3f),
            ).withFilter(Expression.eq(Expression.get("off"), true)),
        )
        style.addLayer(
            CircleLayer("heads-dot", "heads").withProperties(
                PropertyFactory.circleColor(Expression.get("color")),
                PropertyFactory.circleRadius(Expression.switchCase(Expression.has("mark"), Expression.literal(12f), Expression.literal(7f))),
                PropertyFactory.circleOpacity(Expression.get("opacity")),
                PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(2f),
            ),
        )
        style.addLayer(
            SymbolLayer("heads-mark", "heads").withFilter(Expression.has("mark")).withProperties(
                PropertyFactory.iconImage(Expression.get("mark")), PropertyFactory.iconAllowOverlap(true),
                PropertyFactory.iconIgnorePlacement(true), PropertyFactory.iconOpacity(Expression.get("opacity")),
            ),
        )
        ready(m)
    }
}

/**
 * A MapLibre map with the satellite style, kept in step with the screen's
 * lifecycle; setup adds its sources and layers once the style is in.
 * gestures false: a picture of the map that the screen's own touch handling sits over.
 */
@Composable
internal fun SatelliteMap(modifier: Modifier, gestures: Boolean = true, setup: (MapLibreMap, Style) -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val view = remember {
        MapLibre.getInstance(context)
        MapView(context).apply {
            onCreate(Bundle())
            getMapAsync { m ->
                m.cameraPosition = CameraPosition.Builder().target(LatLng(20.85, -156.45)).zoom(9.5).build()
                m.uiSettings.isRotateGesturesEnabled = false
                m.uiSettings.isTiltGesturesEnabled = false
                if (!gestures) m.uiSettings.setAllGesturesEnabled(false)
                m.setStyle(Style.Builder().fromJson(SATELLITE_STYLE)) { style -> setup(m, style) }
            }
        }
    }
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_START -> view.onStart()
                Lifecycle.Event.ON_RESUME -> view.onResume()
                Lifecycle.Event.ON_PAUSE -> view.onPause()
                Lifecycle.Event.ON_STOP -> view.onStop()
                else -> {}
            }
        }
        lifecycle.addObserver(obs)
        onDispose {
            lifecycle.removeObserver(obs)
            view.onPause()
            view.onStop()
            view.onDestroy()
        }
    }
    AndroidView(factory = { view }, modifier = modifier)
}

@Composable
private fun Panel(
    trails: List<LiveTrails.Trail>,
    escorts: List<EscortTrail>,
    now: Double,
    me: Pair<Double, Double>?,
    failing: Boolean,
    polledAt: Long?,
    heading: Double?,
    openRun: ((rider: String) -> Unit)?,
    openRider: (rider: String, session: String) -> Unit,
    routesOn: Boolean,
    routesInView: Boolean,
    toggleRoutes: () -> Unit,
    goTo: (Double, Double) -> Unit,
) {
    // The riders and the escort's messages open as dialogs, one at a time, so the panel stays two lines (Dustin 2026-12-24).
    val e by Escort.ui.collectAsState()
    val escorting = e.on
    var ridersOpen by remember { mutableStateOf(false) }
    var messagesOpen by remember { mutableStateOf(false) }
    val mine = escorts.firstOrNull { it.escort.session == Escort.session }
    Column(Modifier.fillMaxWidth().background(Color(0xFF111113)).padding(horizontal = 12.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Live", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            Text(
                if (failing) "Can't reach the live feed, retrying"
                else "${if (trails.isEmpty()) "none" else trails.size.toString()} live" +
                    (polledAt?.let { " · updated ${OutText.age(System.currentTimeMillis() / 1000.0 - it / 1000.0)} ago" } ?: ""),
                fontSize = 13.sp, color = if (failing) OldColor else Secondary,
                modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            if (routesInView) Text(
                if (routesOn) "Hide routes" else "Show routes", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = Color(0xFFFACC15),
                modifier = Modifier.clickable(onClick = toggleRoutes).padding(horizontal = 6.dp, vertical = 4.dp),
            )
        }
        EscortBar(trails)
        Row(Modifier.fillMaxWidth().padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (escorting) {
                androidx.compose.material3.Button(onClick = { messagesOpen = true }, modifier = Modifier.weight(1f)) { Text("💬 Messages") }
            }
            androidx.compose.material3.OutlinedButton(onClick = { ridersOpen = true }, modifier = Modifier.weight(1f)) {
                Text(if (trails.isEmpty()) "👥 Riders" else "👥 Riders (${trails.size})")
            }
        }
    }
    if (messagesOpen) MessagesDialog(e.info?.riders ?: emptyList(), e, mine?.escort) { messagesOpen = false }
    if (ridersOpen) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { ridersOpen = false },
            title = { Text("Riders") },
            text = {
                LazyColumn(Modifier.heightIn(max = 480.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (escorting) {
                        val with = trails.filter { t -> e.info?.riders.orEmpty().any { it.equals(t.rider, ignoreCase = true) } }
                        if (with.isNotEmpty()) item { RiderStrip(with, mine?.points?.lastOrNull(), now) }
                    }
                    if (trails.isEmpty()) {
                        item {
                            Text(
                                if (polledAt == null) "Updating…" else "Nobody's live right now. This fills in when someone starts a run with the Downwind Pro app.",
                                fontSize = 13.sp, color = Secondary,
                            )
                        }
                    }
                    items(trails, key = { "${it.rider}/${it.session}" }) { t -> // a replay can sit beside the same rider's real run
                        val st = t.stats(now) ?: return@items
                        RiderCard(t, st, me, heading, openRun, openRider) { lat, lon -> ridersOpen = false; goTo(lat, lon) }
                    }
                    // Not yourself: your own escort is the panel's line.
                    val others = escorts.filterNot { it.escort.session == Escort.session }
                    if (others.isNotEmpty()) {
                        item { Text("ESCORTS", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Secondary, modifier = Modifier.padding(top = 4.dp)) }
                        items(others, key = { "escort/" + it.escort.session }) { x -> EscortCard(x, now, me) { lat, lon -> ridersOpen = false; goTo(lat, lon) } }
                    }
                }
            },
            confirmButton = { androidx.compose.material3.TextButton(onClick = { ridersOpen = false }) { Text("Done") } },
        )
    }
}

@Composable
private fun RiderCard(
    t: LiveTrails.Trail,
    st: LiveTrails.Stats,
    me: Pair<Double, Double>?,
    heading: Double?,
    openRun: ((rider: String) -> Unit)?,
    openRider: (rider: String, session: String) -> Unit,
    goTo: (Double, Double) -> Unit,
) {
    val color = RiderColor.of(t.rider)
    val bearing = me?.let { Geo.bearing(it.first, it.second, st.last.lat, st.last.lon) }
    Row(
        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(8.dp)).clickable { if (openRun != null) openRun(t.rider) else goTo(st.last.lat, st.last.lon) }.padding(8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(4.dp).size(width = 4.dp, height = 64.dp).background(color, RoundedCornerShape(2.dp)))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text((t.emoji?.let { "$it " } ?: "") + t.rider, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                // The foil last, so it's what gives way when the line is full (#60).
                Text(
                    listOfNotNull(t.spot?.let { s -> Spot.entries.firstOrNull { it.file == s }?.label }, whenLine(t, st), t.foil).joinToString(" · "),
                    fontSize = 12.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            t.route?.offWords?.takeIf { t.offCourse }?.let {
                Text("⚠ $it", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFFFF9500), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            t.place(st.speed, OutNow.beaches)?.let { Text(it, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            t.heading?.let { Text(it, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            // Five equal columns, each a number over its unit: never wrapped.
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                val u = Units.current
                Num(st.speed?.let { u.speedNum(it * 3.6) }, u.speedLabel)
                Num(st.max5?.let { u.speedNum(it * 3.6) }, "max 5′")
                Num(st.hr?.toString(), "bpm")
                Num(Units.fixed(u.distanceOf(st.meters), 1), u.distanceLabel)
                Num(RunText.duration(st.seconds), "time")
            }
            if (me != null && bearing != null) {
                val km = Geo.meters(me.first, me.second, st.last.lat, st.last.lon) / 1000
                Text(
                    String.format(Locale.US, "%.1f km %s (%d°) of you", km, Compass.name(bearing.roundToInt()), bearing.roundToInt()),
                    fontSize = 12.sp, color = Secondary,
                )
            }
            if (t.isReplay) {
                Text(
                    "▶ Replay of " + (t.replayOf?.takeIf { it > 0 }?.let { at(dayClock, it) } ?: "an earlier run"),
                    fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFFFFD60A),
                )
            }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(44.dp).clickable { openRider(t.rider, t.session) }) {
                Pointer(bearing, heading, color, Modifier.fillMaxSize())
            }
            if (!t.isReplay) ArrivalBell(t.rider, showMinutes = true) // #75
        }
    }
}

@Composable
private fun EscortCard(e: EscortTrail, now: Double, me: Pair<Double, Double>?, goTo: (Double, Double) -> Unit) {
    val p = e.points.last()
    Row(
        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(8.dp)).clickable { goTo(p.lat, p.lon) }.padding(8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(e.escort.icon, fontSize = 24.sp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(e.escort.title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val place = pro.downwind.wear.feed.Beach.describe(p.lat, p.lon, null, false, OutNow.beaches).first
            Text(
                listOfNotNull(place.ifEmpty { null }, "${OutText.age(maxOf(0.0, now - p.t))} ago").joinToString(" · "),
                fontSize = 12.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            e.escort.with?.let { Text(it, fontSize = 12.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            if (me != null) {
                val b = Geo.bearing(me.first, me.second, p.lat, p.lon)
                val d = Geo.distance(Geo.meters(me.first, me.second, p.lat, p.lon))
                Text("${d.first} ${d.second} ${Geo.compass(b)} of you", fontSize = 12.sp, color = Secondary)
            }
        }
        // Shared by someone in your crews: its messages reach you during a run.
        val crew by RunPrefs.crewRiders.collectAsState()
        if (e.escort.name.lowercase() in crew) {
            Text("Crew", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF0A84FF),
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp))
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Num(v: String?, unit: String) {
    Column(Modifier.weight(1f)) {
        Text(v ?: "–", fontSize = 16.sp, fontWeight = FontWeight.Bold, maxLines = 1)
        Text(unit, fontSize = 11.sp, color = Secondary, maxLines = 1)
    }
}

private fun whenLine(t: LiveTrails.Trail, st: LiveTrails.Stats): String {
    if (t.state == "quiet") return "${OutText.age(st.age)} ago"
    if (t.finished) return at(clock, t.ended ?: st.last.t)
    return if (st.age > LiveTrails.QUIET) "no signal for ${OutText.age(st.age)}" else "${OutText.age(st.age)} ago"
}
