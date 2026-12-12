package pro.downwind.wear.ui

import android.Manifest
import android.app.Application
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.result.contract.ActivityResultContracts
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.background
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
import androidx.wear.compose.material.MaterialTheme
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import pro.downwind.wear.Pages
import pro.downwind.wear.Runs
import pro.downwind.wear.Updates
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
 * Today's pick first (with Start run), then Who's out, then one page per spot (the pick's first),
 * then your name and runs. While a run records, the run screen replaces them. Swipe sideways and scroll
 * (or turn the crown) for the rest. Refreshes on every return to the screen
 * and every 30 s while there. Each page keeps its own 10 s clock for ages
 * (rememberNow), so a tick redraws only the page on screen.
 */
class MainActivity : ComponentActivity() {
    private val store: Store by viewModels()

    /** Live run alerts are on in the phone app: may this watch show them? The answer goes to the phone. */
    private val askNotify = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        pro.downwind.wear.Pairing.tellPhone(this)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                Recorder.resumeIfNeeded() // a run whose service didn't come back
                pro.downwind.wear.WearPush.refresh() // the group's "nearly there" asks, made on the phone too
                RunUploads.kick()
                var refreshed = 0L
                while (isActive) {
                    val runs = Runs.get(this@MainActivity)
                    if (Recorder.ui.value.running) {
                        // During a run only the wind field reads this: every 5 min is
                        // plenty, and the radio is for the live track.
                        if (System.currentTimeMillis() - refreshed > 300_000) {
                            store.refresh()
                            refreshed = System.currentTimeMillis()
                        }
                    } else {
                        store.refresh()
                        refreshed = System.currentTimeMillis()
                        runs.kick() // anything still in the run outbox, in the background
                        runs.log.value.account?.takeIf { it.status == "linked" }?.name?.let { rider ->
                            RunPrefs.refresh(rider) // the start screen's foils and boards
                            RunUploads.linked()
                        }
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
        setContent { App(store) }
    }

    // A complication or tile tap while the app is already open.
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
    private val state = MutableStateFlow(UiState(feeds = FeedCache.all(), summary = FeedCache.lastSummary()))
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
        val failures = java.util.Collections.synchronizedList(mutableListOf<Throwable>())
        val results = coroutineScope {
            val sum = async { runCatching { FeedCache.fetchSummary() }.onFailure { failures.add(it) }.getOrNull() }
            val spots = Spot.entries.map { s ->
                async { s to runCatching { FeedCache.fetch(s) }.onFailure { failures.add(it) }.getOrNull() }
            }.awaitAll()
            summary = sum.await()
            spots
        }
        val ok = results.all { it.second != null } && summary != null
        val got = results.mapNotNull { (s, f) -> f?.let { s to it } }.toMap()
        val at = Instant.now()
        state.update {
            it.copy(
                feeds = it.feeds + got,
                summary = summary ?: it.summary,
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

@Composable
private fun Browse(store: Store, ui: UiState, onStart: () -> Unit) {
    val order = ui.order
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val me = log.account?.takeIf { it.status == "linked" }?.name
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val life by lifecycle.currentStateFlow.collectAsState()
    // Page 0 is Today's pick, then Who's out, the spots, and your name last.
    val count = order.size + 3
    val pager = rememberPagerState { count }
    val requested by store.requestedPage.collectAsState()
    LaunchedEffect(requested, order) {
        val page = requested ?: return@LaunchedEffect
        val i = when (page) {
            Pages.PICK -> 0
            Pages.OUT -> 1
            else -> order.indexOfFirst { it.file == page }.let { if (it < 0) -1 else it + 2 }
        }
        if (i >= 0) pager.scrollToPage(i)
        store.requestedPage.value = null
    }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        HorizontalPager(
            state = pager,
            modifier = Modifier.fillMaxSize(),
            key = { if (it == 0) "pick" else if (it == 1) "out" else order.getOrNull(it - 2)?.file ?: "you" },
        ) { i ->
            // This page's own clock: ticks only while it is composed (on screen or mid-swipe).
            val now = rememberNow()
            when {
                i == 0 -> {
                    val pick = ui.pick
                    PickPage(
                        pick,
                        pick?.spot?.let { ui.feeds[it]?.forecast?.hours } ?: emptyList(),
                        pick?.spot?.let { ui.feeds[it]?.people },
                        now,
                        ui.status(now),
                        pick?.spot?.let { ui.feeds[it]?.alerts(now) } ?: emptyList(),
                        onStart,
                    )
                }
                // GPS, compass and polling start once the swipe has settled on this page.
                i == 1 -> WhosOutPage(
                    me,
                    visible = pager.currentPage == 1 && !pager.isScrollInProgress && life.isAtLeast(Lifecycle.State.RESUMED),
                )
                i < count - 1 -> {
                    val spot = order[i - 2]
                    SpotPage(spot, ui.feeds[spot], now, ui.status(now))
                }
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
    }
}
