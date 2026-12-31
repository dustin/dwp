package pro.downwind.phone

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.BuoysFeed
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.ForecastHour
import pro.downwind.wear.feed.MyRun
import pro.downwind.wear.feed.Counts
import pro.downwind.wear.feed.Pick
import pro.downwind.wear.feed.PickOption
import pro.downwind.wear.feed.RunClock
import pro.downwind.wear.feed.RunCmd
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.feed.Summary
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import pro.downwind.wear.feed.parts
import java.time.Duration
import java.time.Instant
import java.util.Locale
import kotlin.math.roundToInt

// The conditions, as on the watches and the iPhone: Today's pick on top,
// then a spot picker over that spot's page, and Runs today on each.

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
    /** Every live buoy (buoys.json): the Buoys tab and buoy screens. */
    val buoys: BuoysFeed? = null,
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

/** The spots' feeds and the summary. A failed fetch keeps the last good one and says so. */
object Store {
    private val state = MutableStateFlow(UiState(feeds = FeedCache.all(), summary = FeedCache.lastSummary(), buoys = FeedCache.lastBuoys()))
    val ui: StateFlow<UiState> = state.asStateFlow()

    fun tick() = state.update { it.copy(now = Instant.now()) }

    // Refreshed only while something that shows these feeds is on screen
    // (Conditions, a buoy, the run screen): Dustin, 2026-12-27, "if we're
    // not looking at it, we don't need data from it". The cached copies
    // show meanwhile, so a screen opens at once and then refreshes.
    private val holds = MutableStateFlow(0)
    /** How many screens on show read the feeds (HoldFeeds). */
    val held: StateFlow<Int> = holds.asStateFlow()
    fun hold() = holds.update { it + 1 }
    fun release() = holds.update { maxOf(0, it - 1) }

    suspend fun refresh() {
        if (state.value.loading) return
        state.update { it.copy(loading = true, now = Instant.now()) }
        var summary: Summary? = null
        var gotBuoys: BuoysFeed? = null
        val failures = java.util.Collections.synchronizedList(mutableListOf<Throwable>())
        val results = coroutineScope {
            val sum = async { runCatching { FeedCache.fetchSummary() }.onFailure { failures.add(it) }.getOrNull() }
            // Only their own screens: a failed fetch keeps the last ones, says nothing.
            val buoys = async { runCatching { FeedCache.recentBuoys() }.getOrNull() }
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
    }
}

/**
 * Today's pick, as the hub's card shows it: the spot, its rideable window,
 * the peak, a strip of the hours left today, and the other spot's window.
 * Mirrors apps/apple/Shared/PickView.swift.
 */
@Composable
fun PickCard(pick: Pick?, hours: List<ForecastHour>, alerts: List<pro.downwind.wear.feed.SurfAlert>, now: Instant) {
    Column(
        Modifier.fillMaxWidth().padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("TODAY'S PICK", color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            if (pick != null) Text("as of ${FeedTime.clock(pick.stamp)}", color = Secondary, fontSize = 12.sp)
        }
        val w = pick?.window
        val label = pick?.label
        when {
            pick != null && w != null && label != null -> {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(label, fontSize = 28.sp, fontWeight = FontWeight.SemiBold)
                    Text("${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}", fontSize = 20.sp, fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(bottom = 2.dp))
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("~${kn(w.peak)} ${windUnit()}${pick.peakDir?.let { " $it°" } ?: ""}", fontSize = 15.sp)
                    ClassBadge(pick.peakClass)
                }
                if (hours.isNotEmpty()) ClassStrip(hours)
                pick.others.forEach { OtherLine(it) }
            }
            pick != null -> {
                Text(
                    if (pick.dark) "Dark, see you tomorrow" else "Nothing looks rideable today",
                    fontSize = 20.sp, fontWeight = FontWeight.SemiBold,
                )
                pick.others.forEach { OtherLine(it) }
            }
            else -> Text("No forecast for today yet", color = Secondary, fontSize = 14.sp)
        }
        AlertLines(alerts, now)
    }
}

@Composable
private fun OtherLine(o: PickOption) {
    val w = o.window
    Text(
        if (w != null) "${o.label} ${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}, ~${kn(w.peak)} ${windUnit()}" else "${o.label}: not rideable",
        color = Secondary, fontSize = 14.sp,
    )
}

/** Riders from my crews in the run lines (#95). */
private val CrewBlue = Color(0xFF2F7FD8)

// Runs today: who's going and my own say. Mirrors apps/apple/Shared/RunCard.swift
// and the Wear OS app's RunCard.kt.

private sealed interface Sheet {
    data class Going(val old: MyRun?) : Sheet
    data class Rate(val run: MyRun) : Sheet
}

@Composable
fun RunCard(spot: Spot, counts: Counts?, suggest: String?, now: Instant) {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val mine = log.mine(spot, RunClock.day(now))
    var sheet by remember { mutableStateOf<Sheet?>(null) }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("Runs today", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        val crowd = counts?.runs ?: emptyList()
        if (crowd.isEmpty()) Text("Nobody's said yet", fontSize = 14.sp, color = Secondary)
        val crews by LiveAlerts.crews.collectAsState()
        val crew = crews.filter { it.real }.flatMap { it.riders }.map { it.lowercase() }.toSet()
        crowd.forEach { r ->
            Text(
                buildAnnotatedString {
                    r.parts(crew).forEach { p -> if (p.crew) withStyle(SpanStyle(color = CrewBlue)) { append(p.text) } else append(p.text) }
                },
                fontSize = 14.sp,
            )
        }
        mine.forEach { m -> MyRunRow(m, now, runs) { sheet = it } }
        val goingAlready = mine.any { it.at != null && it.outcome == null }
        FilledTonalButton(onClick = { sheet = Sheet.Going(null) }) { Text(if (goingAlready) "Another run" else "I'm going") }
    }

    when (val s = sheet) {
        is Sheet.Going -> TimeDialog(
            "Starting at",
            RunClock.quarters(RunClock.minutes(now) - 30, 19 * 60),
            s.old?.at ?: suggest,
            onDismiss = { sheet = null },
        ) { at ->
            runs.going(spot, at, s.old, now)
            sheet = null
        }
        is Sheet.Rate -> RateDialog(s.run.score ?: 7, onDismiss = { sheet = null }) { score ->
            runs.say(RunCmd.RATE, s.run.run, score)
            sheet = null
        }
        null -> {}
    }
}

/** One of my runs and what's next for it. Went comes from a recorded run (#71), so there's no Went or Didn't to tap. */
@Composable
private fun MyRunRow(run: MyRun, now: Instant, runs: Runs, open: (Sheet) -> Unit) {
    val started = run.at?.let { RunClock.minutes(it) }?.let { RunClock.minutes(now) >= it } ?: true
    val hour = String.format(Locale.US, "%02d", run.hour)
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        when {
            run.outcome == RunCmd.WENT -> {
                val score = run.score
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (score != null) {
                        Bold("You went at $hour, $score/10")
                        TextButton(onClick = { open(Sheet.Rate(run)) }) { Text("Change rating") }
                    } else {
                        Bold("You went at $hour. How was it?")
                        FilledTonalButton(onClick = { open(Sheet.Rate(run)) }) { Text("Rate it") }
                    }
                }
            }
            run.outcome == RunCmd.DIDNT_GO -> Text("You didn't go at $hour", fontSize = 14.sp) // from an older app
            run.at != null -> {
                Bold("You're going at ${run.at}")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (!started) FilledTonalButton(onClick = { open(Sheet.Going(run)) }) { Text("Change") }
                    FilledTonalButton(onClick = { runs.say(RunCmd.NOT_GOING, run.run) }) { Text("Not going") }
                }
            }
        }
    }
}

/** How was it, for one run: the end-of-run screen and the run log (#71). Nothing when there's no run to rate. */
@Composable
fun RateRun(run: String?) {
    if (run == null) return
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val score = log.mine[run]?.score
    var rating by remember { mutableStateOf(false) }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Bold(score?.let { "You rated it $it/10" } ?: "How was it?")
        FilledTonalButton(onClick = { rating = true }) { Text(if (score == null) "Rate it" else "Change rating") }
    }
    if (rating) RateDialog(score ?: 7, onDismiss = { rating = false }) {
        runs.say(RunCmd.RATE, run, it)
        rating = false
    }
}

@Composable
private fun Bold(text: String) = Text(text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)

/** A start time in quarter hours. */
@Composable
private fun TimeDialog(title: String, times: List<String>, start: String?, onDismiss: () -> Unit, done: (String) -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            if (times.isEmpty()) {
                Text("No times left today", color = Secondary)
            } else {
                val first = start?.let { times.indexOf(it) }?.takeIf { it >= 0 } ?: 0
                LazyColumn(
                    Modifier.heightIn(max = 320.dp),
                    state = androidx.compose.foundation.lazy.rememberLazyListState(maxOf(0, first - 2)),
                ) {
                    itemsIndexed(times) { i, t ->
                        Text(
                            t,
                            fontSize = 20.sp,
                            fontWeight = if (i == first) FontWeight.Bold else FontWeight.Normal,
                            color = if (i == first) Color.White else Color.White.copy(alpha = 0.85f),
                            modifier = Modifier.fillMaxWidth().clickable { done(t) }.padding(vertical = 10.dp),
                        )
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/** How was it, 0–10. */
@Composable
private fun RateDialog(start: Int, onDismiss: () -> Unit, done: (Int) -> Unit) {
    var v by remember { mutableFloatStateOf(start.toFloat()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("How was it?") },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text("${v.roundToInt()}/10", fontSize = 32.sp, fontWeight = FontWeight.Bold)
                Slider(value = v, onValueChange = { v = it }, valueRange = 0f..10f, steps = 9)
            }
        },
        confirmButton = { TextButton(onClick = { done(v.roundToInt()) }) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/** While this is composed, the spot feeds refresh (Store.hold). */
@Composable
fun HoldFeeds() {
    DisposableEffect(Unit) {
        Store.hold()
        onDispose { Store.release() }
    }
}
