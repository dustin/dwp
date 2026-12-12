package pro.downwind.wear.ui

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material.Text
import pro.downwind.wear.Asks

private val Blue = Color(0xFF0A84FF)
private val Off = Color(0xFF2C2C2E)

/** "Tell me when close" on a rider's Out now page: blue with the times once asked (#76). */
@Composable
internal fun AskButton(rider: String, open: () -> Unit) {
    val list by Asks.list.collectAsState()
    val a = list.firstOrNull { it.rider == rider && (it.every || it.day == Asks.today()) }
    Text(
        "🔔 " + (a?.let { it.times + " · " + if (it.every) "every run" else "today" } ?: "Tell me when close"),
        fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
        modifier = Modifier.padding(top = 4.dp).background(if (a == null) Off else Blue, RoundedCornerShape(16.dp))
            .clickable(onClick = open).padding(horizontal = 10.dp, vertical = 6.dp),
    )
}

/**
 * Any number of times out, today or every run; Notify me / Update, Stop.
 * Mirrors apps/apple/App/ArrivalAsk.swift. Sent from the watch itself
 * (WearPush), shared with the phone (Asks).
 */
@Composable
internal fun AskScreen(rider: String, hasDestination: Boolean, done: () -> Unit) {
    val context = LocalContext.current
    val asked = remember(rider) { Asks.ask(rider) }
    var minutes by remember(rider) { mutableStateOf(asked?.minutes?.toSet() ?: setOf(15)) }
    var every by remember(rider) { mutableStateOf(asked?.every ?: false) }
    val perm = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    val name = rider.replaceFirstChar { it.uppercase() }
    fun set(ms: List<Int>) {
        Asks.set(rider, ms, every)
        if (ms.isNotEmpty() && Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            perm.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
        done()
    }
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 28.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        item { Text("$name's close", fontSize = 15.sp, fontWeight = FontWeight.Bold) }
        item {
            Text(
                if (hasDestination) "Minutes from the destination" else "No destination on this run yet. Alerts start once one is set.",
                fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center,
            )
        }
        Asks.minuteChoices.chunked(3).forEach { row ->
            item {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    row.forEach { m ->
                        val on = m in minutes
                        Pill("$m", on, Modifier.width(44.dp)) { minutes = if (on) minutes - m else minutes + m }
                    }
                }
            }
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Pill("Today", !every, Modifier.width(66.dp)) { every = false }
                Pill("Every run", every, Modifier.width(76.dp)) { every = true }
            }
        }
        item {
            Pill(if (asked == null) "Notify me" else "Update", minutes.isNotEmpty(), Modifier.fillMaxWidth()) {
                if (minutes.isNotEmpty()) set(minutes.toList())
            }
        }
        if (asked != null) {
            item {
                Text(
                    "Stop", color = Color(0xFFFF453A), fontSize = 14.sp,
                    modifier = Modifier.clickable { set(emptyList()) }.padding(6.dp),
                )
            }
        }
        item { Text("Back", color = Secondary, fontSize = 12.sp, modifier = Modifier.clickable(onClick = done).padding(6.dp)) }
    }
}

@Composable
private fun Pill(label: String, on: Boolean, modifier: Modifier, tap: () -> Unit) {
    Box(
        modifier.background(if (on) Blue else Off, RoundedCornerShape(16.dp)).clickable(onClick = tap).padding(vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
