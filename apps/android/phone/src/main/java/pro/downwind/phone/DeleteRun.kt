package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import pro.downwind.wear.feed.DeletedRun
import pro.downwind.wear.feed.Edit
import pro.downwind.wear.feed.RunSummary
import java.util.Locale
import pro.downwind.wear.feed.Units

// Deleting a run from its page (Delete, next to Edit), and Recently deleted
// on the You page: a delete is a queued edit (the deleted field, dwp #175),
// and this phone keeps what it deleted for 30 days (DeletedRun in the shared
// module), hidden from its runs at once. Restore sends the edit back, which
// imports the run's upload again on the server: a new run, with its
// equipment and recorded pins, without trims, top speed fixes, activity or
// pin edits made since (Dustin, 2026-12-27: redoing the upload is the undo).
// iPhone: apps/apple/Phone/DeleteRun.swift.

object RecentlyDeleted {
    private val LIST = ListSerializer(DeletedRun.serializer())
    private val json = Json { ignoreUnknownKeys = true }
    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("deleted-runs", Context.MODE_PRIVATE) }
    private val state = MutableStateFlow<List<DeletedRun>>(emptyList())
    val kept: StateFlow<List<DeletedRun>> = state.asStateFlow()

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = prefs.getString("runs", null)?.let { runCatching { json.decodeFromString(LIST, it) }.getOrNull() } ?: emptyList()
    }

    /** The ones still kept whose delete didn't come to nothing, newest first. */
    fun runs(kept: List<DeletedRun> = state.value): List<DeletedRun> {
        val log = EditQueue.log.value
        return DeletedRun.live(kept, System.currentTimeMillis() / 1000.0) { log.undone(it) }
    }

    /** The ids this phone keeps out of its runs. */
    fun hidden(): Set<String> = if (::ctx.isInitialized) runs().map { it.run }.toSet() else emptySet()

    fun delete(run: RunSummary) {
        val e = Edit.deleted(run.id, true)
        save(runs().filter { it.run != run.id } + DeletedRun(run.id, run.start, RunText.title(run), run.distanceKm, run.durationSec,
            System.currentTimeMillis() / 1000.0, e.id))
        EditQueue.add(listOf(e))
        RiderRuns.hide(run.id)
    }

    fun restore(run: DeletedRun) {
        save(runs().filter { it.run != run.run })
        EditQueue.add(listOf(Edit.deleted(run.run, false)))
    }

    private fun save(list: List<DeletedRun>) {
        state.value = list
        prefs.edit().putString("runs", json.encodeToString(LIST, list)).apply()
    }
}

private fun summary(start: Double, km: Double, sec: Double) =
    "${RunText.day(start)} ${RunText.clock(start)}, ${Units.current.distanceKm(km, 1)}, ${RunText.duration(sec)}"

/** Delete? asked once, with the run's day, distance and time. */
@Composable
fun DeleteRunDialog(run: RunSummary, close: () -> Unit) {
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Delete ${summary(run.start, run.distanceKm, run.durationSec)}?") },
        text = { Text("You can bring it back from Recently deleted on the You page for 30 days, without trims, top speed fixes, activity or pin changes made since.") },
        confirmButton = { TextButton(onClick = { RecentlyDeleted.delete(run); close() }) { Text("Delete", color = Color(0xFFE5484D)) } },
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } },
    )
}

/** The You page's Recently deleted: each run this phone deleted in the last 30 days, with Restore. */
@Composable
fun RecentlyDeletedCard() {
    val kept by RecentlyDeleted.kept.collectAsState()
    val log by EditQueue.log.collectAsState()
    val runs = remember(kept, log) { RecentlyDeleted.runs(kept) }
    val restored = remember { mutableStateListOf<String>() }
    if (runs.isEmpty() && restored.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("RECENTLY DELETED", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
        Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            runs.forEach { r ->
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.weight(1f)) {
                        Text(r.title, fontSize = 15.sp)
                        Text(summary(r.start, r.distanceKm, r.durationSec), fontSize = 12.sp, color = Secondary)
                    }
                    TextButton(onClick = { restored.add(r.title); RecentlyDeleted.restore(r) }) { Text("Restore") }
                }
            }
            restored.forEach { Text("$it: coming back once it's imported again", fontSize = 12.sp, color = Secondary) }
            Text("Kept 30 days. Restore imports the run again from its file: its equipment and recorded pins come back; trims, top speed fixes, activity and pin changes don't.",
                fontSize = 11.sp, color = Secondary)
        }
    }
}
