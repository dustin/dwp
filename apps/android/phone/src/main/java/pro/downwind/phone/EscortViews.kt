package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.EscortInfo
import pro.downwind.wear.feed.EscortKind
import pro.downwind.wear.feed.LiveTrails
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.record.Recorder

/** The live map's line about escort mode (#68): a button to start it, or what it's sharing and a Stop. */
@Composable
fun EscortBar(trails: List<LiveTrails.Trail>) {
    val e by Escort.ui.collectAsState()
    val rec by Recorder.ui.collectAsState()
    var setup by remember { mutableStateOf(false) }
    val info = e.info
    if (info != null) {
        Row(Modifier.fillMaxWidth().padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(EscortKind.of(info.kind)?.icon ?: "⚓", fontSize = 20.sp)
            Column(Modifier.weight(1f)) {
                Text("Sharing as ${info.label ?: EscortKind.of(info.kind)?.label ?: "escort"}", fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val with = if (info.riders.isEmpty()) null else "with " + info.riders.joinToString(", ") { r -> r.replaceFirstChar { it.uppercase() } }
                val status = e.problem ?: e.failing?.let { "Not getting through ($it), retrying" }
                    ?: listOfNotNull(with, e.sentAt?.let { "sent ${OutText.age(System.currentTimeMillis() / 1000.0 - it)} ago" } ?: "starting…").joinToString(" · ")
                Text(status, fontSize = 12.sp, color = if (e.failing != null) OldColor else Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            TextButton(onClick = { setup = true }) { Text("Edit") }
            Button(onClick = { Escort.stop() }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFE5322D))) { Text("Stop") }
        }
    } else if (rec.phase != Recorder.Phase.RUNNING && rec.phase != Recorder.Phase.SAVING) {
        Text("🛥️ Be an escort (boat, jet ski, shore)", fontSize = 13.sp, color = Color(0xFF0A84FF),
            modifier = Modifier.padding(top = 6.dp).clickable { setup = true })
        e.refused?.let { Text("Escort stopped: $it", fontSize = 12.sp, color = OldColor) }
    }
    if (setup) {
        EscortSetup(trails.filter { !it.finished && !it.isReplay }.map { it.rider }, info) { setup = false }
    }
}

/** Starting escort mode, or changing it: what kind, a label, and which riders out now they're with (none is fine). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EscortSetup(riders: List<String>, current: EscortInfo?, close: () -> Unit) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("escort", Context.MODE_PRIVATE) }
    var kind by remember { mutableStateOf(EscortKind.of(current?.kind ?: prefs.getString("kind", null)) ?: EscortKind.BOAT) }
    var label by remember { mutableStateOf(current?.label ?: prefs.getString("label", "") ?: "") }
    var with by remember { mutableStateOf(current?.riders?.toSet() ?: emptySet()) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(if (current != null) "Escorting" else "Be an escort") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    EscortKind.entries.forEach { k ->
                        FilterChip(selected = kind == k, onClick = { kind = k }, label = { Text("${k.icon} ${k.label}") })
                    }
                }
                OutlinedTextField(label, { label = it.take(40) }, singleLine = true, label = { Text("Label (optional), e.g. Walter's boat") })
                Text("Who you're with", fontWeight = FontWeight.SemiBold)
                if (riders.isEmpty()) Text("Nobody's out right now. You can still share.", color = Secondary, fontSize = 13.sp)
                (riders + with.filter { it !in riders }).forEach { r ->
                    Row(Modifier.fillMaxWidth().clickable { with = if (r in with) with - r else with + r },
                        verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(r in with, { with = if (r in with) with - r else with + r })
                        Text(r.replaceFirstChar { it.uppercase() })
                    }
                }
                Text("Riders and followers see where you are on the live map and the radar until you stop, or for 4 hours.",
                    fontSize = 12.sp, color = Secondary)
            }
        },
        confirmButton = {
            TextButton(onClick = {
                prefs.edit().putString("kind", kind.id).putString("label", label).apply()
                val info = EscortInfo.of(kind, label, with.sorted())
                if (current != null) Escort.update(info) else Escort.start(info)
                close()
            }) { Text(if (current != null) "Save" else "Start") }
        },
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } },
    )
}
