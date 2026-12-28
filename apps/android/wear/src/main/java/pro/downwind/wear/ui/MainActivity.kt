package pro.downwind.wear.ui

import android.Manifest
import android.app.Application
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.result.contract.ActivityResultContracts
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.CompactChip
import androidx.wear.compose.material.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.wear.ambient.AmbientLifecycleObserver
import androidx.wear.compose.material.SwipeToDismissBox
import androidx.wear.compose.foundation.rememberSwipeToDismissBoxState
import androidx.wear.compose.material.MaterialTheme
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import pro.downwind.wear.Pages
import pro.downwind.wear.Runs
import pro.downwind.wear.Updates
import pro.downwind.wear.feed.BuoysFeed
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.Pick
import pro.downwind.wear.feed.Summary
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.RunUploads
import java.time.Duration
import java.time.Instant

/**
 * Today's pick (with Start run, then Conditions and Buoys, which open the
 * spots' and buoys' screens over it), then Who's out, then your name and
 * runs: three pages, not one per spot (dwp #87). While a run records, the run screen replaces them. Swipe sideways and scroll
 * (or turn the crown) for the rest. Refreshes on every return to the screen
 * and every 30 s while there. Each page keeps its own 10 s clock for ages
 * (rememberNow), so a tick redraws only the page on screen.
 */
class MainActivity : ComponentActivity() {
    private val store: Store by viewModels()
    /** When the start screen's gear was last asked for, and for whom. */
    private var prefsAt = 0L
    private var prefsRider: String? = null

    /** Live run alerts are on in the phone app: may this watch show them? The answer goes to the phone. */
    private val askNotify = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        pro.downwind.wear.Pairing.tellPhone(this)
    }

    /** Dimmed (always-on) rather than off: the run screen stays, the feeds wait. */
    @Volatile private var ambient = false

    private val ambientObserver = AmbientLifecycleObserver(
        this,
        object : AmbientLifecycleObserver.AmbientLifecycleCallback {
            override fun onEnterAmbient(ambientDetails: AmbientLifecycleObserver.AmbientDetails) {
                ambient = true
            }

            override fun onExitAmbient() {
                ambient = false
                if (!Recorder.ui.value.running) lifecycleScope.launch { store.refresh() } // current when looked at
            }
        },
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycle.addObserver(ambientObserver)
        lifecycleScope.launch {
            // Keep screen on (Start screen): fully on from Start to Stop, so the watch face never takes over.
            Recorder.ui.map { it.running && RunPrefs.keepOn }.distinctUntilChanged().collect { on ->
                if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                Recorder.resumeIfNeeded() // a run whose service didn't come back
                pro.downwind.wear.WearPush.refresh() // the group's "nearly there" asks, made on the phone too
                RunUploads.kick()
                val runs = Runs.get(this@MainActivity)
                runs.kick() // anything still in the run outbox (it retries on its own)
                // The start screen's foils and boards on coming back (at most
                // every 15 min) and when the account becomes linked; not on a
                // timer (Dustin 2026-12-27: the least the app can do).
                launch {
                    runs.log.map { l -> l.account?.takeIf { it.status == "linked" }?.name }.distinctUntilChanged().collect { rider ->
                        if (rider == null) return@collect
                        // A wrist raise resumes the app: at most every 15 min.
                        val now = System.currentTimeMillis()
                        if (rider == prefsRider && now - prefsAt < 900_000) return@collect
                        prefsRider = rider
                        prefsAt = now
                        RunPrefs.refresh(rider)
                        RunUploads.linked()
                    }
                }
                // The conditions pages are what's on screen: their feeds every
                // 30 s, not while dimmed, every 5 min during a run.
                var refreshed = 0L
                while (isActive) {
                    if (Recorder.ui.value.running) {
                        // During a run only the wind field reads this: every 5 min is
                        // plenty, and the radio is for the live track.
                        if (System.currentTimeMillis() - refreshed > 300_000) {
                            store.refresh()
                            refreshed = System.currentTimeMillis()
                        }
                    } else if (!ambient) { // nobody is reading a dimmed conditions page
                        store.refresh()
                        refreshed = System.currentTimeMillis()
                    }
                    delay(30_000)
                }
            }
        }
        if (savedInstanceState == null) store.open(intent)
        if (savedInstanceState == null && Build.VERSION.SDK_INT >= 33 && pro.downwind.wear.LiveAlert.wanted(this) &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            askNotify.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
        setContent {
            Box(Modifier.fillMaxSize()) {
                App(store)
                // test mode (the emulator): a frame drawn over everything, so nothing moves
                if (pro.downwind.wear.record.TestMode.on) {
                    Box(Modifier.fillMaxSize().border(3.dp, Color(0xFFFFA000), CircleShape))
                }
            }
        }
    }

    // A complication or tile tap while the app is already open.
    /** A spare stem button during a run (#202, #193): sends the message on screen, arms then sends Need help, or drops a pin. */
    override fun onKeyDown(keyCode: Int, event: android.view.KeyEvent): Boolean {
        if (StemButton.isStem(keyCode) && event.repeatCount == 0 && Recorder.ui.value.running && RunMessages.press()) return true
        return super.onKeyDown(keyCode, event)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        store.open(intent)
    }
}

/** What the app knows about its own data. */
data class FetchStatus(
    val loading: Boolean,
    val behind: Boolean,
    val failedAt: Instant?,
    /** Why the last fetch failed, short ("UnknownHostException"). */
    val error: String? = null,
)

data class UiState(
    val feeds: Map<Spot, SpotFeed> = emptyMap(),
    val summary: Summary? = null,
    /** Every live buoy (buoys.json): the Buoys list and buoy screens. */
    val buoys: BuoysFeed? = null,
    val loading: Boolean = false,
    val failedAt: Instant? = null,
    val error: String? = null,
    /** When the feeds were last fetched successfully. */
    val fetchedAt: Instant? = null,
    /** When the feeds were last fetched or tried: the pick and page order go by it. Ages use each page's own clock. */
    val now: Instant = Instant.now(),
) {
    /** Today's pick, when it's for today. */
    val pick: Pick? get() = summary?.pickFor(now)

    /** Today's pick first, else Kīhei first. */
    val order: List<Spot>
        get() = if (pick?.spot == Spot.MALIKO) listOf(Spot.MALIKO, Spot.KIHEI) else listOf(Spot.KIHEI, Spot.MALIKO)

    /** Never fetched, or the last fetch is over a minute old (the app was off screen). */
    fun behind(now: Instant): Boolean =
        fetchedAt?.let { Duration.between(it, now) > Duration.ofMinutes(1) } ?: true

    fun status(now: Instant): FetchStatus = FetchStatus(loading, behind(now), failedAt, error)
}

/** The spots' feeds. A failed fetch keeps the last good one and says so. */
class Store(app: Application) : AndroidViewModel(app) {
    private val state = MutableStateFlow(UiState(feeds = FeedCache.all(), summary = FeedCache.lastSummary(), buoys = FeedCache.lastBuoys()))
    val ui: StateFlow<UiState> = state.asStateFlow()

    /** The page a complication or tile asked for, until the pager has gone there. */
    val requestedPage = MutableStateFlow<String?>(null)

    fun open(intent: Intent?) {
        intent?.getStringExtra(Pages.EXTRA)?.let { requestedPage.value = it }
    }

    suspend fun refresh() {
        if (state.value.loading) return
        state.update { it.copy(loading = true, now = Instant.now()) }
        var summary: Summary? = null
        var gotBuoys: BuoysFeed? = null
        val failures = java.util.Collections.synchronizedList(mutableListOf<Throwable>())
        val results = coroutineScope {
            val sum = async { runCatching { FeedCache.fetchSummary() }.onFailure { failures.add(it) }.getOrNull() }
            // Only their own screens: a failed fetch keeps the last ones, says nothing.
            // Not during a run: the radio is for the live track.
            val buoys = async { if (Recorder.ui.value.running) null else runCatching { FeedCache.recentBuoys() }.getOrNull() }
            val spots = Spot.entries.map { s ->
                async { s to runCatching { FeedCache.fetch(s) }.onFailure { failures.add(it) }.getOrNull() }
            }.awaitAll()
            summary = sum.await()
            gotBuoys = buoys.await()
            spots
        }
        val ok = results.all { it.second != null } && summary != null
        val got = results.mapNotNull { (s, f) -> f?.let { s to it } }.toMap()
        val at = Instant.now()
        state.update {
            it.copy(
                feeds = it.feeds + got,
                summary = summary ?: it.summary,
                buoys = gotBuoys ?: it.buoys,
                loading = false,
                fetchedAt = if (ok) at else it.fetchedAt,
                failedAt = if (ok) null else at,
                error = failures.firstOrNull()?.let { e ->
                    listOfNotNull(e::class.java.simpleName, e.message?.take(80)).joinToString(": ")
                },
                now = at,
            )
        }
        // Tiles and complications pick up what was just fetched.
        if (got.isNotEmpty()) Updates.push(getApplication())
    }
}

@Composable
fun App(store: Store) {
    val ui by store.ui.collectAsState()
    val rec by Recorder.ui.collectAsState()
    var starting by remember { mutableStateOf(false) }
    MaterialTheme {
        when {
            rec.running -> RunView(rec, ui.feeds)
            rec.phase == Recorder.Phase.DONE -> SummaryScreen(rec)
            starting -> Box(Modifier.fillMaxSize().background(Color.Black)) {
                StartScreen { starting = false }
                CompactChip(
                    onClick = { starting = false },
                    label = { Text("Cancel", fontSize = 11.sp, textAlign = TextAlign.Center) },
                    colors = ChipDefaults.secondaryChipColors(),
                    modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp),
                )
            }
            else -> Browse(store, ui) { starting = true }
        }
    }
}

/** What's open over the pages (from the pick page, a complication or a tile). */
sealed interface Route {
    data object Conditions : Route
    data object Buoys : Route
    data class SpotPage(val spot: Spot) : Route
    data class BuoyPage(val site: String) : Route
}

@Composable
private fun Browse(store: Store, ui: UiState, onStart: () -> Unit) {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val me = log.account?.takeIf { it.status == "linked" }?.name
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val life by lifecycle.currentStateFlow.collectAsState()
    // Today's pick, Who's out, your name. The spots and buoys open from the pick page.
    val count = 3
    val pager = rememberPagerState { count }
    val stack = remember { mutableStateListOf<Route>() }
    val requested by store.requestedPage.collectAsState()
    LaunchedEffect(requested) {
        val page = requested ?: return@LaunchedEffect
        val spot = Spot.entries.firstOrNull { it.file == page }
        when {
            spot != null -> {
                pager.scrollToPage(0)
                stack.clear()
                stack.add(Route.SpotPage(spot))
            }
            page == Pages.PICK -> {
                stack.clear()
                pager.scrollToPage(0)
            }
            page == Pages.OUT -> {
                stack.clear()
                pager.scrollToPage(1)
            }
        }
        store.requestedPage.value = null
    }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        HorizontalPager(
            state = pager,
            modifier = Modifier.fillMaxSize(),
            key = { listOf("pick", "out", "you")[it] },
        ) { i ->
            // This page's own clock: ticks only while it is composed (on screen or mid-swipe).
            val now = rememberNow()
            when (i) {
                0 -> {
                    val pick = ui.pick
                    PickPage(
                        pick,
                        pick?.spot?.let { ui.feeds[it]?.forecast?.hours } ?: emptyList(),
                        pick?.spot?.let { ui.feeds[it]?.counts },
                        now,
                        ui.status(now),
                        pick?.spot?.let { ui.feeds[it]?.alerts(now) } ?: emptyList(),
                        onStart,
                    ) {
                        item { MenuChip("Conditions", conditionsLine(ui, now)) { stack.add(Route.Conditions) } }
                        item { MenuChip("Buoys", buoysLine(ui.buoys, now)) { stack.add(Route.Buoys) } }
                    }
                }
                // GPS, compass and polling start once the swipe has settled on this page.
                1 -> WhosOutPage(
                    me,
                    visible = stack.isEmpty() && pager.currentPage == 1 && !pager.isScrollInProgress &&
                        life.isAtLeast(Lifecycle.State.RESUMED),
                )
                else -> AccountPage()
            }
        }
        // Which page, as dots along the bottom.
        Row(
            Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            (0 until count).forEach { i ->
                Box(
                    Modifier.size(5.dp).background(
                        if (i == pager.currentPage) Color.White else Color.White.copy(alpha = 0.35f),
                        CircleShape,
                    ),
                )
            }
        }
        // What's open over the pages: swipe right (or back) to close it.
        stack.lastOrNull()?.let { top ->
            val pop: () -> Unit = { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }
            BackHandler(onBack = pop)
            // A fresh swipe state per screen, so the next one doesn't open already dismissed.
            key(stack.size, top) {
                val dismiss = rememberSwipeToDismissBoxState()
                SwipeToDismissBox(state = dismiss, onDismissed = pop) { isBackground ->
                    if (isBackground) {
                        Box(Modifier.fillMaxSize().background(Color.Black))
                    } else {
                        val now = rememberNow()
                        when (top) {
                            Route.Conditions -> ConditionsScreen(ui, now) { stack.add(Route.SpotPage(it)) }
                            Route.Buoys -> BuoysScreen(ui.buoys, now) { stack.add(Route.BuoyPage(it)) }
                            is Route.SpotPage -> Box(Modifier.fillMaxSize().background(Color.Black)) {
                                SpotPage(top.spot, ui.feeds[top.spot], now, ui.status(now), ui.buoys) {
                                    stack.add(Route.BuoyPage(it))
                                }
                            }
                            is Route.BuoyPage -> BuoyScreen(ui.buoys?.buoy(top.site), now)
                        }
                    }
                }
            }
        }
    }
}
