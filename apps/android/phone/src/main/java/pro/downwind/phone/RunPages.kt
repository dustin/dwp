package pro.downwind.phone

import android.content.Context
import android.content.Intent
import android.graphics.PointF
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.runtime.withFrameNanos
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.feed.ActivityChoice
import pro.downwind.wear.feed.Activity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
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
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.sources.GeoJsonSource
import pro.downwind.wear.feed.Compass
import pro.downwind.wear.feed.RodeWith
import pro.downwind.wear.feed.RunBuoy
import pro.downwind.wear.feed.RunCurrent
import pro.downwind.wear.feed.RunBuoys
import pro.downwind.wear.feed.RunDetail
import pro.downwind.wear.feed.RunFacet
import pro.downwind.wear.feed.RunFilter
import pro.downwind.wear.feed.RunList
import pro.downwind.wear.feed.LocalRun
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.StationWind
import pro.downwind.wear.feed.AchievementRun
import pro.downwind.wear.feed.RiderSummary
import pro.downwind.wear.feed.BeachLine
import pro.downwind.wear.feed.BeachLines
import pro.downwind.wear.feed.Together
import pro.downwind.wear.feed.Track
import pro.downwind.wear.feed.TrackPoint
import pro.downwind.wear.feed.WindReading
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.cos
import kotlin.math.roundToInt
import pro.downwind.wear.feed.Units

// The Runs tab and a run's page (dwp #103/#104), from the site's published
// files (SiteFiles): drawn from the cached copies at once, refreshed in the
// background. Mirrors apps/apple/Phone/RunsTab.swift and RunPage.swift.

/** The rider's own runs, who rode along and the buoy at each run. */
object RiderRuns {
    data class State(
        val rider: String? = null,
        val runs: List<RunSummary> = emptyList(),
        val together: Map<String, List<RodeWith>> = emptyMap(),
        val buoys: Map<String, RunBuoy> = emptyMap(),
        /** When runs.csv was last fetched (or confirmed unchanged), epoch ms. */
        val fetched: Long? = null,
        val refreshing: Boolean = false,
        /** Every beach's start and finish lines, for the run map. */
        val lines: List<BeachLine> = emptyList(),
        /** The rider's summary.json: totals, calendar, achievements, courses (dwp #106, #155). */
        val summary: RiderSummary = RiderSummary(),
    ) {
        /** The rider's achievements, newest first. */
        val achievements: List<AchievementRun> get() = summary.achievements
        /** The runs that were a best on their course when ridden (🏆). */
        val bests: Set<String> get() = summary.courseBests
    }

    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()

    /** runs without those this phone deleted (DeleteRun.kt). */
    private fun shown(runs: List<RunSummary>?): List<RunSummary>? {
        val hidden = RecentlyDeleted.hidden()
        return if (runs == null || hidden.isEmpty()) runs else runs.filterNot { it.id in hidden }
    }

    /** A run just deleted: out of the list now, not at the next publish. */
    fun hide(id: String) = state.update { s -> s.copy(runs = s.runs.filterNot { it.id == id }) }
    @Volatile private var files: SiteFiles? = null

    fun files(context: Context): SiteFiles = files ?: SiteFiles(context.applicationContext.cacheDir).also { files = it }

    /** The cached lists at once, then the CDN's. */
    suspend fun load(context: Context, rider: String) {
        val f = files(context)
        if (state.value.rider != rider) {
            state.value = State(rider = rider)
            withContext(Dispatchers.Default) {
                val r = f.cached(SiteFiles.runs(rider))
                val runs = r?.let { RunList.fromCsv(it.text) }
                val t = f.cached(SiteFiles.together(rider))?.let { Together.fromCsv(it.text) }
                val b = f.cached(SiteFiles.runBuoy(rider))?.let { RunBuoys.fromCsv(it.text) }
                val l = f.cached(SiteFiles.BEACH_LINES)?.let { BeachLines.fromJson(it.text) }
                val a = f.cached(SiteFiles.summary(rider))?.let { RiderSummary.fromJson(it.text) }
                state.update {
                    if (it.rider != rider) it else it.copy(
                        runs = shown(runs) ?: it.runs, fetched = r?.fetched ?: it.fetched,
                        together = t ?: it.together, buoys = b ?: it.buoys, lines = l ?: it.lines,
                        summary = a ?: it.summary,
                    )
                }
            }
        }
        refresh(context)
    }

    suspend fun refresh(context: Context) {
        val rider = state.value.rider ?: return
        if (state.value.refreshing) return
        val f = files(context)
        state.update { it.copy(refreshing = true) }
        try {
            coroutineScope {
                val r = async { f.refresh(SiteFiles.runs(rider)) }
                val t = async { f.refresh(SiteFiles.together(rider)) }
                val b = async { f.refresh(SiteFiles.runBuoy(rider)) }
                val l = async { f.refresh(SiteFiles.BEACH_LINES) }
                val s = async { f.refresh(SiteFiles.summary(rider)) }
                val rc = r.await()
                val sc = s.await()
                val lc = l.await()
                val tc = t.await()
                val bc = b.await()
                withContext(Dispatchers.Default) {
                    val runs = rc?.let { RunList.fromCsv(it.text) }
                    val together = tc?.let { Together.fromCsv(it.text) }
                    val buoys = bc?.let { RunBuoys.fromCsv(it.text) }
                    val lines = lc?.let { BeachLines.fromJson(it.text) }
                    val summary = sc?.let { RiderSummary.fromJson(it.text) }
                    state.update {
                        if (it.rider != rider) it else it.copy(
                            runs = shown(runs) ?: it.runs, fetched = rc?.fetched ?: it.fetched,
                            together = together ?: it.together, buoys = buoys ?: it.buoys, lines = lines ?: it.lines,
                            summary = summary ?: it.summary,
                        )
                    }
                }
            }
        } finally {
            state.update { it.copy(refreshing = false) }
        }
    }
}

/**
 * How the run screens say times, speeds and paces, Hawaii time, in the
 * person's units (dwp #255, Units): by default 24-hour clocks, ISO dates,
 * km/h, m:ss per km. Best km ([pace]) is always per kilometer.
 */
object RunText {
    private val hst = ZoneId.of("Pacific/Honolulu")
    private val weekdayF = DateTimeFormatter.ofPattern("EEE", Locale.US).withZone(hst)

    private fun instant(t: Double) = Instant.ofEpochMilli((t * 1000).toLong())
    fun day(t: Double): String = "${weekdayF.format(instant(t))} ${Units.current.date(t)}"
    fun clock(t: Double): String = Units.current.clock(t)
    fun clockSeconds(t: Double): String = Units.current.clockSeconds(t)

    /** 54:47, or 1:02:05 past an hour. */
    fun duration(s: Double): String {
        val t = s.roundToInt()
        return if (t >= 3600) String.format(Locale.US, "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
        else String.format(Locale.US, "%d:%02d", t / 60, t % 60)
    }

    fun speed(kmh: Double?): String = kmh?.let { Units.current.speed(it) } ?: "—"
    /** A speed as m:ss per km: Best km's, which stays a kilometer. */
    fun pace(kmh: Double?): String = if (kmh == null || kmh <= 0) "—" else paceMinutes(60 / kmh)
    /** A speed as pace in the person's distance unit: "4:33/km", "7:19/mi". */
    fun paceIn(kmh: Double?): String = if (kmh == null || kmh <= 0) "—" else Units.current.pace(kmh)
    fun paceMinutes(m: Double?): String {
        if (m == null || !m.isFinite() || m <= 0) return "—"
        val s = (m * 60).roundToInt()
        return String.format(Locale.US, "%d:%02d", s / 60, s % 60)
    }
    /** "7.90 km", "850 m", "4.91 mi": the person's distance unit. */
    fun km(meters: Double?): String = meters?.let { Units.current.distance(it) } ?: "—"
    /** A distance to one place: "7.9 km". */
    fun dist1(meters: Double): String = "${Units.fixed(Units.current.distanceOf(meters), 1)} ${Units.current.distanceLabel}"

    fun ago(ms: Long, now: Long): String {
        val s = (now - ms) / 1000
        return when {
            s < 60 -> "just now"
            s < 3600 -> "${s / 60} min ago"
            s < 86400 -> "${s / 3600} h ago"
            else -> day(ms / 1000.0)
        }
    }

    /** Wind as the site says it: 21g26 kn 75°. */
    fun wind(r: RunSummary): String? {
        val a = r.windAvg ?: return null
        val u = Units.current
        return u.windNum(a) + (r.windGust?.let { "g${u.windNum(it)}" } ?: "") + " ${u.windLabel}" +
            (r.windDir?.let { " ${it.roundToInt()}°" } ?: "")
    }

    fun title(r: RunSummary): String = if (r.startBeach == r.endBeach) r.startBeach else "${r.startBeach} → ${r.endBeach}"
}

/** The Runs tab: newest first, by month, with search and filter chips (dwp #105). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RunsTab(rider: String?, openUpload: (String) -> Unit = {}, open: (String) -> Unit) {
    val context = LocalContext.current
    val st by RiderRuns.ui.collectAsState()
    // The phone's own runs, before the server has them (dwp #176).
    LaunchedEffect(Unit) { LocalRuns.start(context) }
    val local by LocalRuns.ui.collectAsState()
    val uploads by Uploads.log.collectAsState()
    val runEdits by RunEdits.pending.collectAsState()
    val all = remember(st.runs, local, uploads, runEdits) {
        LocalRun.merged(uploads, st.runs, local.mapValues { (_, r) -> RunEdits.shown(r, runEdits) })
    }
    val scope = rememberCoroutineScope()
    if (rider == null) {
        Text("Link this phone to your rider name in You to see your runs here.", color = Secondary,
            modifier = Modifier.padding(24.dp))
        return
    }
    LaunchedEffect(rider) { RiderRuns.load(context, rider) }
    var filter by runsFilter
    var picking by remember { mutableStateOf<RunFacet?>(null) }
    val shown = remember(all, filter) { filter.apply(all) }
    val months = remember(shown) { RunList.byMonth(shown) }
    PullToRefreshBox(
        isRefreshing = st.refreshing && st.fetched != null,
        onRefresh = { scope.launch { RiderRuns.refresh(context) } },
        modifier = Modifier.fillMaxSize(),
    ) {
        if (st.runs.isEmpty() && st.refreshing) {
            CircularProgressIndicator(Modifier.align(Alignment.Center))
        }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
            item(key = "search") {
                Column {
                    RunSearchField(filter) { filter = it }
                    RunFilterChips(filter, { filter = it }) { picking = it }
                }
            }
            item(key = "status") {
                if (filter.isEmpty) {
                    val now = System.currentTimeMillis()
                    val n = st.runs.size
                    Text(
                        when (val at = st.fetched) {
                            null -> if (st.refreshing) "Loading your runs…" else "Can't reach downwind.pro"
                            else -> "${if (n == 1) "1 run" else "$n runs"} · updated ${RunText.ago(at, now)}"
                        },
                        color = Secondary, fontSize = 13.sp, modifier = Modifier.padding(vertical = 6.dp),
                    )
                } else {
                    RunFilterTotals(shown, st.runs.size) { filter = RunFilter() }
                }
            }
            if (shown.isEmpty() && st.runs.isNotEmpty()) {
                item(key = "none") {
                    Text("No runs match.", color = Secondary, modifier = Modifier.padding(vertical = 24.dp))
                }
            }
            for ((month, runs) in months) {
                item(key = month) {
                    Text(month.uppercase(), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
                }
                items(runs, key = { it.id }) { r -> RunRow(r, r.id in st.bests) { if (r.local) openUpload(r.id) else open(r.id) } }
            }
        }
    }
    picking?.let { f ->
        RunFacetSheet(f, remember(all, filter, f) { filter.options(f, all) }, filter.picks[f], { picking = null }) { v ->
            filter = filter.copy(picks = if (v == null) filter.picks - f else filter.picks + (f to v))
            picking = null
        }
    }
}

@Composable
internal fun RunRow(r: RunSummary, best: Boolean = false, open: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 3.dp).background(Card, RoundedCornerShape(14.dp))
            .clickable(onClick = open).padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(RunText.title(r), fontWeight = FontWeight.SemiBold)
            Text(listOfNotNull(RunText.day(r.start), RunText.clock(r.start), r.foil ?: r.board).joinToString(" · "),
                color = Secondary, fontSize = 12.sp)
            if (r.local) Text("On this phone, not on downwind.pro yet", color = Secondary, fontSize = 12.sp)
        }
        Column(horizontalAlignment = Alignment.End) {
            Text(Units.current.distanceKm(r.distanceKm, 1), fontWeight = FontWeight.SemiBold)
            Text(RunText.duration(r.durationSec), color = Secondary, fontSize = 12.sp)
            r.courseSec?.let {
                Text("${if (best) "🏆 " else ""}course ${RunText.duration(it)}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    color = if (best) Color(0xFFF5A524) else Color.White)
            }
        }
    }
}

/** A run's track and run.json, cached first. */
private class RunData(val track: List<TrackPoint>, val detail: RunDetail?)

@Composable
private fun rememberRunData(rider: String?, id: String): Pair<RunData?, Boolean> {
    val context = LocalContext.current
    var data by remember(id) { mutableStateOf<RunData?>(null) }
    var loading by remember(id) { mutableStateOf(true) }
    // Again while a trim change is on its way (RunTrim.kt).
    val reload = trimReload()
    LaunchedEffect(rider, id, reload) {
        val r = rider ?: return@LaunchedEffect
        val f = RiderRuns.files(context)
        val tp = SiteFiles.track(r, id)
        val jp = SiteFiles.runJson(r, id)
        withContext(Dispatchers.Default) {
            val t = f.cached(tp)?.let { Track.fromCsv(it.text) }
            val d = f.cached(jp)?.let { RunDetail.fromJson(it.text) }
            if (t != null || d != null) data = RunData(t ?: emptyList(), d)
        }
        val tc = f.refresh(tp)
        val jc = f.refresh(jp)
        withContext(Dispatchers.Default) {
            val t = tc?.let { Track.fromCsv(it.text) }
            val d = jc?.let { RunDetail.fromJson(it.text) }
            if (t != null || d != null) data = RunData(t ?: data?.track ?: emptyList(), d ?: data?.detail)
        }
        loading = false
    }
    return data to loading
}

/** A run's ocean current (dwp #241), cached like the run's files; null for runs it doesn't cover. */
@Composable
private fun rememberRunCurrent(rider: String?, id: String): RunCurrent? {
    val context = LocalContext.current
    var current by remember(id) { mutableStateOf<RunCurrent?>(null) }
    LaunchedEffect(rider, id) {
        val r = rider ?: return@LaunchedEffect
        val f = RiderRuns.files(context)
        val path = SiteFiles.current(r, id)
        withContext(Dispatchers.Default) { f.cached(path)?.let { RunCurrent.fromCsv(it.text) } }?.let { current = it }
        f.refresh(path)?.let { c -> current = withContext(Dispatchers.Default) { RunCurrent.fromCsv(c.text) } }
    }
    return current
}

/** A run's current minutes with direction (dwp #257), loaded only once enabled. */
@Composable
private fun rememberCurrentMinutes(rider: String?, id: String, enabled: Boolean): List<RunCurrent.Minute> {
    val context = LocalContext.current
    var minutes by remember(id) { mutableStateOf<List<RunCurrent.Minute>>(emptyList()) }
    LaunchedEffect(rider, id, enabled) {
        val r = rider ?: return@LaunchedEffect
        if (!enabled || minutes.isNotEmpty()) return@LaunchedEffect
        val f = RiderRuns.files(context)
        val path = SiteFiles.current(r, id)
        withContext(Dispatchers.Default) { f.cached(path)?.let { RunCurrent.minutesFromCsv(it.text) } }?.let { minutes = it }
        f.refresh(path)?.let { c -> minutes = withContext(Dispatchers.Default) { RunCurrent.minutesFromCsv(c.text) } }
    }
    return minutes
}

/** A run's wind station readings for its day, cached like the run's files (empty where there's no station). */
@Composable
private fun rememberWind(run: RunSummary): List<WindReading> {
    val context = LocalContext.current
    var wind by remember(run.id) { mutableStateOf<List<WindReading>>(emptyList()) }
    LaunchedEffect(run.id) {
        val site = StationWind.site(run.region) ?: return@LaunchedEffect
        val path = StationWind.path(site, StationWind.day(run.start))
        val files = SiteFiles(java.io.File(context.applicationContext.cacheDir, "wind"), StationWind.BASE)
        val end = ((run.start + run.durationSec + StationWind.MAX_GAP) * 1000).toLong()
        wind = withContext(Dispatchers.IO) {
            // A copy fetched after the run (and the readings past it) is all there will be.
            val c = files.cached(path)?.takeIf { it.fetched > end } ?: files.refresh(path) ?: files.cached(path)
            c?.let { StationWind.fromCsv(it.text) } ?: emptyList()
        }
    }
    return wind
}

/** A run's page: the map with a drag-to-scrub readout, at a glance, speed, zones, splits, conditions, who rode along. */
@Composable
fun RunPageScreen(
    id: String, fullMap: () -> Unit,
    /** Rode together or compare (dwp #108): "rider/id" of each run, and whether on the time of day. */
    openCompare: (List<String>, Boolean) -> Unit = { _, _ -> }, pickCompare: () -> Unit = {},
) {
    val context = LocalContext.current
    val st by RiderRuns.ui.collectAsState()
    val runEdits by RunEdits.pending.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    val run = st.runs.firstOrNull { it.id == id }?.let { RunEdits.shown(it, runEdits) }
    if (run == null) {
        val gone = RecentlyDeleted.kept.collectAsState().value.any { it.run == id }
        Text(if (gone) "Deleted. You can bring it back from Recently deleted on the You page." else "This run isn't in your runs on downwind.pro.",
            color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    val (data, loading) = rememberRunData(st.rider, id)
    val current = rememberRunCurrent(st.rider, id)
    val track = data?.track ?: emptyList()
    val detail = data?.detail
    val show = detail?.show ?: RunDetail.Show(run.foil != null, run.downwind, run.foil != null && run.downwind)
    val recorded = remember(track) { track.filter { !it.synthetic } }
    var scrub by remember(id) { mutableStateOf<Double?>(null) }
    var allSplits by remember(id) { mutableStateOf(false) }
    // Tapping Max: drop the top speed as a GPS glitch (#130, RunGlitch.kt).
    var glitch by remember(id) { mutableStateOf(false) }
    if (glitch) GlitchSheetHost(run, recorded, detail?.dropped ?: emptyList()) { glitch = false }
    // Edit: activity, Downwind and gear (RunEdit.kt).
    var editing by remember(id) { mutableStateOf(false) }
    if (editing) RunEditSheet(run, close = { editing = false }, sent = { TrimSent.at = System.currentTimeMillis() })
    // Delete: asked once, then gone from this phone's runs (DeleteRun.kt).
    var deleting by remember(id) { mutableStateOf(false) }
    if (deleting) DeleteRunDialog(run) { deleting = false }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp)) {
        item {
            Box(Modifier.fillMaxWidth().height(260.dp)) {
                val lines = BeachLines.forRun(st.lines, run)
                RunTrackMap(track, detail, show.foil, scrub, interactive = false, onScrub = { scrub = it }, onTap = fullMap,
                    lines = lines, modifier = Modifier.fillMaxSize())
                if (track.isNotEmpty()) {
                    MapControls("⤢", "Full screen map", fullMap,
                        emptyList(),
                        run, detail?.trim, Modifier.align(Alignment.TopEnd).padding(8.dp))
                }
                Readout(track, scrub, Modifier.align(Alignment.BottomStart).padding(8.dp), run)
                if (loading && track.isEmpty()) CircularProgressIndicator(Modifier.align(Alignment.Center))
                if (!run.hasTrack) Text("No GPS track for this run", modifier = Modifier.align(Alignment.Center)
                    .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(12.dp)).padding(6.dp))
            }
        }
        item {
            Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).padding(top = 10.dp)) {
                        Text(RunText.title(run), fontSize = 18.sp, fontWeight = FontWeight.Bold)
                        Text(listOfNotNull(RunText.day(run.start) + " " + RunText.clock(run.start),
                            ActivityChoice(run.activity ?: Activity.DEFAULT, run.downwind).label(activities), run.gearText)
                            .joinToString(" · "), color = Secondary, fontSize = 12.sp,
                            modifier = Modifier.clickable { editing = true })
                    }
                    TextButton(onClick = { editing = true }) { Text("Edit") }
                    TextButton(onClick = { deleting = true }) { Text("Delete", color = Color(0xFFE5484D)) }
                    st.rider?.let { r ->
                        TextButton(onClick = {
                            val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                                .putExtra(Intent.EXTRA_TEXT, "https://$r.downwind.pro/run.html?id=${run.id}")
                            context.startActivity(Intent.createChooser(send, null))
                        }) { Text("Share") }
                    }
                }
                AtAGlance(run, show, recorded, run.id in st.bests,
                    onMax = if (recorded.isEmpty()) null else ({ glitch = true }))
                if (recorded.size > 1) {
                    SectionHeading("Speed")
                    SpeedStrip(recorded, scrub, { scrub = it }, Modifier.fillMaxWidth().height(110.dp), lineColor = Color(0xFF2EA043),
                        hr = recorded.any { it.hr != null })
                    if (recorded.any { it.hr != null }) {
                        val hrs = recorded.mapNotNull { it.hr }
                        Text("Speed (green) · heart rate (red) ${hrs.min().roundToInt()}–${hrs.max().roundToInt()} bpm",
                            fontSize = 11.sp, color = Secondary)
                    }
                    // The map's readout again, for when the map has scrolled away. The
                    // line is always there, so scrubbing doesn't move the page.
                    Text(readoutText(track, scrub, run) ?: "Drag along the chart to read any point",
                        fontSize = 12.sp, color = if (scrub == null) Secondary else Color.White)
                }
                detail?.zones?.let { ZonesBar(it) }
                detail?.splits?.takeIf { it.isNotEmpty() }?.let { splits ->
                    SectionHeading("Splits")
                    SplitsTable(if (allSplits) splits else splits.take(4), recorded.any { it.hr != null })
                    if (splits.size > 4) TextButton(onClick = { allSplits = !allSplits }) {
                        Text(if (allSplits) "Fewer splits" else "All ${splits.size} splits")
                    }
                }
                if (show.foil) detail?.segments?.takeIf { it.isNotEmpty() }?.let { segments ->
                    SectionHeading("Segments")
                    SegmentList(segments) { scrub = it }
                }
                if (run.hasTrack || !detail?.pins.isNullOrEmpty()) PinsSection(run, detail?.pins ?: emptyList(), track)
                val wind = RunText.wind(run)
                val buoy = st.buoys[run.id]
                if (wind != null || buoy != null || current != null) {
                    SectionHeading("Conditions")
                    wind?.let { Fact(if (run.region == "Kihei") "Wind (Kīhei)" else "Wind", it) }
                    current?.let { Fact("Current", it.text) }
                    buoy?.let { Fact("Pauwela buoy", String.format(Locale.US, "%s %.0f s %s", Units.current.height(it.heightFt), it.periodSec, Compass.name(it.direction.roundToInt()))) }
                }
                val riders by OtherRiders.riders.collectAsState()
                st.together[run.id]?.filter { o -> riders.firstOrNull { it.rider == o.rider }?.together ?: true }
                    ?.takeIf { it.isNotEmpty() }?.let { others ->
                    SectionHeading("Rode with you")
                    if (others.size > 1) {
                        Box(Modifier.fillMaxWidth().clickable {
                            openCompare(listOf("${st.rider}/${run.id}") + others.map { "${it.rider}/${it.runId}" }, true)
                        }) { Fact("Everyone ›", "${others.size + 1} riders on one map") }
                    }
                    others.forEach { o ->
                        Box(Modifier.fillMaxWidth().clickable { openCompare(listOf("${st.rider}/${run.id}", "${o.rider}/${o.runId}"), true) }) {
                            Fact("${OtherRiders.name(o.rider)} ›", o.overlapSec?.let { "together ${RunText.duration(it)}" } ?: "")
                        }
                    }
                }
                if (run.hasTrack) {
                    Text("⇄ Compare with…", color = MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                        modifier = Modifier.padding(top = 8.dp).clickable { pickCompare() }.padding(vertical = 4.dp))
                }
            }
        }
    }
}

@Composable
internal fun SectionHeading(text: String) {
    Text(text.uppercase(), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 4.dp))
}

@Composable
private fun Fact(label: String, value: String) {
    Row(Modifier.fillMaxWidth()) {
        Text(label, Modifier.weight(1f))
        Text(value, color = Secondary)
    }
}

@Composable
private fun AtAGlance(
    run: RunSummary, show: RunDetail.Show, recorded: List<TrackPoint>, best: Boolean = false, onMax: (() -> Unit)? = null,
) {
    // A theme a row (Dustin, 2026-12-22), each its own row whatever the others
    // have, so they line up from run to run: the run, speed, getting up and
    // heart. The wind is under Conditions; how far from land shows on the map.
    val hrs = recorded.mapNotNull { it.hr }
    val rows = listOf(
        buildList {
            add("Time" to RunText.duration(run.durationSec))
            add("Distance" to Units.current.distanceKm(run.distanceKm, 2))
            run.courseSec?.let { add((if (best) "Course 🏆" else "Course") to RunText.duration(it)) }
        },
        buildList {
            add("Max" to RunText.speed(run.maxSpeedKmh))
            add("Best km" to RunText.pace(run.bestKmKmh))
            if (show.foil) run.onFoilFraction?.let { add("On foil" to "${(it * 100).roundToInt()}%") }
        },
        buildList {
            if (show.foilDownwind) {
                add("Paddle ups" to "${run.paddleUps ?: 0}")
                run.firstPaddleUp?.let { add("First up" to "${it.roundToInt()} m") }
            }
            if (show.foil) run.longestSegment?.let { add("Longest up" to RunText.km(it)) }
        },
        buildList {
            if (show.foilDownwind) {
                run.avgFoilingHr?.let { add("Foiling HR" to "${it.roundToInt()}") }
                run.minFoilingHr?.let { add("Min foiling HR" to "${it.roundToInt()}") }
            } else if (hrs.isNotEmpty()) {
                add("Avg HR" to "${hrs.average().roundToInt()}")
            }
        },
    )
    GlanceRows(rows, onMax?.let { mapOf("Max" to it) } ?: emptyMap())
}

/** Label-over-value cards, three to a row: a run's at a glance, a live session's numbers. */
@Composable
internal fun GlanceGrid(cards: List<Pair<String, String>>) = GlanceRows(cards.chunked(3))

/** Cards in the rows given, at most three a row; an empty row is left out. */
@Composable
internal fun GlanceRows(rows: List<List<Pair<String, String>>>, actions: Map<String, () -> Unit> = emptyMap()) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        rows.filter { it.isNotEmpty() }.forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                row.forEach { (label, value) ->
                    val action = actions[label]
                    Column(Modifier.weight(1f).background(Card, RoundedCornerShape(12.dp))
                        .then(if (action != null) Modifier.clickable(onClickLabel = label) { action() } else Modifier)
                        .padding(8.dp)) {
                        Text(if (action != null) "$label ›" else label, color = Secondary, fontSize = 11.sp)
                        Text(value, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, maxLines = 1)
                    }
                }
                repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

/** The reading under the finger: time into the run, speed, heart rate, distance. */
@Composable
private fun Readout(track: List<TrackPoint>, scrub: Double?, modifier: Modifier, run: RunSummary? = null) {
    Text(
        readoutText(track, scrub, run) ?: return,
        fontSize = 12.sp, color = Color.White,
        modifier = modifier.background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(8.dp)).padding(horizontal = 8.dp, vertical = 4.dp),
    )
}

/** "23:41 · 26.3 km/h · 141 bpm · 7.90 km", null with nothing scrubbed. */
private fun onCourse(t: Double, run: RunSummary?): String? {
    val s = run?.courseStart ?: return null
    val sec = run.courseSec ?: return null
    return if (t in s..(s + sec)) "on course ${RunText.duration(t - s)}" else null
}

/** As below, and "on course 21:10" between the course's lines. */
private fun readoutText(track: List<TrackPoint>, scrub: Double?, run: RunSummary?): String? {
    val base = readoutText(track, scrub) ?: return null
    val p = scrub?.let { Track.at(it, track) } ?: return base
    return listOfNotNull(base, onCourse(p.t, run)).joinToString(" · ")
}

private fun readoutText(track: List<TrackPoint>, scrub: Double?): String? {
    val first = track.firstOrNull() ?: return null
    val p = scrub?.let { Track.at(it, track) } ?: return null
    return listOfNotNull(RunText.duration(p.t - first.t), RunText.speed(p.speed), p.hr?.let { "${it.roundToInt()} bpm" }, RunText.km(p.distance))
        .joinToString(" · ")
}

/** Every nth point, so a long run stays quick to draw. */
internal fun thin(p: List<TrackPoint>, n: Int): List<TrackPoint> =
    if (p.size <= n) p else List(n) { p[(it.toDouble() * p.size / n).toInt()] }

/** Speed over time with the scrub's line; a drag or tap across it moves the scrub. */
@Composable
private fun SpeedStrip(points: List<TrackPoint>, scrub: Double?, onScrub: (Double) -> Unit, modifier: Modifier, lineColor: Color, hr: Boolean = false) {
    val shown = remember(points) { thin(points, 600) }
    val t0 = points.first().t
    val t1 = points.last().t
    val top = remember(points) { (points.maxOfOrNull { it.speed ?: 0.0 } ?: 1.0).coerceAtLeast(1.0) }
    fun at(x: Float, w: Float) = t0 + (t1 - t0) * (x / w).coerceIn(0f, 1f)
    Canvas(
        modifier
            .pointerInput(points) { detectTapGestures { onScrub(at(it.x, size.width.toFloat())) } }
            .pointerInput(points) { detectDragGestures { c, _ -> onScrub(at(c.position.x, size.width.toFloat())) } },
    ) {
        val w = size.width
        val h = size.height
        fun x(t: Double) = ((t - t0) / (t1 - t0).coerceAtLeast(1.0) * w).toFloat()
        fun y(v: Double) = (h - v / top * h).toFloat()
        val path = Path()
        shown.forEachIndexed { i, p ->
            val px = x(p.t)
            val py = y(p.speed ?: 0.0)
            if (i == 0) path.moveTo(px, py) else path.lineTo(px, py)
        }
        drawPath(path, lineColor, style = Stroke(width = 3f))
        // Heart rate as a second line, its range (padded) spanning the height.
        val hrs = if (hr) shown.mapNotNull { it.hr } else emptyList()
        if (hrs.isNotEmpty()) {
            val lo = hrs.min() - 5
            val hi = hrs.max() + 5
            val hp = Path()
            var started = false
            shown.forEach { p ->
                val v = p.hr ?: return@forEach
                val px = x(p.t)
                val py = (h - (v - lo) / (hi - lo) * h).toFloat()
                if (!started) hp.moveTo(px, py) else hp.lineTo(px, py)
                started = true
            }
            drawPath(hp, HR_COLOR.copy(alpha = 0.8f), style = Stroke(width = 2f))
        }
        scrub?.let { drawLine(Color.White, Offset(x(it), 0f), Offset(x(it), h), strokeWidth = 2f) }
    }
}

/**
 * The run's foil segments, one compact row each like the site's segment
 * table on a phone (segment-table.js): up green, down red, paddling out and
 * in plain. A tap puts the readout at the segment's start.
 */
@Composable
private fun SegmentList(segments: List<RunDetail.Segment>, onScrub: (Double) -> Unit) {
    fun meters(m: Double) = Units.current.distance(m)
    Column {
        segments.forEachIndexed { i, s ->
            if (i > 0) HorizontalDivider(color = Card)
            val color = when {
                s.paddle != null -> Color.White
                s.up -> Color(0xFF81C784)
                else -> Color(0xFFE57373)
            }
            Column(Modifier.fillMaxWidth().clickable { onScrub(s.fromT) }.padding(vertical = 6.dp)) {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(s.label, color = color, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.widthIn(min = 84.dp))
                    Text(RunText.duration(s.duration), color = color, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                    Spacer(Modifier.weight(1f))
                    Text(meters(s.distance), color = color, fontSize = 15.sp)
                }
                val detail = listOfNotNull(
                    s.landAvg?.let { "land " + meters(it) },
                    s.hrAvg?.let { "HR ${it.roundToInt()}" },
                    s.speedAvg?.let { RunText.paceIn(it) },
                ).joinToString(" · ")
                if (detail.isNotEmpty()) Text(detail, color = color.copy(alpha = 0.7f), fontSize = 12.sp)
            }
        }
    }
}

private val HR_COLOR = Color(0xFFF05454)

private val ZONE_COLORS = listOf(Color(0xFF8A8A8A), Color(0xFF3B82F6), Color(0xFF22C55E), Color(0xFFF59E0B), Color(0xFFEF4444))

@Composable
private fun ZonesBar(z: RunDetail.Zones) {
    val total = z.seconds.sum().coerceAtLeast(1.0)
    var open by remember { mutableStateOf(false) }
    // A tap switches between one bar and a bar per zone (like Apple Health and the site).
    Column(Modifier.fillMaxWidth().clickable { open = !open }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { SectionHeading(if (open) "Heart rate zones (bpm)" else "Heart rate zones") }
            Text(if (open) "▴" else "▾", color = Secondary, fontSize = 14.sp)
        }
        if (open) {
            val most = (z.seconds.maxOrNull() ?: 1.0).coerceAtLeast(1.0)
            for (i in z.seconds.indices.reversed()) {
                val s = z.seconds[i]
                // One line a zone: Z5, its bpm, the bar, time and share, in fixed columns.
                Row(Modifier.height(20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Z${i + 1}", fontSize = 12.sp, fontWeight = FontWeight.Bold, modifier = Modifier.width(24.dp))
                    Text(zoneRange(i, z.bounds), fontSize = 11.sp, color = Secondary, maxLines = 1, modifier = Modifier.width(56.dp))
                    Box(Modifier.weight(1f).height(8.dp)) {
                        if (s > 0) Box(Modifier.fillMaxWidth((s / most).toFloat().coerceAtLeast(0.02f)).fillMaxHeight()
                            .background(ZONE_COLORS[minOf(i, ZONE_COLORS.size - 1)], RoundedCornerShape(4.dp)))
                    }
                    Text(RunText.duration(s), fontSize = 12.sp, maxLines = 1, textAlign = TextAlign.End, modifier = Modifier.width(40.dp))
                    Text("${(s / total * 100).roundToInt()}%", fontSize = 12.sp, color = Secondary, maxLines = 1, textAlign = TextAlign.End,
                        modifier = Modifier.width(32.dp))
                }
            }
        } else {
            Row(Modifier.fillMaxWidth().height(12.dp).background(Card, RoundedCornerShape(6.dp))) {
                z.seconds.forEachIndexed { i, s ->
                    if (s > 0) Box(Modifier.weight((s / total).toFloat()).fillMaxHeight().background(ZONE_COLORS[minOf(i, ZONE_COLORS.size - 1)]))
                }
            }
            Text(z.seconds.withIndex().filter { it.value > 0 }.joinToString(" · ") { "Z${it.index + 1} ${RunText.duration(it.value)}" },
                color = Secondary, fontSize = 11.sp)
        }
    }
}

/** "<125 bpm", "125–136 bpm", "161+ bpm" from the zone's bounds. */
private fun zoneRange(i: Int, b: List<Double>): String {
    val lo = if (i > 0) b.getOrNull(i - 1)?.toInt() else null
    val hi = b.getOrNull(i)?.toInt()
    return when {
        lo != null && hi != null -> "$lo–${hi - 1}"
        hi != null -> "<$hi"
        lo != null -> "$lo+"
        else -> ""
    }
}

@Composable
private fun SplitsTable(splits: List<RunDetail.Split>, hr: Boolean) {
    @Composable
    fun row(cells: List<String>, head: Boolean) {
        Row(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
            cells.forEachIndexed { i, c ->
                Text(c, Modifier.weight(1f), color = if (head) Secondary else Color.White, fontSize = if (head) 12.sp else 14.sp,
                    textAlign = if (i == 0) androidx.compose.ui.text.style.TextAlign.Start else androidx.compose.ui.text.style.TextAlign.End)
            }
        }
    }
    row(listOf("km", "Pace", "Avg", "Max") + if (hr) listOf("HR") else emptyList(), true)
    HorizontalDivider(color = CardHigh)
    splits.forEach { s ->
        row(listOf("${s.split}", RunText.paceMinutes(s.avgPace), s.avgSpeed?.let { Units.current.speedNum(it) } ?: "—",
            s.maxSpeed?.let { Units.current.speedNum(it) } ?: "—") +
            if (hr) listOf(s.avgHr?.roundToInt()?.toString() ?: "—") else emptyList(), false)
    }
}

// MARK: the map

private const val ON_FOIL = "#99E05C"
private const val OFF_FOIL = "#990D0D"
private const val SLOW = "#990000"
private val SPEED_BANDS = listOf("#FFFF00", "#CCFF00", "#99FF00", "#66FF00", "#33FF00", "#00FF00")
private const val FOIL_THRESHOLD_KPH = 11.0
private const val LAND = "#FF6B6B"

// The full-screen map's current arrows (dwp #257), as on the web's
// (current-map.js): bright, outlined in black, green with the rider, red
// against, white across or slack; 1 kn is 72 dp long, slack ones 29 dp.
private val CURRENT_FILL = mapOf("with" to "#2EE66B", "against" to "#FF4B3A", "slack" to "#FFFFFF")
private const val CURRENT_EVERY_MIN = 5

/** An arrow pointing up (north), 30 × 72 dp. */
private fun currentArrowBitmap(fill: String, density: Float): android.graphics.Bitmap {
    val w = 30 * density
    val h = 72 * density
    val r = density
    val b = android.graphics.Bitmap.createBitmap(w.toInt(), h.toInt(), android.graphics.Bitmap.Config.ARGB_8888)
    val c = android.graphics.Canvas(b)
    val x = w / 2
    val path = android.graphics.Path().apply {
        moveTo(x, 3 * r); lineTo(w - 3 * r, 26 * r); lineTo(x + 5 * r, 22 * r); lineTo(x + 5 * r, h - 3 * r)
        lineTo(x - 5 * r, h - 3 * r); lineTo(x - 5 * r, 22 * r); lineTo(3 * r, 26 * r); close()
    }
    c.drawPath(path, android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE; strokeWidth = 5 * r; strokeJoin = android.graphics.Paint.Join.ROUND
        color = android.graphics.Color.BLACK
    })
    c.drawPath(path, android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL; color = android.graphics.Color.parseColor(fill)
    })
    return b
}

/** A small red pill with text, for a map label (the style has no fonts). */
private fun labelBitmap(text: String, density: Float): android.graphics.Bitmap {
    val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 11 * density
        color = android.graphics.Color.WHITE
        typeface = android.graphics.Typeface.DEFAULT_BOLD
    }
    val padX = 6 * density
    val padY = 3 * density
    val gap = 4 * density
    val w = (paint.measureText(text) + 2 * padX).toInt()
    val h = (paint.descent() - paint.ascent() + 2 * padY).toInt()
    val b = android.graphics.Bitmap.createBitmap(w, h + gap.toInt(), android.graphics.Bitmap.Config.ARGB_8888)
    val c = android.graphics.Canvas(b)
    val bg = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = android.graphics.Color.argb(217, 255, 107, 107) }
    c.drawRoundRect(0f, 0f, w.toFloat(), h.toFloat(), h / 2f, h / 2f, bg)
    c.drawText(text, padX, padY - paint.ascent(), paint)
    return b
}

private fun line(points: List<TrackPoint>): JsonObject = buildJsonObject {
    put("type", "LineString")
    put("coordinates", JsonArray(points.map { p -> buildJsonArray { add(JsonPrimitive(p.lon)); add(JsonPrimitive(p.lat)) } }))
}

private fun point(lat: Double, lon: Double): JsonObject = buildJsonObject {
    put("type", "Point")
    putJsonArray("coordinates") { add(JsonPrimitive(lon)); add(JsonPrimitive(lat)) }
}

private fun feature(geometry: JsonObject, props: Map<String, String> = emptyMap()): JsonObject = buildJsonObject {
    put("type", "Feature")
    putJsonObject("properties") { props.forEach { (k, v) -> put(k, v) } }
    put("geometry", geometry)
}

internal fun collection(features: List<JsonObject>): String = buildJsonObject {
    put("type", "FeatureCollection")
    put("features", JsonArray(features))
}.toString()

/**
 * The site's speed colors (map.js speedColor): dark red at or under 11 km/h,
 * and the faster points split into six equal-count bands from yellow to
 * green, so a wave or a sprint stands out on a slow run. The track is cut
 * wherever its color changes, one point of overlap so the pieces join up.
 */
internal fun speedLines(pts: List<TrackPoint>): List<JsonObject> {
    val fast = pts.mapNotNull { it.speed }.filter { it > FOIL_THRESHOLD_KPH }.sorted()
    // d3.scaleQuantile's thresholds: the 1/6 ... 5/6 quantiles.
    val cuts = if (fast.isEmpty()) emptyList() else (1 until SPEED_BANDS.size).map { i ->
        val h = (fast.size - 1).toDouble() * i / SPEED_BANDS.size
        val lo = h.toInt()
        val hi = minOf(lo + 1, fast.size - 1)
        fast[lo] + (fast[hi] - fast[lo]) * (h - lo)
    }
    fun band(p: TrackPoint): Int {
        val v = p.speed ?: return -1
        if (v <= FOIL_THRESHOLD_KPH) return -1
        val i = cuts.indexOfFirst { v < it }
        return if (i < 0) cuts.size else i
    }
    fun color(b: Int) = if (b < 0) SLOW else SPEED_BANDS[b]
    val out = mutableListOf<JsonObject>()
    var run = mutableListOf<TrackPoint>()
    var current = -2
    for (p in pts) {
        val b = band(p)
        if (b != current && run.isNotEmpty()) {
            out.add(feature(line(run + p), mapOf("color" to color(current))))
            run = mutableListOf()
        }
        current = b
        run.add(p)
    }
    if (run.size > 1) out.add(feature(line(run), mapOf("color" to color(current))))
    return out
}

/** The track cut where it goes on or off the foil (by speed with no foil), simplified for drawing. */
private fun trackJson(track: List<TrackPoint>, detail: RunDetail?, foil: Boolean): String {
    if (track.size < 2) return collection(emptyList())
    if (!foil) return collection(speedLines(Track.simplify(track)))
    val segs = detail?.segments
    if (segs.isNullOrEmpty()) {
        return collection(listOf(feature(line(Track.simplify(track)), mapOf("color" to ON_FOIL))))
    }
    return collection(segs.map { s ->
        val pts = track.filter { it.t >= s.fromT - 1 && it.t <= s.toT + 1 }
        feature(line(Track.simplify(pts)), mapOf("color" to if (s.up) ON_FOIL else OFF_FOIL))
    })
}

/**
 * The run's track on satellite, with the scrub's marker, the start and
 * end, the best km dashed and (full screen) the callouts. Not interactive
 * on the run page: a drag scrubs along the track and a tap opens it full
 * screen.
 */
@Composable
private fun RunTrackMap(
    track: List<TrackPoint>, detail: RunDetail?, foil: Boolean, scrub: Double?, interactive: Boolean,
    onScrub: (Double) -> Unit, onTap: () -> Unit = {}, callouts: Boolean = false, recenter: Int = 0,
    lines: List<BeachLine> = emptyList(), modifier: Modifier,
    /** Others on the same clock in a run replay (#110): color (#rrggbb) and where. */
    heads: List<Pair<String, TrackPoint>> = emptyList(),
    /** Their whole tracks, when Tracks is on (#224): color and points. */
    otherTracks: List<Pair<String, List<TrackPoint>>> = emptyList(),
    /** The current's minutes, when the Current layer is on (dwp #257). */
    current: List<RunCurrent.Minute> = emptyList(),
) {
    val context = LocalContext.current
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    Box(modifier) {
        SatelliteMap(Modifier.fillMaxSize(), gestures = interactive) { m, style ->
            for (id in listOf("trimmed", "course", "track", "fastest", "land", "land-scrub", "land-label", "ends", "scrub", "callouts", "others", "heads", "current")) {
                style.addSource(GeoJsonSource(id, collection(emptyList())))
            }
            // What the trim cut off, faint, from the start and finish dots out.
            style.addLayer(LineLayer("trimmed-line", "trimmed").withProperties(
                PropertyFactory.lineColor("#FFFFFF"), PropertyFactory.lineOpacity(0.55f), PropertyFactory.lineWidth(2f),
                PropertyFactory.lineDasharray(arrayOf(1.5f, 2f))))
            // The course's start and finish lines.
            style.addLayer(LineLayer("course-line", "course").withProperties(
                PropertyFactory.lineColor("#FFFFFF"), PropertyFactory.lineOpacity(0.45f), PropertyFactory.lineWidth(1.5f),
                PropertyFactory.lineDasharray(arrayOf(1.3f, 2f))))
            style.addLayer(LineLayer("track-casing", "track").withProperties(
                PropertyFactory.lineColor("#000000"), PropertyFactory.lineOpacity(0.35f), PropertyFactory.lineWidth(5f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
            style.addLayer(LineLayer("track-line", "track").withProperties(
                PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
            // The current's arrows, each turned the way the water moved.
            CURRENT_FILL.forEach { (k, fill) -> style.addImage("current-$k", currentArrowBitmap(fill, context.resources.displayMetrics.density)) }
            style.addLayer(SymbolLayer("current-arrow", "current").withProperties(
                PropertyFactory.iconImage(Expression.get("icon")), PropertyFactory.iconRotate(Expression.get("deg")),
                PropertyFactory.iconRotationAlignment(Property.ICON_ROTATION_ALIGNMENT_MAP),
                PropertyFactory.iconSize(Expression.interpolate(Expression.linear(), Expression.get("kn"),
                    Expression.stop(0, 0.4f), Expression.stop(1, 1f), Expression.stop(2, 1.5f))),
                PropertyFactory.iconAllowOverlap(true), PropertyFactory.iconIgnorePlacement(true)))
            style.addLayer(LineLayer("fastest-line", "fastest").withProperties(
                PropertyFactory.lineColor("#FFFFFF"), PropertyFactory.lineWidth(2f), PropertyFactory.lineDasharray(arrayOf(2.5f, 2f))))
            // The furthest point from land: a dashed line to the land and its distance.
            style.addLayer(LineLayer("land-line", "land").withProperties(
                PropertyFactory.lineColor(LAND), PropertyFactory.lineWidth(2f), PropertyFactory.lineDasharray(arrayOf(2f, 1.5f))))
            style.addLayer(LineLayer("land-scrub-line", "land-scrub").withProperties(
                PropertyFactory.lineColor(LAND), PropertyFactory.lineOpacity(0.6f), PropertyFactory.lineWidth(1.5f),
                PropertyFactory.lineDasharray(arrayOf(2f, 2f))))
            style.addLayer(SymbolLayer("land-label", "land-label").withProperties(
                PropertyFactory.iconImage(Expression.get("icon")), PropertyFactory.iconAllowOverlap(true),
                PropertyFactory.iconIgnorePlacement(true), PropertyFactory.iconAnchor(Property.ICON_ANCHOR_BOTTOM)))
            style.addLayer(CircleLayer("ends-dot", "ends").withProperties(
                PropertyFactory.circleColor(Expression.get("color")), PropertyFactory.circleRadius(4.5f)))
            style.addLayer(SymbolLayer("callouts-icon", "callouts").withProperties(
                PropertyFactory.iconImage(Expression.get("icon")), PropertyFactory.iconAllowOverlap(true),
                PropertyFactory.iconIgnorePlacement(true), PropertyFactory.iconAnchor(Property.ICON_ANCHOR_BOTTOM)))
            style.addLayer(LineLayer("others-line", "others").withProperties(
                PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineOpacity(0.85f), PropertyFactory.lineWidth(3f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
            style.addLayer(CircleLayer("heads-dot", "heads").withProperties(
                PropertyFactory.circleColor(Expression.get("color")), PropertyFactory.circleRadius(6f),
                PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(2f)))
            style.addLayer(CircleLayer("scrub-dot", "scrub").withProperties(
                PropertyFactory.circleColor("#FFFFFF"), PropertyFactory.circleRadius(6f),
                PropertyFactory.circleStrokeColor("#1C6FD1"), PropertyFactory.circleStrokeWidth(3f)))
            map = m
        }
        if (!interactive) {
            // Over the map, which takes no touches itself: drag to scrub, tap for full screen.
            Box(Modifier.fillMaxSize()
                .pointerInput(track) { detectTapGestures { onTap() } }
                .pointerInput(track) {
                    detectDragGestures { c, _ ->
                        val m = map ?: return@detectDragGestures
                        val ll = m.projection.fromScreenLocation(PointF(c.position.x, c.position.y))
                        nearest(track, ll.latitude, ll.longitude)?.let { onScrub(it.t) }
                    }
                })
        }
    }
    // The run page's map is just the track; full screen draws the layers.
    val showTrimmed = interactive && layerOn(MapLayer.TRIMMED)
    val showFastest = interactive && layerOn(MapLayer.FASTEST)
    val showCallouts = callouts && layerOn(MapLayer.CALLOUTS)
    val showCourse = interactive && layerOn(MapLayer.COURSE)
    val showLand = interactive && layerOn(MapLayer.LAND)
    // The track, its ends, the best km and the callouts when they (or the style) change.
    LaunchedEffect(map, track, detail, showCallouts, showFastest, showTrimmed, showCourse, showLand, lines) {
        val m = map ?: return@LaunchedEffect
        val style = m.style ?: return@LaunchedEffect
        (style.getSource("track") as? GeoJsonSource)?.setGeoJson(trackJson(track, detail, foil))
        val ends = listOfNotNull(track.firstOrNull()?.let { feature(point(it.lat, it.lon), mapOf("color" to "#E03131")) },
            track.lastOrNull()?.let { feature(point(it.lat, it.lon), mapOf("color" to "#2B8A3E")) })
        (style.getSource("ends") as? GeoJsonSource)?.setGeoJson(collection(ends))
        val trim = detail?.trim?.takeIf { showTrimmed }
        val cut = listOfNotNull(
            track.firstOrNull()?.takeIf { trim != null && trim.head.points.isNotEmpty() }?.let { f ->
                feature(cutLine(trim!!.head.points + listOf(listOf(f.t, f.lat, f.lon)))) },
            track.lastOrNull()?.takeIf { trim != null && trim.tail.points.isNotEmpty() }?.let { l ->
                feature(cutLine(listOf(listOf(l.t, l.lat, l.lon)) + trim!!.tail.points)) })
        (style.getSource("trimmed") as? GeoJsonSource)?.setGeoJson(collection(cut))
        val far = Track.furthestFromLand(track)?.takeIf { showLand }
        val farLand = far?.let { f -> f.landLat?.let { la -> f.landLon?.let { lo -> listOf(listOf(0.0, f.lat, f.lon), listOf(0.0, la, lo)) } } }
        (style.getSource("land") as? GeoJsonSource)?.setGeoJson(
            collection(listOfNotNull(farLand?.let { feature(cutLine(it)) })))
        val label = far?.let { f ->
            f.distanceToLand?.let { d ->
                val icon = "land-${d.roundToInt()}"
                if (style.getImage(icon) == null) style.addImage(icon, labelBitmap("${RunText.km(d)} from land", context.resources.displayMetrics.density))
                feature(point(f.lat, f.lon), mapOf("icon" to icon))
            }
        }
        (style.getSource("land-label") as? GeoJsonSource)?.setGeoJson(collection(listOfNotNull(label)))
        (style.getSource("course") as? GeoJsonSource)?.setGeoJson(collection(
            if (showCourse) lines.map { l -> feature(cutLine(l.coords.map { c -> listOf(0.0, c[1], c[0]) })) } else emptyList()))
        val km = detail?.fastestKm?.takeIf { showFastest }?.let { f -> track.filter { it.t >= f.fromT && it.t <= f.toT } }
        (style.getSource("fastest") as? GeoJsonSource)?.setGeoJson(
            collection(if (km != null && km.size > 1) listOf(feature(line(km))) else emptyList()))
        if (!showCallouts) {
            (style.getSource("callouts") as? GeoJsonSource)?.setGeoJson(collection(emptyList()))
        } else {
            val px = (28 * context.resources.displayMetrics.density).toInt()
            val cs = detail?.callouts ?: emptyList()
            cs.forEach { c -> if (style.getImage("c-${c.icon}") == null) style.addImage("c-${c.icon}", emojiBitmap(c.icon, px)) }
            (style.getSource("callouts") as? GeoJsonSource)?.setGeoJson(
                collection(cs.map { feature(point(it.lat, it.lon), mapOf("icon" to "c-${it.icon}")) }))
        }
    }
    // The whole run in view, when it (or the style) changes or on asking; not when a layer goes on or off.
    LaunchedEffect(map, track, recenter) {
        val m = map ?: return@LaunchedEffect
        if (track.size > 1) {
            val b = LatLngBounds.Builder()
            track.forEach { b.include(LatLng(it.lat, it.lon)) }
            val pad = (32 * context.resources.displayMetrics.density).toInt()
            runCatching { m.moveCamera(CameraUpdateFactory.newLatLngBounds(b.build(), pad)) }
        }
    }
    // One arrow every few minutes, where the rider was that minute.
    LaunchedEffect(map, track, current) {
        val style = map?.style ?: return@LaunchedEffect
        val arrows = current.filter { kotlin.math.floor(it.t / 60).toLong() % CURRENT_EVERY_MIN == 0L }.mapNotNull { c ->
            Track.at(c.t, track)?.let { p ->
                buildJsonObject {
                    put("type", "Feature")
                    putJsonObject("properties") { put("icon", "current-${c.label}"); put("deg", c.towardDeg); put("kn", c.speedKn) }
                    put("geometry", point(p.lat, p.lon))
                }
            }
        }
        (style.getSource("current") as? GeoJsonSource)?.setGeoJson(collection(arrows))
    }
    LaunchedEffect(map, otherTracks) {
        val style = map?.style ?: return@LaunchedEffect
        (style.getSource("others") as? GeoJsonSource)?.setGeoJson(
            collection(otherTracks.filter { it.second.size > 1 }.map { (c, pts) -> feature(line(pts), mapOf("color" to c)) }))
    }
    LaunchedEffect(map, heads) {
        val style = map?.style ?: return@LaunchedEffect
        (style.getSource("heads") as? GeoJsonSource)?.setGeoJson(
            collection(heads.map { (c, p) -> feature(point(p.lat, p.lon), mapOf("color" to c)) }))
    }
    val showNearest = interactive && layerOn(MapLayer.NEAREST_LAND)
    LaunchedEffect(map, scrub, track, showNearest) {
        val style = map?.style ?: return@LaunchedEffect
        val p = scrub?.let { Track.at(it, track) }
        (style.getSource("scrub") as? GeoJsonSource)?.setGeoJson(
            collection(if (p != null) listOf(feature(point(p.lat, p.lon))) else emptyList()))
        // Full screen, once the finger rests: a line to land grows out from the point.
        val toLand = style.getSource("land-scrub") as? GeoJsonSource
        toLand?.setGeoJson(collection(emptyList()))
        if (!showNearest || p == null || (p.distanceToLand ?: 0.0) <= 0) return@LaunchedEffect
        val la = p.landLat ?: return@LaunchedEffect
        val lo = p.landLon ?: return@LaunchedEffect
        delay(400)
        for (i in 1..10) {
            val f = i / 10.0
            toLand?.setGeoJson(collection(listOf(feature(cutLine(listOf(listOf(0.0, p.lat, p.lon),
                listOf(0.0, p.lat + (la - p.lat) * f, p.lon + (lo - p.lon) * f)))))))
            delay(25)
        }
    }
}

/** A line through a trim's [t, lat, lon] points. */
private fun cutLine(points: List<List<Double>>): JsonObject = buildJsonObject {
    put("type", "LineString")
    put("coordinates", JsonArray(points.filter { it.size >= 3 }.map { p ->
        buildJsonArray { add(JsonPrimitive(p[2])); add(JsonPrimitive(p[1])) } }))
}

private fun nearest(track: List<TrackPoint>, lat: Double, lon: Double): TrackPoint? {
    val k = cos(Math.toRadians(lat))
    return track.minByOrNull { (it.lat - lat) * (it.lat - lat) + (it.lon - lon) * k * (it.lon - lon) * k }
}

/**
 * The map full screen, as the site's "Open map" (track.html): the title
 * over it, the callouts, the best km dashed, the wind and buoy, and at the
 * bottom the readout and a speed strip to scrub.
 */
@Composable
fun RunMapScreen(id: String, back: () -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val run = st.runs.firstOrNull { it.id == id } ?: return
    val (data, _) = rememberRunData(st.rider, id)
    val track = data?.track ?: emptyList()
    val recorded = remember(track) { track.filter { !it.synthetic } }
    val detail = data?.detail
    val foil = detail?.show?.foil ?: (run.foil != null)
    var scrub by remember(id) { mutableStateOf<Double?>(null) }
    var recenter by remember { mutableStateOf(0) }
    val buoy = st.buoys[run.id]
    val stationWind = rememberWind(run)
    // The current model covers Kīhei and the north shore (dwp #257); its
    // minutes load only once the Current layer is on.
    val hasCurrent = run.region == "Kihei" || run.region == "Maui North Shore"
    val showCurrent = hasCurrent && layerOn(MapLayer.CURRENT)
    val currentMinutes = rememberCurrentMinutes(st.rider, id, showCurrent)
    LaunchedEffect(recorded) { if (scrub == null) scrub = recorded.firstOrNull()?.t }
    // Run replay (#110): playing at speed× from the scrub, with the riders
    // switched on playing on the same clock.
    val context = LocalContext.current
    var playing by remember(id) { mutableStateOf(false) }
    var speed by remember { mutableStateOf(30) }
    var shownWith by remember(id) { mutableStateOf(setOf<String>()) }
    val withTracks = remember(id) { mutableStateMapOf<String, List<TrackPoint>>() }
    // Each rider's track simplified for drawing, and whether to draw it whole (#224).
    val withLines = remember(id) { mutableStateMapOf<String, List<TrackPoint>>() }
    val prefs = remember { context.getSharedPreferences("replay", Context.MODE_PRIVATE) }
    var tracksOn by remember { mutableStateOf(prefs.getBoolean("tracks", false)) }
    val riders by OtherRiders.riders.collectAsState()
    val together = st.together[run.id]?.filter { o -> riders.firstOrNull { it.rider == o.rider }?.together ?: true } ?: emptyList()
    LaunchedEffect(playing, speed, recorded) {
        val end = recorded.lastOrNull()?.t ?: return@LaunchedEffect
        if (!playing) return@LaunchedEffect
        if ((scrub ?: 0.0) >= end) scrub = recorded.first().t
        var last = -1L
        while (playing) {
            withFrameNanos { now ->
                if (last >= 0) {
                    val s = (scrub ?: recorded.first().t) + (now - last) / 1e9 * speed
                    scrub = minOf(s, end)
                    if (s >= end) playing = false
                }
                last = now
            }
        }
    }
    shownWith.forEach { rid ->
        val o = together.firstOrNull { it.runId == rid } ?: return@forEach
        LaunchedEffect(rid) {
            if (withTracks[rid] == null) OtherRiders.track(context, o.rider, rid) { pts ->
                val recorded = pts.filter { !it.synthetic }
                withTracks[rid] = recorded
                withLines[rid] = Track.simplify(recorded)
            }
        }
    }
    val heads = scrub?.let { t ->
        together.mapIndexedNotNull { i, o ->
            val pts = withTracks[o.runId]?.takeIf { o.runId in shownWith && it.isNotEmpty() } ?: return@mapIndexedNotNull null
            if (t < pts.first().t || t > pts.last().t) return@mapIndexedNotNull null
            Track.at(t, pts)?.let { REPLAY_COLORS[(i + 1) % REPLAY_COLORS.size] to it }
        }
    } ?: emptyList()
    val otherTracks = if (!tracksOn) emptyList() else together.mapIndexedNotNull { i, o ->
        val pts = withLines[o.runId]?.takeIf { o.runId in shownWith && it.size > 1 } ?: return@mapIndexedNotNull null
        REPLAY_COLORS[(i + 1) % REPLAY_COLORS.size] to pts
    }
    Box(Modifier.fillMaxSize()) {
        val lines = BeachLines.forRun(st.lines, run)
        RunTrackMap(track, detail, foil, scrub, interactive = true, onScrub = { scrub = it }, callouts = true,
            recenter = recenter, lines = lines, modifier = Modifier.fillMaxSize(), heads = heads, otherTracks = otherTracks,
            current = if (showCurrent) currentMinutes else emptyList())
        Column(Modifier.align(Alignment.TopStart).fillMaxWidth()) {
            Row(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.75f)).padding(horizontal = 8.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = back) { Text("‹", fontSize = 26.sp, color = Color.White) }
                Column(Modifier.weight(1f)) {
                    Text(RunText.title(run), fontWeight = FontWeight.SemiBold, maxLines = 1)
                    Text(listOfNotNull(RunText.day(run.start) + " " + RunText.clock(run.start), run.foil ?: run.board).joinToString(" · "),
                        color = Secondary, fontSize = 12.sp, maxLines = 1)
                }
            }
            val wind = RunText.wind(run)
            val showWind = layerOn(MapLayer.WIND) && wind != null
            val showBuoy = layerOn(MapLayer.BUOY) && buoy != null
            val layers = MapLayer.entries.filter { l ->
                when (l) {
                    MapLayer.CALLOUTS -> detail?.callouts?.isNotEmpty() == true
                    MapLayer.FASTEST -> detail?.fastestKm != null
                    MapLayer.WIND -> wind != null
                    MapLayer.BUOY -> buoy != null
                    MapLayer.TRIMMED -> detail?.trim?.trimmed == true
                    MapLayer.COURSE -> lines.isNotEmpty()
                    MapLayer.LAND, MapLayer.NEAREST_LAND -> Track.furthestFromLand(track) != null
                    MapLayer.CURRENT -> hasCurrent
                }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp)) {
                val legend = showCurrent && currentMinutes.isNotEmpty()
                if (showWind || showBuoy || legend) Column(Modifier.background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(8.dp)).padding(8.dp)) {
                    // The wind where the scrub is, interpolated between the station's readings.
                    val now = scrub?.let { StationWind.at(it, stationWind) }
                    val nowText = now?.short
                    if (showWind && now != null && nowText != null) {
                        Text("Wind ${if (now.approx) "≈" else ""}$nowText ${now.wdir?.let { d -> Compass.downwindArrow(d.roundToInt()) } ?: ""}",
                            fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                    if (showWind) {
                        if (nowText != null) wind?.let { Text("Run average $it", fontSize = 12.sp, color = Secondary) } else wind?.let { Text("Wind $it ${run.windDir?.let { d -> Compass.downwindArrow(d.roundToInt()) } ?: ""}", fontSize = 12.sp) }
                    }
                    if (showBuoy) buoy?.let {
                        Text(String.format(Locale.US, "Pauwela %s %.0f s %s %s", Units.current.height(it.heightFt), it.periodSec,
                            Compass.name(it.direction.roundToInt()), Compass.downwindArrow(it.direction.roundToInt())), fontSize = 12.sp)
                    }
                    // What the current arrows mean.
                    if (legend) {
                        Text("Current: arrows point the way the water moved; longer is faster",
                            fontSize = 12.sp, modifier = Modifier.widthIn(max = 220.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            listOf("with" to "with you", "against" to "against", "slack" to "across/slack").forEach { (k, t) ->
                                Text("▲ $t", fontSize = 12.sp, color = Color(android.graphics.Color.parseColor(CURRENT_FILL.getValue(k))))
                            }
                        }
                    }
                }
                Spacer(Modifier.weight(1f))
                MapControls("⌖", "Show the whole run", { recenter++ }, layers, run, detail?.trim)
            }
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.75f))
            .padding(horizontal = 12.dp, vertical = 8.dp)) {
            if (recorded.size > 1) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(if (playing) "❚❚" else "▶", fontSize = 18.sp, color = Color.White,
                        modifier = Modifier.clickable { playing = !playing }.padding(horizontal = 8.dp, vertical = 4.dp))
                    listOf(10, 30, 60).forEach { x ->
                        Text("$x×", fontSize = 13.sp, color = if (x == speed) Color.White else Secondary,
                            modifier = Modifier.background(if (x == speed) CardHigh else Card, RoundedCornerShape(6.dp))
                                .clickable { speed = x }.padding(horizontal = 10.dp, vertical = 4.dp))
                    }
                }
                if (together.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("Tracks", fontSize = 12.sp, color = if (tracksOn) Color.White else Secondary,
                            modifier = Modifier.background(if (tracksOn) CardHigh else Card, RoundedCornerShape(50))
                                .clickable { tracksOn = !tracksOn; prefs.edit().putBoolean("tracks", tracksOn).apply() }
                                .padding(horizontal = 10.dp, vertical = 4.dp))
                        together.forEachIndexed { i, o ->
                            val on = o.runId in shownWith
                            Text("● ${OtherRiders.name(o.rider)}", fontSize = 12.sp,
                                color = Color(android.graphics.Color.parseColor(REPLAY_COLORS[(i + 1) % REPLAY_COLORS.size])).copy(alpha = if (on) 1f else 0.5f),
                                modifier = Modifier.background(if (on) CardHigh else Card, RoundedCornerShape(50))
                                    .clickable { shownWith = if (on) shownWith - o.runId else shownWith + o.runId }
                                    .padding(horizontal = 10.dp, vertical = 4.dp))
                        }
                    }
                }
            }
            val p = scrub?.let { Track.at(it, track) }
            val first = track.firstOrNull()?.t ?: 0.0
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Big(p?.let { RunText.duration(it.t - first) } ?: "—", "")
                val u = Units.current
                Big(p?.speed?.let { u.speedNum(it) } ?: "—", u.speedLabel)
                Big(p?.hr?.let { "${it.roundToInt()}" } ?: "—", "bpm")
                Big(p?.let { Units.fixed(u.distanceOf(it.distance), 2) } ?: "—", u.distanceLabel)
            }
            p?.distanceToLand?.let { Text("${RunText.km(it)} from land", color = Secondary, fontSize = 12.sp) }
            if (showCurrent) p?.let { RunCurrent.at(it.t, currentMinutes) }?.let { c ->
                Text(c.text, fontSize = 13.sp, fontWeight = FontWeight.Bold,
                    color = Color(android.graphics.Color.parseColor(if (c.label == "slack") "#DDDDDD" else CURRENT_FILL.getValue(c.label))))
            }
            if (recorded.size > 1) {
                SpeedStrip(recorded, scrub, { scrub = it }, Modifier.fillMaxWidth().height(56.dp).padding(top = 4.dp),
                    lineColor = Color(0xFF9BE15D))
            }
        }
    }
}

@Composable
private fun Big(v: String, unit: String) {
    Row(verticalAlignment = Alignment.Bottom) {
        Text(v, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        if (unit.isNotEmpty()) Text(" $unit", fontSize = 11.sp, color = Secondary, modifier = Modifier.padding(bottom = 2.dp))
    }
}

/** Blue for you, then the riders who rode with you, as on compare. */
private val REPLAY_COLORS = listOf("#4c9bff", "#e8743b", "#3ca951", "#a463f2")
