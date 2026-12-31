package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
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
import pro.downwind.wear.feed.RiderSummary
import pro.downwind.wear.feed.RunList
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.RunsOnOneClock
import pro.downwind.wear.feed.RunsSideBySide
import pro.downwind.wear.feed.ComparedGear
import pro.downwind.wear.record.RunPrefs
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import pro.downwind.wear.feed.SharedCourse
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.SiteRider
import pro.downwind.wear.feed.Track
import pro.downwind.wear.feed.TrackPoint
import pro.downwind.wear.feed.VersusRecord
import pro.downwind.wear.feed.VersusRow
import pro.downwind.wear.feed.VersusSide
import java.time.YearMonth
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Units

// Other riders' runs in the app (dwp #108): rode together and compare (two
// tracks on one map, one scrub, who's ahead, at a glance side by side),
// the run page's "Compare with…", and Versus from You. Other riders' files
// come from the CDN like your own, cached; their opt-outs (runs/riders.csv
// versus, compare, together) are kept. Mirrors apps/apple/Phone/CompareViews.swift.

/** Other riders' lists, summaries and tracks, cached first. */
object OtherRiders {
    private val ridersState = MutableStateFlow<List<SiteRider>>(emptyList())
    val riders: StateFlow<List<SiteRider>> = ridersState.asStateFlow()
    private val runsState = MutableStateFlow<Map<String, List<RunSummary>>>(emptyMap())
    val runs: StateFlow<Map<String, List<RunSummary>>> = runsState.asStateFlow()
    private val summariesState = MutableStateFlow<Map<String, RiderSummary>>(emptyMap())
    val summaries: StateFlow<Map<String, RiderSummary>> = summariesState.asStateFlow()

    /** A file's cached copy at once, then the CDN's if it changed. */
    private suspend fun <T> get(context: Context, path: String, parse: (String) -> T, take: (T) -> Unit) {
        val f = RiderRuns.files(context)
        withContext(Dispatchers.Default) { f.cached(path)?.let { parse(it.text) } }?.let(take)
        f.refresh(path)?.let { c -> take(withContext(Dispatchers.Default) { parse(c.text) }) }
    }

    suspend fun loadRiders(context: Context) = get(context, SiteFiles.RIDERS, { SiteRider.list(it) }) { ridersState.value = it }

    suspend fun load(context: Context, rider: String) {
        get(context, SiteFiles.runs(rider), { RunList.fromCsv(it) }) { l -> runsState.update { it + (rider to l) } }
        get(context, SiteFiles.summary(rider), { RiderSummary.fromJson(it) }) { s -> summariesState.update { it + (rider to s) } }
    }

    suspend fun track(context: Context, rider: String, id: String, take: (List<TrackPoint>) -> Unit) =
        get(context, SiteFiles.track(rider, id), { Track.fromCsv(it) }, take)

    /** A run of rider's, from your own list or theirs. */
    fun run(rider: String, id: String): RunSummary? {
        val mine = RiderRuns.ui.value
        return if (rider == mine.rider) mine.runs.firstOrNull { it.id == id } else runsState.value[rider]?.firstOrNull { it.id == id }
    }

    fun name(rider: String): String =
        if (rider == RiderRuns.ui.value.rider) "You"
        else ridersState.value.firstOrNull { it.rider == rider }?.name ?: rider
}

/** Blue for you, orange for the first other rider, as on the site; then more. */
private val COLORS = listOf("#4c9bff", "#e8743b", "#3ca951", "#a463f2", "#eab308", "#ec4899", "#14b8a6", "#f43f5e")
private fun colorOf(i: Int) = Color(android.graphics.Color.parseColor(COLORS[i % COLORS.size]))

private fun lineOf(points: List<TrackPoint>): JsonObject = buildJsonObject {
    put("type", "LineString")
    put("coordinates", JsonArray(points.map { p -> buildJsonArray { add(JsonPrimitive(p.lon)); add(JsonPrimitive(p.lat)) } }))
}

private fun pointOf(lat: Double, lon: Double): JsonObject = buildJsonObject {
    put("type", "Point")
    putJsonArray("coordinates") { add(JsonPrimitive(lon)); add(JsonPrimitive(lat)) }
}

private fun featureOf(geometry: JsonObject, color: String): JsonObject = buildJsonObject {
    put("type", "Feature")
    putJsonObject("properties") { put("color", color) }
    put("geometry", geometry)
}

private fun collectionOf(features: List<JsonObject>): String = buildJsonObject {
    put("type", "FeatureCollection")
    put("features", JsonArray(features))
}.toString()

/** Each run as "rider/id": on the time of day when they rode together, from each one's start when compared. */
@Composable
fun CompareScreen(runs: List<String>, together: Boolean) {
    val context = LocalContext.current
    val pairs = runs.map { it.substringBefore('/') to it.substringAfter('/') }
    val tracks = remember(runs) { mutableStateMapOf<String, List<TrackPoint>>() }
    val others by OtherRiders.runs.collectAsState()
    val mine by RiderRuns.ui.collectAsState()
    val ridersList by OtherRiders.riders.collectAsState()
    var f by remember(runs) { mutableStateOf(1f) }
    LaunchedEffect(runs) {
        if (OtherRiders.riders.value.isEmpty()) OtherRiders.loadRiders(context)
        for ((r, _) in pairs) if (r != RiderRuns.ui.value.rider && OtherRiders.runs.value[r] == null) OtherRiders.load(context, r)
        for ((r, id) in pairs) OtherRiders.track(context, r, id) { tracks["$r/$id"] = it }
    }
    val clock = RunsOnOneClock(runs.map { tracks[it] ?: emptyList() }, together)
    val c = clock.clock(f.toDouble())
    // Read so the names and rows follow the lists as they load.
    val summaries = remember(others, mine, ridersList) { pairs.mapNotNull { (r, id) -> OtherRiders.run(r, id) } }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var statsShown by rememberSaveable { mutableStateOf(true) }
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Hiding the stats hands the map the rest of the screen (dwp #223).
        Box(Modifier.fillMaxWidth().then(if (statsShown) Modifier.height(300.dp) else Modifier.weight(1f))) {
            SatelliteMap(Modifier.fillMaxSize()) { m, style ->
                style.addSource(GeoJsonSource("tracks", collectionOf(emptyList())))
                style.addSource(GeoJsonSource("dots", collectionOf(emptyList())))
                style.addLayer(LineLayer("tracks-line", "tracks").withProperties(
                    PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3f), PropertyFactory.lineOpacity(0.85f),
                    PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
                style.addLayer(CircleLayer("dots-dot", "dots").withProperties(
                    PropertyFactory.circleColor(Expression.get("color")), PropertyFactory.circleRadius(7f),
                    PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(2f)))
                map = m
            }
        }
        LaunchedEffect(map, clock.tracks) {
            val m = map ?: return@LaunchedEffect
            val style = m.style ?: return@LaunchedEffect
            (style.getSource("tracks") as? GeoJsonSource)?.setGeoJson(collectionOf(clock.tracks.mapIndexedNotNull { i, t ->
                if (t.size < 2) null else featureOf(lineOf(if (t.size > 1500) List(1500) { t[it * t.size / 1500] } else t), COLORS[i % COLORS.size])
            }))
            val all = clock.tracks.flatten()
            if (all.size > 1) {
                val b = LatLngBounds.Builder()
                all.forEach { b.include(LatLng(it.lat, it.lon)) }
                runCatching { m.moveCamera(CameraUpdateFactory.newLatLngBounds(b.build(), (32 * context.resources.displayMetrics.density).toInt())) }
            }
        }
        LaunchedEffect(map, c, clock.tracks) {
            val style = map?.style ?: return@LaunchedEffect
            (style.getSource("dots") as? GeoJsonSource)?.setGeoJson(collectionOf(clock.tracks.indices.mapNotNull { i ->
                clock.at(i, c)?.let { featureOf(pointOf(it.lat, it.lon), COLORS[i % COLORS.size]) }
            }))
        }
        Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(readout(clock, c, pairs, together), fontWeight = FontWeight.SemiBold)
            Slider(f, { f = it })
            Row(verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    pairs.forEachIndexed { i, _ ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(8.dp).background(colorOf(i), CircleShape))
                            Text(runLabel(pairs, i, together), fontSize = 12.sp, modifier = Modifier.padding(start = 4.dp))
                        }
                    }
                }
                Text(
                    if (statsShown) "Hide stats ▾" else "Show stats ▴",
                    color = MaterialTheme.colorScheme.primary,
                    fontSize = 12.sp,
                    modifier = Modifier.clickable { statsShown = !statsShown }.padding(start = 12.dp, top = 6.dp, bottom = 6.dp),
                )
            }
        }
        if (statsShown) {
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (summaries.size == pairs.size) {
                    SideBySide(summaries)
                    Equipment(summaries, pairs, together)
                }
            }
        }
    }
}

private fun readout(clock: RunsOnOneClock, c: Double, pairs: List<Pair<String, String>>, together: Boolean): String {
    val at = if (together) RunText.clock(c) else RunText.duration(c - clock.start)
    if (pairs.size > 2) {
        // The leader (testcases/whos-ahead.json's rule), and by how much over the next.
        val (i, by) = clock.leader(c) ?: return at
        val (r, id) = pairs[i]
        val lead = if (together) OtherRiders.name(r) else OtherRiders.run(r, id)?.let { RunText.day(it.start) } ?: "Run ${i + 1}"
        return "$at · $lead ${if (lead == "You") "lead" else "leads"} by ${by.roundToInt()} m"
    }
    val d = clock.ahead(c)
    if (d == null || pairs.size < 2) return at
    if (abs(d) < 5) return "$at · level"
    val label = if (pairs[0].first == pairs[1].first) (if (d > 0) "This run" else "That run") else OtherRiders.name(pairs[if (d > 0) 0 else 1].first)
    return "$at · $label ${abs(d).roundToInt()} m ahead"
}

private fun runLabel(pairs: List<Pair<String, String>>, i: Int, together: Boolean): String {
    val (r, id) = pairs[i]
    return if (together) OtherRiders.name(r)
    else (if (r == pairs[0].first) "" else OtherRiders.name(r) + " ") + (OtherRiders.run(r, id)?.let { RunText.day(it.start) } ?: id)
}

/** What each run was ridden on; gear every run shared is quieter, so the differences stand out. */
@Composable
private fun Equipment(rs: List<RunSummary>, pairs: List<Pair<String, String>>, together: Boolean) {
    val activities by RunPrefs.activities.collectAsState()
    val gear = ComparedGear.rows(rs, activities)
    if (gear.all { it.isEmpty() }) return
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Equipment", color = Secondary, fontSize = 12.sp)
        gear.forEachIndexed { i, g ->
            Row {
                Box(Modifier.padding(top = 4.dp).size(8.dp).background(colorOf(i), CircleShape))
                Column(Modifier.padding(start = 6.dp)) {
                    Text(runLabel(pairs, i, together), fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    if (g.isEmpty()) Text("Not recorded", fontSize = 14.sp, color = Secondary)
                    else Text(buildAnnotatedString {
                        g.forEachIndexed { j, x ->
                            withStyle(SpanStyle(color = Secondary)) { append((if (j == 0) "" else " · ") + x.label + " ") }
                            withStyle(SpanStyle(color = if (x.same) Secondary else Color.White)) { append(x.name) }
                        }
                    }, fontSize = 14.sp)
                }
            }
        }
    }
}

@Composable
private fun SideBySide(rs: List<RunSummary>) {
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        RunsSideBySide.rows(rs).forEach { row ->
            val w = row.winner(rs)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(row.label, color = Secondary, fontSize = 12.sp, modifier = Modifier.weight(1f))
                rs.forEachIndexed { i, r ->
                    Text(sideText(row, r), fontSize = 14.sp, textAlign = TextAlign.End,
                        fontWeight = if (w == i) FontWeight.Bold else FontWeight.Normal,
                        color = if (w == i) colorOf(i) else Color.White, modifier = Modifier.width(76.dp))
                }
            }
        }
    }
}

private fun sideText(row: RunsSideBySide, r: RunSummary): String {
    val v = row.value(r) ?: return "—"
    return when (row.label) {
        "Time", "Course" -> RunText.duration(v)
        "Distance", "On foil" -> Units.current.distanceKm(v, 1)
        "Best km" -> RunText.pace(v)
        "Max" -> String.format(Locale.US, "%.1f", v)
        else -> "${v.roundToInt()}"
    }
}

/** The run page's "Compare with…": who rode with you that day, your runs on the same course (the fastest marked), then any of your runs. */
@Composable
fun ComparePickScreen(runId: String, open: (List<String>, Boolean) -> Unit) {
    val context = LocalContext.current
    val st by RiderRuns.ui.collectAsState()
    val riders by OtherRiders.riders.collectAsState()
    LaunchedEffect(Unit) { OtherRiders.loadRiders(context) }
    val run = st.runs.firstOrNull { it.id == runId } ?: return
    val me = st.rider ?: return
    var any by rememberSaveable { mutableStateOf(false) }
    // "rider/id" picked, in order, and those that rode with you.
    var picked by rememberSaveable { mutableStateOf(listOf<String>()) }
    var pickedTogether by rememberSaveable { mutableStateOf(setOf<String>()) }
    fun toggle(k: String, together: Boolean) {
        if (k in picked) { picked = picked - k; pickedTogether = pickedTogether - k }
        else { picked = picked + k; if (together) pickedTogether = pickedTogether + k }
    }
    val together = (st.together[run.id] ?: emptyList()).filter { o ->
        riders.firstOrNull { it.rider == o.rider }?.let { it.compare && it.together } ?: true
    }
    val course = st.runs.filter { it.id != run.id && it.startBeach == run.startBeach && it.endBeach == run.endBeach }.sortedByDescending { it.start }
    val fastest = course.filter { it.courseSec != null }.minByOrNull { it.courseSec!! }?.id
    Column(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (any) {
                items(st.runs.filter { it.id != run.id }, key = { "a-" + it.id }) { r ->
                    val k = "$me/${r.id}"
                    PickRow(RunText.day(r.start) + " · " + RunText.title(r), "", k in picked) { toggle(k, false) }
                }
                return@LazyColumn
            }
            if (together.isNotEmpty()) {
                item { SectionHeading("Rode together · ${RunText.day(run.start)}") }
                items(together, key = { "t-" + it.runId }) { o ->
                    val k = "${o.rider}/${o.runId}"
                    PickRow(OtherRiders.name(o.rider), o.overlapSec?.let { "together ${RunText.duration(it)}" } ?: "", k in picked) { toggle(k, true) }
                }
            }
            if (course.isNotEmpty()) {
                item { SectionHeading("Your runs on this course") }
                items(course.take(20), key = { "c-" + it.id }) { r ->
                    val k = "$me/${r.id}"
                    PickRow(RunText.day(r.start), r.courseSec?.let { (if (r.id == fastest) "🏆 " else "") + "course ${RunText.duration(it)}" } ?: "", k in picked) {
                        toggle(k, false)
                    }
                }
            }
            item {
                Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { any = true }
                    .padding(horizontal = 12.dp, vertical = 10.dp)) {
                    Text("Any run…", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    Text("›", color = Secondary)
                }
            }
            item { Text("Pick as many as you like. Riders who opted out of compare or together aren't listed.", color = Secondary, fontSize = 12.sp) }
        }
        Text(if (picked.size > 1) "Compare ${picked.size}" else "Compare", textAlign = TextAlign.Center, fontWeight = FontWeight.SemiBold,
            color = if (picked.isEmpty()) Secondary else Color.White,
            modifier = Modifier.fillMaxWidth().padding(16.dp)
                .background(if (picked.isEmpty()) Card else MaterialTheme.colorScheme.primary, RoundedCornerShape(12.dp))
                .clickable(enabled = picked.isNotEmpty()) {
                    // On the time of day only when every pick rode with you.
                    open(listOf("$me/${run.id}") + picked, picked.all { it in pickedTogether })
                }
                .padding(vertical = 12.dp))
    }
}

@Composable
private fun PickRow(title: String, sub: String, on: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().background(if (on) CardHigh else Card, RoundedCornerShape(12.dp)).clickable(onClick = onClick)
        .padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = 1)
        Text(sub, color = Secondary, fontSize = 12.sp)
        Text(if (on) "  ✓" else "  ○", color = if (on) MaterialTheme.colorScheme.primary else Secondary)
    }
}

/** You against another rider (those with versus on): the site's versus page in one column. You're blue, they're orange. */
@Composable
fun VersusScreen(openRun: (String) -> Unit) {
    val context = LocalContext.current
    val st by RiderRuns.ui.collectAsState()
    val riders by OtherRiders.riders.collectAsState()
    val summaries by OtherRiders.summaries.collectAsState()
    val prefs = remember { context.getSharedPreferences("versus", Context.MODE_PRIVATE) }
    var picked by remember { mutableStateOf(prefs.getString("rider", "") ?: "") }
    var allTime by rememberSaveable { mutableStateOf(false) }
    val choices = riders.filter { it.versus && it.rider != st.rider }
    val them = choices.firstOrNull { it.rider == picked } ?: choices.firstOrNull()
    LaunchedEffect(Unit) { OtherRiders.loadRiders(context) }
    LaunchedEffect(them?.rider) { them?.let { OtherRiders.load(context, it.rider) } }
    val a = st.summary.versus
    val b = them?.let { summaries[it.rider]?.versus }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                choices.forEach { r ->
                    val on = r.rider == them?.rider
                    Text(r.name, fontSize = 13.sp, color = if (on) Color.White else Secondary,
                        modifier = Modifier.background(if (on) colorOf(1) else Card, RoundedCornerShape(14.dp))
                            .clickable { picked = r.rider; prefs.edit().putString("rider", r.rider).apply() }
                            .padding(horizontal = 12.dp, vertical = 6.dp))
                }
            }
        }
        if (a == null || b == null || them == null) {
            item {
                Text(if (choices.isEmpty() && riders.isNotEmpty()) "Nobody else has versus on yet." else "Loading…",
                    color = Secondary, modifier = Modifier.padding(8.dp))
            }
            return@LazyColumn
        }
        item {
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp)).padding(2.dp)) {
                listOf(false to "${a.year}", true to "All time").forEach { (v, label) ->
                    val on = v == allTime
                    Text(label, textAlign = TextAlign.Center, fontSize = 13.sp, color = if (on) Color.White else Secondary,
                        fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                        modifier = Modifier.weight(1f).background(if (on) CardHigh else Color.Transparent, RoundedCornerShape(8.dp))
                            .clickable { allTime = v }.padding(vertical = 6.dp))
                }
            }
        }
        item {
            Row {
                Text("You", color = colorOf(0), fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                Text("vs", color = Secondary)
                Text(them.name, color = colorOf(1), fontWeight = FontWeight.Bold, textAlign = TextAlign.End, modifier = Modifier.weight(1f))
            }
        }
        items(if (allTime) VersusRow.allTime else VersusRow.thisYear(a.year), key = { "y-" + it.group + it.key }) { r -> VsRow(r, a, b) }
        item { SectionHeading("Average run") }
        items(VersusRow.average, key = { "a-" + it.key }) { r -> VsRow(r, a, b) }
        item { SectionHeading("Distance by month") }
        item { MonthPairs(a, b) }
        item { SectionHeading("Records") }
        items(a.records, key = { "r-" + it.key }) { ra ->
            val rb = b.records.firstOrNull { it.key == ra.key }
            Sides(ra.display ?: "–", rb?.display ?: "–", VersusRow.winner(ra.value, rb?.value, ra.lower), ra.label,
                ra.runId?.let { id -> { openRun(id) } })
        }
        val shared = SharedCourse.of(st.summary, summaries[them.rider] ?: RiderSummary())
        if (shared.isNotEmpty()) {
            item { SectionHeading("Course times") }
            items(shared, key = { "c-" + it.name }) { c ->
                Sides(RunText.duration(c.a), RunText.duration(c.b), VersusRow.winner(c.a, c.b, lower = true),
                    "${c.name}\n${c.aRuns} runs · ${c.bRuns} runs")
            }
        }
    }
}

@Composable
private fun VsRow(r: VersusRow, a: VersusSide, b: VersusSide) {
    val va = a.value(r.group, r.key)
    val vb = b.value(r.group, r.key)
    Sides(r.text(va), r.text(vb), VersusRow.winner(va, vb, r.lower, r.neutral), r.label)
}

@Composable
private fun Sides(a: String, b: String, w: Int, label: String, open: (() -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp))
        .then(if (open != null) Modifier.clickable(onClick = open) else Modifier)
        .padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(a, fontWeight = if (w == -1) FontWeight.Bold else FontWeight.Normal, color = if (w == -1) colorOf(0) else Color.White,
            modifier = Modifier.weight(1f))
        Text(label, color = Secondary, fontSize = 11.sp, textAlign = TextAlign.Center, modifier = Modifier.weight(1.2f))
        Text(b, fontWeight = if (w == 1) FontWeight.Bold else FontWeight.Normal, color = if (w == 1) colorOf(1) else Color.White,
            textAlign = TextAlign.End, modifier = Modifier.weight(1f))
    }
}

private val LETTERS = listOf("J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D")

/** km a month, the last twelve, both riders' bars side by side. */
@Composable
private fun MonthPairs(a: VersusSide, b: VersusSide) {
    val now = YearMonth.now(FeedTime.hawaii)
    val keys = (11 downTo 0).map { now.minusMonths(it.toLong()) }
    val top = (a.months + b.months).maxOrNull()?.coerceAtLeast(1.0) ?: 1.0
    val ca = colorOf(0)
    val cb = colorOf(1)
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Canvas(Modifier.fillMaxWidth().height(110.dp)) {
            val w = size.width / 12
            for (i in 0 until 12) {
                val ha = ((a.months.getOrNull(i) ?: 0.0) / top).toFloat() * size.height
                val hb = ((b.months.getOrNull(i) ?: 0.0) / top).toFloat() * size.height
                drawRect(ca, Offset(i * w + w * 0.12f, size.height - ha), Size(w * 0.36f, ha))
                drawRect(cb, Offset(i * w + w * 0.52f, size.height - hb), Size(w * 0.36f, hb))
            }
        }
        Row { keys.forEach { Text(LETTERS[it.monthValue - 1], color = Secondary, fontSize = 10.sp, textAlign = TextAlign.Center, modifier = Modifier.weight(1f)) } }
    }
}
