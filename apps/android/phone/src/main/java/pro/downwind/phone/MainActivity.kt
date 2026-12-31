package pro.downwind.phone

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Place
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs

/** Where the app is, on top of the conditions. */
sealed interface Screen {
    data object You : Screen
    data class Detail(val id: String) : Screen
    data class Share(val file: SharedFile, val preset: Upload? = null) : Screen
    data object Name : Screen
    data object Start : Screen
    data object Live : Screen
    data class Buoy(val site: String) : Screen
    /** The live map on one rider: a tapped live run alert. */
    data class LiveOn(val rider: String) : Screen
    /** session: which of the rider's runs (a replay can be out beside a real one). */
    data class Rider(val rider: String, val session: String? = null) : Screen
    data object Editor : Screen
    data object RiderColors : Screen
    data object MapEmoji : Screen
    data object Units : Screen
    /** You → Messages: the quick messages a run can send (#64). */
    data object Messages : Screen
    /** The crews this phone's rider is in, then the two that cover everyone. */
    data object Crews : Screen
    /** A run's page and its map full screen (dwp #104). */
    data class Run(val id: String) : Screen
    data class RunMap(val id: String) : Screen
    /** You → All uploads. */
    data object AllUploads : Screen
    /** You → Edits, the edit log. */
    data object Edits : Screen
    /** You → Courses, then one course (dwp #138). */
    data object Courses : Screen
    data class Course(val name: String) : Screen
    /** You → the calendar and the achievements (dwp #106). */
    data object Calendar : Screen
    data object Achievements : Screen
    /** You → Equipment, a foil's or board's page, and the gear list to edit (dwp #107). */
    data object Equipment : Screen
    data class GearItem(val name: String, val kind: pro.downwind.wear.feed.GearKind, val activity: String) : Screen
    data class GearList(val kind: pro.downwind.wear.feed.GearKind) : Screen
    /** Rode together or compare ("rider/id" each), Compare with… for a run, and Versus from You (dwp #108). */
    data class Compare(val runs: List<String>, val together: Boolean) : Screen
    data class ComparePick(val runId: String) : Screen
    data object Versus : Screen
    /** A spot's cams, wind history, and every spot's tides (dwp #109). */
    data class Cams(val spot: pro.downwind.wear.feed.Spot) : Screen
    data class Wind(val spot: pro.downwind.wear.feed.Spot) : Screen
    data object Tides : Screen
    data class Replay(val spot: pro.downwind.wear.feed.Spot) : Screen
    /** You → Link a browser (dwp #97). */
    data class LinkBrowser(val rider: String) : Screen
    /** A rider's live session and its map full screen (dwp #104). */
    data class LiveRun(val rider: String) : Screen
    data class LiveRunMap(val rider: String) : Screen
    /** What one crew says. */
    data class Crew(val id: String) : Screen
    /** You → Admin and its pages, on devices linked to an admin rider. */
    data object Admin : Screen
    data object AdminRequests : Screen
    data object AdminDevices : Screen
    data object AdminBans : Screen
    data object AdminAdmins : Screen
    data object AdminCrews : Screen
    data class AdminCrew(val id: String) : Screen
}

/**
 * Today's pick on top, then a picker for the spot (the pick's first) over
 * that spot's page; buttons for the live map, recording and You. While a
 * run records, the run screen covers everything. Refreshes on every return
 * to the screen and every 30 s while there; ages tick every 10 s. GPX files
 * shared or opened here go to the upload form; a tapped upload
 * notification opens that upload. Mirrors apps/apple/Phone/DwpPhoneApp.swift.
 */
class MainActivity : ComponentActivity() {
    /** Something an intent asked for, until the screen takes it. */
    private val incoming = MutableStateFlow<Screen?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                launch {
                    while (isActive) {
                        Store.tick()
                        delay(10_000)
                    }
                }
                Recorder.resumeIfNeeded() // a run whose service didn't come back
                Uploads.kick()
                EditQueue.kick() // edits made without signal
                EditQueue.refresh() // and how the ones sent went
                LiveAlerts.refresh() // a token can change; an earlier send may be waiting
                LiveAlerts.loadCrews() // whose going the run cards pick out (#95)
                val runs = Runs.get(this@MainActivity)
                runs.kick() // anything still in the run outbox (it retries on its own)
                // Gear and stats (for uploads, Start and the watch) once on
                // coming back, and when the account becomes linked; not on a timer.
                launch {
                    runs.log.map { linkedRider(it.account) }.distinctUntilChanged().collect { rider ->
                        if (rider == null) return@collect
                        RunPrefs.refresh(rider)
                        Uploads.linked()
                        HealthExtras.linked()
                    }
                }
                // The spot feeds every 30 s, only while a screen that shows
                // them is up (Store.held); during a run every 5 min.
                var refreshed = 0L
                Store.held.map { it > 0 }.distinctUntilChanged().collectLatest { shown ->
                    while (shown && isActive) {
                        if (!Recorder.ui.value.running || System.currentTimeMillis() - refreshed > 300_000) {
                            Store.refresh()
                            refreshed = System.currentTimeMillis()
                        }
                        delay(30_000)
                    }
                }
            }
        }
        if (savedInstanceState == null) take(intent)
        setContent {
            DwpTheme {
                Box(Modifier.fillMaxSize()) {
                    App(incoming)
                    // test mode (the emulator): a frame drawn over everything, so nothing moves
                    if (pro.downwind.wear.record.TestMode.on) {
                        Box(Modifier.fillMaxSize().border(3.dp, Color(0xFFFFA000)))
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        take(intent)
    }

    /** A shared or opened GPX, or a tapped upload or live run notification. */
    private fun take(intent: Intent?) {
        intent ?: return
        if (intent.getBooleanExtra(DataExport.EXTRA_EXPORT, false)) {
            incoming.value = Screen.You // the link is there
            return
        }
        intent.getStringExtra(LiveAlerts.EXTRA_RIDER)?.let {
            incoming.value = Screen.LiveOn(it)
            return
        }
        intent.getStringExtra(Uploads.EXTRA_UPLOAD)?.let {
            incoming.value = Screen.Detail(it)
            return
        }
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            Intent.ACTION_VIEW -> intent.data
            else -> null
        }
        uri ?: return
        lifecycleScope.launch {
            val file = withContext(Dispatchers.IO) { read(uri) } ?: return@launch
            incoming.value = Screen.Share(file)
        }
    }

    private fun read(uri: Uri): SharedFile? = runCatching {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: uri.lastPathSegment ?: "run.gpx"
        val data = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return null
        SharedFile(data, name)
    }.getOrNull()
}

@Composable
private fun App(incoming: MutableStateFlow<Screen?>) {
    val ui by Store.ui.collectAsState()
    val rec by Recorder.ui.collectAsState()
    val stack = remember { mutableStateListOf<Screen>() }
    var outNow by remember { mutableStateOf<Screen?>(null) } // the live map over the run screen
    val asked by incoming.collectAsState()
    LaunchedEffect(asked) {
        asked?.let {
            stack.clear()
            if (it is Screen.Detail) stack.add(Screen.You)
            stack.add(it)
            incoming.value = null
        }
    }
    val notify = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    val top = stack.lastOrNull()
    val context = androidx.compose.ui.platform.LocalContext.current
    LaunchedEffect(top) {
        // Uploads end with a notification: ask once there's one to say.
        if (top is Screen.Share && Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            notify.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding()) {
        when {
            rec.running -> {
                val o = outNow
                if (o == null) {
                    PhoneRunView(rec, ui.feeds) { outNow = Screen.Live }
                } else {
                    BackHandler { outNow = if (o is Screen.Rider) Screen.Live else null }
                    Framed(if (o is Screen.Rider) o.rider else "Out now", { outNow = if (o is Screen.Rider) Screen.Live else null }) {
                        if (o is Screen.Rider) RiderScreen(o.rider, o.session) else LiveMapScreen { r, s -> outNow = Screen.Rider(r, s) }
                    }
                }
            }
            rec.phase == Recorder.Phase.DONE -> PhoneRunSummary(rec)
            top == null -> Tabs(ui, open = { stack.add(it) })
            else -> {
                BackHandler { stack.removeAt(stack.lastIndex) }
                val back: () -> Unit = { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }
                when (top) {
                    Screen.You -> Framed("You", back) {
                        YouScreen(
                            open = { stack.add(Screen.Detail(it)) }, editScreen = { stack.add(Screen.Editor) },
                            editColors = { stack.add(Screen.RiderColors) }, openCrews = { stack.add(Screen.Crews) },
                            openCourses = { stack.add(Screen.Courses) }, openUploads = { stack.add(Screen.AllUploads) }, openEdits = { stack.add(Screen.Edits) },
                            linkBrowser = { stack.add(Screen.LinkBrowser(it)) },
                            openRun = { stack.add(Screen.Run(it)) }, openCalendar = { stack.add(Screen.Calendar) },
                            openAchievements = { stack.add(Screen.Achievements) },
                            openEquipment = { stack.add(Screen.Equipment) }, openVersus = { stack.add(Screen.Versus) },
                            editEmoji = { stack.add(Screen.MapEmoji) }, openAdmin = { stack.add(Screen.Admin) },
                            editMessages = { stack.add(Screen.Messages) }, openUnits = { stack.add(Screen.Units) },
                        )
                    }
                    is Screen.Detail -> Framed("Upload", back) {
                        UploadDetail(top.id)
                    }
                    is Screen.Share -> Framed("Upload run", back) {
                        UploadForm(top.file, top.preset, editName = { stack.add(Screen.Name) }) { id ->
                            // The form becomes how the upload stands.
                            stack.removeAt(stack.lastIndex)
                            stack.add(Screen.Detail(id))
                        }
                    }
                    Screen.Name -> Framed("Your name", back) {
                        Column(Modifier.padding(16.dp)) { AccountCard() }
                    }
                    Screen.Start -> Framed("Record a run", back) { StartRunScreen { stack.clear() } }
                    is Screen.Buoy -> Framed(ui.buoys?.buoy(top.site)?.label ?: "Buoy", back) { BuoyScreen(top.site) }
                    Screen.Live -> Framed("Live", back) { LiveMapScreen(openRun = { stack.add(Screen.LiveRun(it)) }) { r, s -> stack.add(Screen.Rider(r, s)) } }
                    is Screen.LiveOn -> Framed("Live", back) {
                        LiveMapScreen(focus = top.rider, openRun = { stack.add(Screen.LiveRun(it)) }) { r, s -> stack.add(Screen.Rider(r, s)) }
                    }
                    is Screen.LiveRun -> Framed(top.rider, back) {
                        LiveRunScreen(top.rider) { stack.add(Screen.LiveRunMap(top.rider)) }
                    }
                    is Screen.LiveRunMap -> LiveRunMapScreen(top.rider, back)
                    is Screen.Rider -> Framed(top.rider, back) { RiderScreen(top.rider, top.session) }
                    is Screen.Run -> Framed("Run", back) {
                        RunPageScreen(top.id, { stack.add(Screen.RunMap(top.id)) },
                            openCompare = { r, t -> stack.add(Screen.Compare(r, t)) }, pickCompare = { stack.add(Screen.ComparePick(top.id)) })
                    }
                    is Screen.Compare -> Framed(if (top.together) "Rode together" else "Compare", back) { CompareScreen(top.runs, top.together) }
                    is Screen.ComparePick -> Framed("Compare with…", back) {
                        ComparePickScreen(top.runId) { r, t -> stack.removeAt(stack.lastIndex); stack.add(Screen.Compare(r, t)) }
                    }
                    Screen.Versus -> Framed("Versus", back) { VersusScreen { stack.add(Screen.Run(it)) } }
                    is Screen.Cams -> Framed("Cams", back) { CamsScreen(top.spot) }
                    is Screen.Wind -> Framed("Wind", back) { WindHistoryScreen(top.spot, ui.feeds[top.spot]?.forecast, ui.feeds[top.spot]?.stationForecasts.orEmpty()) }
                    Screen.Tides -> Framed("Tides", back) { TidesScreen() }
                    is Screen.Replay -> Framed("Where people ride", back) { DownwindReplayScreen(top.spot) }
                    is Screen.RunMap -> RunMapScreen(top.id, back)
                    Screen.Edits -> Framed("Edits", back) { EditsScreen() }
                    Screen.AllUploads -> Framed("Uploads", back) { AllUploadsScreen { stack.add(Screen.Detail(it)) } }
                    Screen.Courses -> Framed("Courses", back) { CoursesScreen { stack.add(Screen.Course(it)) } }
                    is Screen.Course -> Framed(top.name, back) { CourseScreen(top.name) { stack.add(Screen.Run(it)) } }
                    Screen.Calendar -> Framed("Calendar", back) { CalendarScreen { stack.add(Screen.Run(it)) } }
                    Screen.Achievements -> Framed("Achievements", back) { AchievementsScreen { stack.add(Screen.Run(it)) } }
                    Screen.Equipment -> Framed("Equipment", back) {
                        EquipmentScreen({ n, k, a -> stack.add(Screen.GearItem(n, k, a)) }) { stack.add(Screen.GearList(it)) }
                    }
                    is Screen.GearItem -> Framed(top.name, back) { GearItemScreen(top.name, top.kind, top.activity) { stack.add(Screen.Run(it)) } }
                    is Screen.GearList -> Framed("Your gear", back) { GearListScreen(top.kind) }
                    Screen.Editor -> Framed("Run screen", back) { RunScreenEditor() }
                    is Screen.LinkBrowser -> Framed("Link a browser", back) { LinkBrowserScreen(top.rider) }
                    Screen.RiderColors -> Framed("Rider colors", back) { RiderColorsScreen() }
                    Screen.Admin -> Framed("Admin", back) {
                        AdminScreen({ stack.add(Screen.AdminRequests) }, { stack.add(Screen.AdminDevices) },
                            { stack.add(Screen.AdminBans) }, { stack.add(Screen.AdminAdmins) }, { stack.add(Screen.AdminCrews) })
                    }
                    Screen.AdminRequests -> Framed("Requests", back) { AdminRequestsScreen() }
                    Screen.AdminDevices -> Framed("Recent devices", back) { AdminDevicesScreen() }
                    Screen.AdminBans -> Framed("Bans", back) { AdminBansScreen() }
                    Screen.AdminAdmins -> Framed("Admins", back) { AdminAdminsScreen() }
                    Screen.AdminCrews -> Framed("Crews", back) { AdminCrewsScreen { stack.add(Screen.AdminCrew(it)) } }
                    is Screen.AdminCrew -> Framed("Crew", back) { AdminCrewScreen(top.id, back) }
                    Screen.MapEmoji -> Framed("Map emoji", back) { MapEmojiScreen() }
                    Screen.Units -> Framed("Units", back) { UnitsScreen() }
                    Screen.Messages -> Framed("Messages", back) { QuickMessagesScreen() }
                    Screen.Crews -> Framed("Notifications", back) { CrewsScreen(open = { stack.add(Screen.Crew(it)) }) }
                    is Screen.Crew -> {
                        val crews by LiveAlerts.crews.collectAsState()
                        Framed(crews.firstOrNull { it.id == top.id }?.name ?: "Notifications", back) { CrewNotifications(top.id) }
                    }
                }
            }
        }
    }
}

/** A screen with a back arrow and a title. */
@Composable
private fun Framed(title: String, back: () -> Unit, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().height(56.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
            Text(title, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        }
        Box(Modifier.weight(1f).fillMaxWidth()) { content() }
    }
}

/** The app's four tabs (dwp #103), with Record at the top of each. */
private enum class Tab(val label: String) { CONDITIONS("Conditions"), LIVE("Live"), RUNS("Runs"), YOU("You") }

@Composable
private fun Tabs(ui: UiState, open: (Screen) -> Unit) {
    var tab by rememberSaveable { mutableStateOf(Tab.CONDITIONS) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val log by Runs.get(context).log.collectAsState()
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().height(56.dp).padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(tab.label, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            if (tab == Tab.CONDITIONS) StatusBadge(ui.status)
            IconButton(onClick = { open(Screen.Start) }) {
                Box(Modifier.size(26.dp).background(BadColor, CircleShape), contentAlignment = Alignment.Center) {
                    Box(Modifier.size(9.dp).background(Color.White, CircleShape))
                }
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (tab) {
                Tab.CONDITIONS -> Home(ui, open)
                Tab.LIVE -> LiveMapScreen(openRun = { open(Screen.LiveRun(it)) }) { r, s -> open(Screen.Rider(r, s)) }
                Tab.RUNS -> RunsTab(linkedRider(log.account), openUpload = { open(Screen.Detail(it)) }) { open(Screen.Run(it)) }
                Tab.YOU -> YouScreen(
                    open = { open(Screen.Detail(it)) }, editScreen = { open(Screen.Editor) },
                    editColors = { open(Screen.RiderColors) }, openCrews = { open(Screen.Crews) },
                    openCourses = { open(Screen.Courses) }, openUploads = { open(Screen.AllUploads) }, openEdits = { open(Screen.Edits) },
                    linkBrowser = { open(Screen.LinkBrowser(it)) },
                    openRun = { open(Screen.Run(it)) }, openCalendar = { open(Screen.Calendar) },
                    openAchievements = { open(Screen.Achievements) },
                    openEquipment = { open(Screen.Equipment) }, openVersus = { open(Screen.Versus) },
                    editEmoji = { open(Screen.MapEmoji) }, openAdmin = { open(Screen.Admin) },
                    editMessages = { open(Screen.Messages) }, openUnits = { open(Screen.Units) },
                )
            }
        }
        NavigationBar(containerColor = Card) {
            Tab.entries.forEach { t ->
                NavigationBarItem(
                    selected = t == tab,
                    onClick = { tab = t },
                    icon = {
                        Icon(
                            when (t) {
                                Tab.CONDITIONS -> Icons.Filled.Home
                                Tab.LIVE -> Icons.Filled.Place
                                Tab.RUNS -> Icons.AutoMirrored.Filled.List
                                Tab.YOU -> Icons.Filled.AccountCircle
                            },
                            contentDescription = null,
                        )
                    },
                    label = { Text(t.label) },
                )
            }
        }
    }
}

/** The conditions: Today's pick, the spot picker (pinned once scrolled to) and that spot's page, all in one list. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun Home(ui: UiState, open: (Screen) -> Unit) {
    HoldFeeds()
    // A spot's file name, or "buoys".
    var picked by remember { mutableStateOf<String?>(null) }
    val order = ui.order
    val tab = picked ?: order[0].file
    val spot = Spot.entries.firstOrNull { it.file == tab }
    val pick = ui.pick
    val scope = rememberCoroutineScope()
    val list = rememberLazyListState()
    // The big pull indicator only for a pull: the 30 s refreshes show the
    // small spinner in the top bar (StatusBadge) instead.
    var pulled by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        PullToRefreshBox(
            isRefreshing = pulled && ui.loading,
            onRefresh = { pulled = true; scope.launch { try { Store.refresh() } finally { pulled = false } } },
            modifier = Modifier.weight(1f).fillMaxWidth(),
        ) {
            LazyColumn(
                Modifier.fillMaxSize(),
                state = list,
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                item {
                    Box(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp))) {
                        PickCard(pick, pick?.spot?.let { ui.feeds[it]?.forecast?.hours } ?: emptyList(), pick?.spot?.let { ui.feeds[it]?.alerts(ui.now) } ?: emptyList(), ui.now)
                    }
                }
                // Pinned under the top bar once scrolled to, so a spot is
                // always one tap away.
                stickyHeader {
                    SingleChoiceSegmentedButtonRow(
                        Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).padding(vertical = 6.dp),
                    ) {
                        val tabs = order.map { it.file to it.label } + ("buoys" to "Buoys")
                        tabs.forEachIndexed { i, (key, label) ->
                            SegmentedButton(
                                selected = key == tab,
                                onClick = {
                                    picked = key
                                    // Start the spot at its top: the picker at the top
                                    // of the screen, Today's pick scrolled away.
                                    scope.launch { list.scrollToItem(1) }
                                },
                                shape = SegmentedButtonDefaults.itemShape(i, tabs.size),
                            ) { Text(label) }
                        }
                    }
                }
                if (spot != null) {
                    spotItems(spot, ui.feeds[spot], ui.now, ui.status, ui.buoys, openConditions = { k ->
                        open(when (k) { "cams" -> Screen.Cams(spot); "wind" -> Screen.Wind(spot); "replay" -> Screen.Replay(spot); else -> Screen.Tides })
                    }) { open(Screen.Buoy(it)) }
                } else {
                    buoyItems(ui.buoys, ui.now) { open(Screen.Buoy(it)) }
                }
            }
        }
    }
}
