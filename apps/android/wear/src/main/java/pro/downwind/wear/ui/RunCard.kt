package pro.downwind.wear.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.CompactChip
import androidx.wear.compose.material.Picker
import androidx.wear.compose.material.Text
import androidx.wear.compose.material.dialog.Dialog
import androidx.wear.compose.material.rememberPickerState
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.MyRun
import pro.downwind.wear.feed.People
import pro.downwind.wear.feed.RunClock
import pro.downwind.wear.feed.RunCmd
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.line
import java.time.Instant
import java.util.Locale

// Who's going today and my own say: I'm going (at a time), then did you go,
// then how was it out of 10. On the pick page and each spot page. My taps
// show at once; the counts come back with the next feed. Mirrors
// apps/apple/Shared/RunCard.swift.

private sealed interface Sheet {
    data class Going(val old: MyRun?) : Sheet
    data object Went : Sheet
    data class Rate(val run: MyRun) : Sheet
}

@Composable
fun RunCard(spot: Spot, people: People?, suggest: String?, now: Instant) {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val mine = log.mine(spot, RunClock.day(now))
    var sheet by remember { mutableStateOf<Sheet?>(null) }

    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text("Runs today", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        val crowd = people?.runs ?: emptyList()
        if (crowd.isEmpty()) Text("Nobody's said yet", fontSize = 12.sp, color = Secondary)
        crowd.forEach { Text(it.line(), fontSize = 12.sp, textAlign = TextAlign.Center) }
        mine.forEach { m -> MyRunRow(m, now, runs) { sheet = it } }
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            val goingAlready = mine.any { it.at != null && it.outcome == null }
            Button(if (goingAlready) "Another" else "I'm going") { sheet = Sheet.Going(null) }
            Button("I went") { sheet = Sheet.Went }
        }
    }

    val s = sheet
    Dialog(showDialog = s != null, onDismissRequest = { sheet = null }) {
        when (s) {
            is Sheet.Going -> TimeSheet(
                "Starting at",
                RunClock.quarters(RunClock.minutes(now) - 30, 19 * 60),
                s.old?.at ?: suggest,
            ) { at ->
                runs.going(spot, at, s.old, now)
                sheet = null
            }
            Sheet.Went -> TimeSheet("Started at", RunClock.quarters(5 * 60, RunClock.minutes(now)), null) { at ->
                runs.went(spot, at, now)
                sheet = null
            }
            is Sheet.Rate -> RateSheet(s.run.score ?: 7) { score ->
                runs.say(RunCmd.RATE, s.run.run, score)
                sheet = null
            }
            null -> {}
        }
    }
}

@Composable
private fun Button(label: String, onClick: () -> Unit) = CompactChip(
    onClick = onClick,
    label = { Text(label, fontSize = 12.sp) },
    colors = ChipDefaults.secondaryChipColors(),
)

/** One of my runs and what's next for it. */
@Composable
private fun MyRunRow(run: MyRun, now: Instant, runs: Runs, open: (Sheet) -> Unit) {
    val started = run.at?.let { RunClock.minutes(it) }?.let { RunClock.minutes(now) >= it } ?: true
    val hour = String.format(Locale.US, "%02d", run.hour)
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        when {
            run.outcome == null && run.at != null && !started -> {
                Bold("You're going at ${run.at}")
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Button("Change") { open(Sheet.Going(run)) }
                    Button("Not going") { runs.say(RunCmd.NOT_GOING, run.run) }
                }
            }
            run.outcome == null -> {
                Bold("Did you go${run.at?.let { " at $it" } ?: ""}?")
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Button("Went") { runs.say(RunCmd.WENT, run.run) }
                    Button("Didn't") { runs.say(RunCmd.DIDNT_GO, run.run) }
                }
            }
            run.outcome == RunCmd.WENT -> {
                val score = run.score
                if (score != null) {
                    Bold("You went at $hour, $score/10")
                    Button("Change rating") { open(Sheet.Rate(run)) }
                } else {
                    Bold("How was it?")
                    Button("Rate it") { open(Sheet.Rate(run)) }
                }
                if (Runs.UNDO) Button("Undo \"went\"") { runs.undo(run) }
            }
            else -> {
                Text("You didn't go at $hour", fontSize = 12.sp)
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Button("Went after all") { runs.say(RunCmd.WENT, run.run) }
                    if (Runs.UNDO) Button("Undo") { runs.undo(run) }
                }
            }
        }
    }
}

@Composable
private fun Bold(text: String) = Text(text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)

/** A choice from a list, turned with the crown or swiped. */
@Composable
private fun Choose(title: String, options: List<String>, start: Int, done: (Int) -> Unit) {
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            if (options.isEmpty()) {
                Text("No times left today", fontSize = 12.sp, color = Secondary)
            } else {
                val state = rememberPickerState(
                    initialNumberOfOptions = options.size,
                    initiallySelectedOption = start.coerceIn(0, options.size - 1),
                    repeatItems = false,
                )
                val focus = remember { FocusRequester() }
                Picker(
                    state = state,
                    contentDescription = title,
                    modifier = Modifier.height(100.dp).padding(vertical = 4.dp).focusRequester(focus).focusable(),
                ) { i -> Text(options[i], fontSize = 22.sp) }
                LaunchedEffect(Unit) { focus.requestFocus() }
                CompactChip(onClick = { done(state.selectedOption) }, label = { Text("Done") })
            }
        }
    }
}

/** A start time in quarter hours. */
@Composable
private fun TimeSheet(title: String, times: List<String>, start: String?, done: (String) -> Unit) =
    Choose(title, times, start?.let { times.indexOf(it) }?.takeIf { it >= 0 } ?: 0) { done(times[it]) }

/** How was it, 0–10. */
@Composable
private fun RateSheet(start: Int, done: (Int) -> Unit) =
    Choose("How was it?", (0..10).map { "$it/10" }, start) { done(it) }
