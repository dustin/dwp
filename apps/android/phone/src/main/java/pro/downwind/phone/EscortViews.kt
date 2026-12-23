package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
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
import pro.downwind.wear.feed.EscortHint
import pro.downwind.wear.feed.EscortInfo
import pro.downwind.wear.feed.ESCORT_ICON
import pro.downwind.wear.feed.ESCORT_ICONS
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
            Text(info.icon, fontSize = 20.sp)
            Column(Modifier.weight(1f)) {
                Text("Sharing as ${info.label ?: "an escort"}", fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val with = if (info.riders.isEmpty()) null else "with " + info.riders.joinToString(", ") { r -> r.replaceFirstChar { it.uppercase() } }
                val status = e.problem ?: e.failing?.let { "Not getting through ($it), retrying" }
                    ?: listOfNotNull(with, e.sentAt?.let { "sent ${OutText.age(System.currentTimeMillis() / 1000.0 - it)} ago" } ?: "starting…").joinToString(" · ")
                Text(status, fontSize = 12.sp, color = if (e.failing != null) OldColor else Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            TextButton(onClick = { setup = true }) { Text("Edit") }
            Button(onClick = { Escort.stop() }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFE5322D))) { Text("Stop") }
        }
        HintBar(info.riders, e)
    } else if (rec.phase != Recorder.Phase.RUNNING && rec.phase != Recorder.Phase.SAVING) {
        Text("$ESCORT_ICON Be an escort", fontSize = 13.sp, color = Color(0xFF0A84FF),
            modifier = Modifier.padding(top = 6.dp).clickable { setup = true })
        e.refused?.let { Text("Escort stopped: $it", fontSize = 12.sp, color = OldColor) }
    }
    if (setup) {
        EscortSetup(trails.filter { !it.finished && !it.isReplay }.map { it.rider }, info) { setup = false }
    }
}

/** An escort's one-tap hints (#164, mockup row 3): who it's for, then a chip each. Hazard and Head here ask for a tap on the map first. */
@Composable
private fun HintBar(riders: List<String>, e: Escort.State) {
    var picking by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            val all = if (riders.size > 1) "all ${riders.size}" else "everyone"
            Box {
                Text("To ${e.hintTo?.replaceFirstChar { it.uppercase() } ?: all} ▾", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    color = Color(0xFF0A84FF), modifier = Modifier.clickable { picking = true }.padding(vertical = 4.dp))
                DropdownMenu(expanded = picking, onDismissRequest = { picking = false }) {
                    DropdownMenuItem(text = { Text(all.replaceFirstChar { it.uppercase() }) }, onClick = { Escort.hintTo(null); picking = false })
                    riders.forEach { r ->
                        DropdownMenuItem(text = { Text(r.replaceFirstChar { it.uppercase() }) }, onClick = { Escort.hintTo(r); picking = false })
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            val placing = e.placing
            val last = e.lastHint?.known
            val status = when {
                placing != null -> "Tap the map to place ${placing.words.lowercase()}"
                last == null -> "Riders who trust you see these"
                e.hintSentAt == null -> "${last.words}: sending…"
                else -> "${last.words} sent ${OutText.age(System.currentTimeMillis() / 1000.0 - (e.hintSentAt ?: 0.0))} ago"
            }
            Text(status, fontSize = 11.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        EscortHint.Kind.entries.chunked(3).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                row.forEach { k ->
                    val armed = e.placing == k
                    Text(
                        "${k.emoji} ${k.words}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
                        color = if (armed) Color.Black else Color.White,
                        modifier = Modifier.weight(1f)
                            .background(if (armed) Color(0xFFFFD60A) else Color(0xFF0A3D7A), RoundedCornerShape(8.dp))
                            .clickable { if (k.placed) Escort.place(if (armed) null else k) else Escort.hint(k) }
                            .padding(vertical = 9.dp),
                    )
                }
            }
        }
    }
}

/** Starting escort mode, or changing it: its name and icon, and which riders out now they're with (none is fine). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EscortSetup(riders: List<String>, current: EscortInfo?, close: () -> Unit) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("escort", Context.MODE_PRIVATE) }
    var label by remember { mutableStateOf(current?.label ?: prefs.getString("label", "") ?: "") }
    var icon by remember { mutableStateOf(current?.icon ?: prefs.getString("icon", null) ?: ESCORT_ICON) }
    var with by remember { mutableStateOf(current?.riders?.toSet() ?: emptySet()) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(if (current != null) "Escorting" else "Be an escort") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(label, { label = it.take(40) }, singleLine = true, label = { Text("Name, e.g. Walter's boat") })
                ESCORT_ICONS.chunked(6).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        row.forEach { i ->
                            Text(
                                i, fontSize = 24.sp,
                                modifier = Modifier
                                    .background(if (i == icon) Color(0x590A84FF) else Color.Transparent, CircleShape)
                                    .clickable { icon = i }.padding(6.dp),
                            )
                        }
                    }
                }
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
                prefs.edit().putString("label", label).putString("icon", icon).apply()
                val info = EscortInfo.of(label, icon, with.sorted())
                if (current != null) Escort.update(info) else Escort.start(info)
                close()
            }) { Text(if (current != null) "Save" else "Start") }
        },
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } },
    )
}
