package pro.downwind.wear.ui

import android.app.Application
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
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
import java.time.Duration
import java.time.Instant

/**
 * Today's pick first, then one page per spot (the pick's first); swipe sideways between them and scroll
 * (or turn the crown) for the rest. Refreshes on every return to the screen
 * and every 30 s while there; ages tick every 10 s.
 */
class MainActivity : ComponentActivity() {
    private val store: Store by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                launch {
                    while (isActive) {
                        store.tick()
                        delay(10_000)
                    }
                }
                while (isActive) {
                    store.refresh()
                    Runs.get(this@MainActivity).kick() // anything still in the run outbox, in the background
                    delay(30_000)
                }
            }
        }
        if (savedInstanceState == null) store.open(intent)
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
    val now: Instant = Instant.now(),
) {
    /** Today's pick, when it's for today. */
    val pick: Pick? get() = summary?.pickFor(now)

    /** Today's pick first, else Kīhei first. */
    val order: List<Spot>
        get() = if (pick?.spot == Spot.MALIKO) listOf(Spot.MALIKO, Spot.KIHEI) else listOf(Spot.KIHEI, Spot.MALIKO)

    /** Never fetched, or the last fetch is over a minute old (the app was off screen). */
    val behind: Boolean
        get() = fetchedAt?.let { Duration.between(it, now) > Duration.ofMinutes(1) } ?: true

    val status: FetchStatus get() = FetchStatus(loading, behind, failedAt, error)
}

/** The spots' feeds. A failed fetch keeps the last good one and says so. */
class Store(app: Application) : AndroidViewModel(app) {
    private val state = MutableStateFlow(UiState(feeds = FeedCache.all(), summary = FeedCache.lastSummary()))
    val ui: StateFlow<UiState> = state.asStateFlow()

    fun tick() = state.update { it.copy(now = Instant.now()) }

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
    MaterialTheme {
        val order = ui.order
        // Page 0 is Today's pick, then the spots, then your name last.
        val pager = rememberPagerState { order.size + 2 }
        val requested by store.requestedPage.collectAsState()
        LaunchedEffect(requested, order) {
            val page = requested ?: return@LaunchedEffect
            val i = if (page == Pages.PICK) 0 else order.indexOfFirst { it.file == page } + 1
            if (i >= 0) pager.scrollToPage(i)
            store.requestedPage.value = null
        }
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            HorizontalPager(
                state = pager,
                modifier = Modifier.fillMaxSize(),
                key = { if (it == 0) "pick" else order.getOrNull(it - 1)?.file ?: "you" },
            ) { i ->
                if (i == 0) {
                    val pick = ui.pick
                    PickPage(
                        pick,
                        pick?.spot?.let { ui.feeds[it]?.forecast?.hours } ?: emptyList(),
                        pick?.spot?.let { ui.feeds[it]?.people },
                        ui.now,
                        ui.status,
                    )
                } else if (i <= order.size) {
                    val spot = order[i - 1]
                    SpotPage(spot, ui.feeds[spot], ui.now, ui.status)
                } else {
                    AccountPage()
                }
            }
            // Which page, as dots along the bottom.
            Row(
                Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                (0..order.size + 1).forEach { i ->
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
}
