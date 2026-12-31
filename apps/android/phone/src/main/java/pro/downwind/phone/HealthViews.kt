package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import pro.downwind.wear.feed.HealthLog
import pro.downwind.wear.feed.RunWindows
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import pro.downwind.wear.feed.Units

// The You page's Health extras card (HealthExtras.kt): when it last looked,
// Send older workouts with its progress, the last two weeks of workouts with
// where each stands, and All workouts by month. Drawn from the saved log
// only, never from Health Connect itself. Same as apps/apple HealthViews.

private val whenFmt get() = DateTimeFormatter.ofPattern("EEE ${Units.current.dateTimePattern}", Locale.US)
private val dayFmt get() = DateTimeFormatter.ofPattern(Units.current.datePattern, Locale.US)
private val clockFmt get() = DateTimeFormatter.ofPattern(Units.current.clockPattern, Locale.US)

private fun local(t: Double) = Instant.ofEpochMilli((t * 1000).toLong()).atZone(ZoneId.systemDefault())

fun healthSummary(c: Map<HealthLog.State, Int>): String = listOf(
    HealthLog.State.ON_RUN to "on runs", HealthLog.State.WAITING_FOR_SITE to "waiting for the site",
    HealthLog.State.TO_SEND to "waiting to send", HealthLog.State.NO_RUN to "no run",
).mapNotNull { (s, label) -> c[s]?.takeIf { it > 0 }?.let { "$it $label" } }.joinToString(" · ")

@Composable
fun HealthExtrasCard() {
    val log by HealthExtras.log.collectAsState()
    val runs by HealthExtras.runs.collectAsState()
    val working by HealthExtras.working.collectAsState()
    var asking by remember { mutableStateOf(false) }
    var all by remember { mutableStateOf(false) }
    val link = MaterialTheme.colorScheme.primary
    val recentFrom = System.currentTimeMillis() / 1000.0 - 14 * 86400
    val recent = log.sorted.filter { it.start > recentFrom }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("WORKOUT DETAILS", fontSize = 13.sp, color = Secondary)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Health Connect", fontSize = 15.sp)
                Text(
                    log.checked?.let { "Checked " + Instant.ofEpochMilli(it).atZone(ZoneId.systemDefault()).format(clockFmt) } ?: "Not checked yet",
                    fontSize = 13.sp, color = Secondary,
                )
            }
            Text(if (working) "Checking…" else "Check now", color = link, fontSize = 15.sp,
                modifier = Modifier.clickable(enabled = !working) { Health.refresh() })
        }
        val b = log.backfill
        if (b != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Sending older workouts", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text("Stop", color = link, fontSize = 13.sp, modifier = Modifier.clickable { HealthExtras.cancelOlder() })
            }
            val back = if (b.since <= 0.0) "all of them" else "back to " + local(b.since).format(dayFmt)
            Text(if (b.total > 0) "${b.done} of ${b.total} · $back" else "Looking… · $back", fontSize = 13.sp, color = Secondary)
            LinearProgressIndicator(progress = { if (b.total > 0) b.done.toFloat() / b.total else 0f }, modifier = Modifier.fillMaxWidth())
        } else {
            Text("Send older workouts…", color = link, fontSize = 15.sp, modifier = Modifier.clickable { asking = true })
        }
        Text("The last two weeks are checked every time. " + healthSummary(log.counts(runs)), fontSize = 13.sp, color = Secondary)
        if (recent.isEmpty()) Text("No water workouts in Health Connect in the last two weeks.", fontSize = 13.sp, color = Secondary)
        recent.forEach { WorkoutRow(it, runs) }
        if (log.items.size > recent.size) {
            Text("All workouts (${log.items.size})", color = link, fontSize = 15.sp, modifier = Modifier.clickable { all = true })
        }
        Text("\"Waiting for the site\" clears after the next publish, usually within the hour.", fontSize = 12.sp, color = Secondary)
    }
    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            title = { Text("Send older workouts that go with a run") },
            text = {
                Column {
                    listOf("Last 30 days" to 30, "Last 90 days" to 90, "Last year" to 365, "All of them" to null).forEach { (label, days) ->
                        Text(label, color = link, fontSize = 16.sp, modifier = Modifier.fillMaxWidth()
                            .clickable { asking = false; HealthExtras.sendOlder(days) }.padding(vertical = 10.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { asking = false }) { Text("Cancel") } },
        )
    }
    if (all) AllWorkouts(onClose = { all = false })
}

@Composable
fun WorkoutRow(item: HealthLog.Item, runs: RunWindows) {
    val (icon, color, text) = when (HealthLog.state(item, runs)) {
        HealthLog.State.ON_RUN -> Triple("✓", Color(0xFF30D158), runs.run(item.start, item.end)?.label?.let { "On run · $it" } ?: "On run")
        HealthLog.State.WAITING_FOR_SITE -> Triple("⏳", Color(0xFFFF9F0A), "Sent · waiting for the site")
        HealthLog.State.TO_SEND -> Triple("↑", Color(0xFF0A84FF), "Waiting to send")
        HealthLog.State.NO_RUN -> Triple("—", Secondary, "No run at that time")
    }
    Row(Modifier.fillMaxWidth().background(CardHigh, RoundedCornerShape(10.dp)).padding(10.dp)) {
        Text(icon, color = color, modifier = Modifier.width(22.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(local(item.start).format(whenFmt), fontSize = 15.sp)
            Text(text, fontSize = 13.sp, color = color)
            if (item.chips.isNotEmpty()) Text(item.chips.joinToString(" · "), fontSize = 12.sp, color = Secondary)
        }
        item.source?.let { Text(it.substringAfterLast('.'), fontSize = 12.sp, color = Secondary) }
    }
}

/** Every workout the phone has seen, by month, folded; "Not on a run" shows only those. */
@Composable
private fun AllWorkouts(onClose: () -> Unit) {
    val log by HealthExtras.log.collectAsState()
    val runs by HealthExtras.runs.collectAsState()
    var open by remember { mutableStateOf(setOf<String>()) }
    var notOnRun by remember { mutableStateOf(false) }
    val months = remember(log, runs) { log.months(runs) }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(Color.Black).padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("All workouts", fontSize = 22.sp, modifier = Modifier.weight(1f))
                TextButton(onClick = onClose) { Text("Done") }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Not on a run", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = notOnRun, onCheckedChange = { notOnRun = it })
            }
            LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                months.forEach { m ->
                    val items = if (notOnRun) m.items.filter { HealthLog.state(it, runs) != HealthLog.State.ON_RUN } else m.items
                    if (items.isEmpty()) return@forEach
                    val expanded = notOnRun || m.month in open
                    item(key = "h-" + m.month) {
                        Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp))
                            .clickable { open = if (m.month in open) open - m.month else open + m.month }.padding(10.dp)) {
                            Text((if (expanded) "▾ " else "▸ ") + m.month, fontSize = 15.sp)
                            Text(healthSummary(m.counts), fontSize = 13.sp, color = Secondary)
                        }
                    }
                    if (expanded) items(items, key = { it.id }) { WorkoutRow(it, runs) }
                }
            }
        }
    }
}
