package pro.downwind.phone

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MultiChoiceSegmentedButtonRow
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Asks

/**
 * "Tell me when they're close" (#75, #76), like apps/apple/Phone/LiveAlertsView.swift's
 * ArrivalBell: a bell per rider (live map cards, Notify me), blue once asked; a
 * tap picks any number of minutes out and today or every run. Only you are
 * told; your watch shares the list (Asks).
 */
@Composable
fun ArrivalBell(rider: String, showMinutes: Boolean = false) {
    val context = LocalContext.current
    val list by Asks.list.collectAsState()
    val a = list.firstOrNull { it.rider == rider && (it.every || it.day == Asks.today()) }
    var editing by remember { mutableStateOf(false) }
    val perm = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { LiveAlerts.refresh() }
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(36.dp).background(if (a == null) Color(0x22888888) else MaterialTheme.colorScheme.primary, CircleShape)
                .clickable { editing = true },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Filled.Notifications,
                contentDescription = if (a == null) "Tell me when ${rider.replaceFirstChar { it.uppercase() }}'s close" else "Nearly there: ${a.label}",
                tint = if (a == null) Secondary else Color.White,
                modifier = Modifier.size(20.dp),
            )
        }
        if (showMinutes && a != null) {
            Text(a.times, fontSize = 11.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary)
        }
    }
    if (editing) {
        ArrivalDialog(rider, a, close = { editing = false }) { minutes, every ->
            Asks.set(rider, minutes, every)
            if (minutes.isNotEmpty() && Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) {
                perm.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
            editing = false
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ArrivalDialog(rider: String, asked: Asks.Ask?, close: () -> Unit, set: (List<Int>, Boolean) -> Unit) {
    var minutes by remember { mutableStateOf(asked?.minutes?.toSet() ?: setOf(15)) }
    var every by remember { mutableStateOf(asked?.every ?: false) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Tell me when ${rider.replaceFirstChar { it.uppercase() }}'s close") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Minutes from the destination set on the run, by its ETA. Pick any. Only you are told.", fontSize = 14.sp, color = Secondary)
                val ms = Asks.minuteChoices
                MultiChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    ms.forEachIndexed { i, m ->
                        SegmentedButton(
                            checked = m in minutes, onCheckedChange = { on -> minutes = if (on) minutes + m else minutes - m },
                            shape = SegmentedButtonDefaults.itemShape(i, ms.size), icon = {},
                        ) { Text("$m") }
                    }
                }
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    listOf(false to "Today", true to "Every run").forEachIndexed { i, (v, label) ->
                        SegmentedButton(
                            selected = every == v, onClick = { every = v },
                            shape = SegmentedButtonDefaults.itemShape(i, 2), icon = {},
                        ) { Text(label) }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { set(minutes.toList(), every) }, enabled = minutes.isNotEmpty()) {
                Text(if (asked == null) "Notify me" else "Update")
            }
        },
        dismissButton = {
            if (asked != null) {
                TextButton(onClick = { set(emptyList(), false) }) { Text("Stop telling me", color = MaterialTheme.colorScheme.error) }
            } else {
                TextButton(onClick = close) { Text("Cancel") }
            }
        },
    )
}
