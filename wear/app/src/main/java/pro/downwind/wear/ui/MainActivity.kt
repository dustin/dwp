package pro.downwind.wear.ui

import android.app.Application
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
import pro.downwind.wear.Updates
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import java.time.Duration
import java.time.Instant

/**
 * One page per spot, best bet first; swipe sideways between them and scroll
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
                    delay(30_000)
                }
            }
        }
        setContent { App(store) }
    }
}

/** What the app knows about its own data. */
data class FetchStatus(val loading: Boolean, val behind: Boolean, val failedAt: Instant?)

data class UiState(
    val feeds: Map<Spot, SpotFeed> = emptyMap(),
    val loading: Boolean = false,
    val failedAt: Instant? = null,
    /** When the feeds were last fetched successfully. */
    val fetchedAt: Instant? = null,
    val now: Instant = Instant.now(),
) {
    /** The best bet first, else Kīhei first. */
    val order: List<Spot>
        get() = if (feeds[Spot.MALIKO]?.rating?.best == true && feeds[Spot.KIHEI]?.rating?.best != true) {
            listOf(Spot.MALIKO, Spot.KIHEI)
        } else {
            listOf(Spot.KIHEI, Spot.MALIKO)
        }

    /** Never fetched, or the last fetch is over a minute old (the app was off screen). */
    val behind: Boolean
        get() = fetchedAt?.let { Duration.between(it, now) > Duration.ofMinutes(1) } ?: true

    val status: FetchStatus get() = FetchStatus(loading, behind, failedAt)
}

/** The spots' feeds. A failed fetch keeps the last good one and says so. */
class Store(app: Application) : AndroidViewModel(app) {
    private val state = MutableStateFlow(UiState(feeds = FeedCache.all()))
    val ui: StateFlow<UiState> = state.asStateFlow()

    fun tick() = state.update { it.copy(now = Instant.now()) }

    suspend fun refresh() {
        if (state.value.loading) return
        state.update { it.copy(loading = true, now = Instant.now()) }
        val results = coroutineScope {
            Spot.entries.map { s -> async { s to runCatching { FeedCache.fetch(s) }.getOrNull() } }.awaitAll()
        }
        val ok = results.all { it.second != null }
        val got = results.mapNotNull { (s, f) -> f?.let { s to it } }.toMap()
        val at = Instant.now()
        state.update {
            it.copy(
                feeds = it.feeds + got,
                loading = false,
                fetchedAt = if (ok) at else it.fetchedAt,
                failedAt = if (ok) null else at,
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
        val pager = rememberPagerState { order.size }
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            HorizontalPager(state = pager, modifier = Modifier.fillMaxSize(), key = { order[it] }) { i ->
                val spot = order[i]
                SpotPage(spot, ui.feeds[spot], ui.now, ui.status)
            }
            // Which page, as dots along the bottom.
            Row(
                Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                order.indices.forEach { i ->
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
