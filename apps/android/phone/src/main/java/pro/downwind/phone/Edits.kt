package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Edit
import pro.downwind.wear.feed.EditLog
import pro.downwind.wear.feed.RunClock
import pro.downwind.wear.feed.SentEdit
import pro.downwind.wear.feed.runJson
import pro.downwind.wear.record.Net
import java.io.File
import java.time.Instant

// Queued from/to edits (dwp #175): every change to a run or to the rider's
// gear goes in an outbox at once (the screen shows it at once too) and is
// sent until dwp-api acks it: now, when the app starts, when You opens,
// and every minute while something waits. The state on each reply says how
// the rider's edits went; You lists them. As apps/apple/Phone/Edits.swift.

object EditQueue {
    private const val TIMEOUT = 10_000
    private lateinit var ctx: Context
    private val file by lazy { File(ctx.filesDir, "edits.json") }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sending = Mutex()
    private val saving = Mutex()
    private var retry: Job? = null
    private var watching: Job? = null
    private val state = MutableStateFlow(EditLog())
    val log: StateFlow<EditLog> = state.asStateFlow()

    /** The saved outbox (a small file, read before any screen), then send it. */
    fun init(context: Context) {
        ctx = context.applicationContext
        runCatching { EditLog.of(runJson.parseToJsonElement(file.readText()).jsonObject) }.getOrNull()?.let { state.value = it }
        kick()
    }

    /** Keep them and send them; nothing waits on the network. */
    fun add(edits: List<Edit>) {
        if (edits.isEmpty()) return
        state.update { it.add(edits) }
        save()
        kick()
    }

    fun kick() {
        scope.launch { flush() }
    }

    /** What dwp-api says now, for the Edits list. */
    fun refresh() {
        scope.launch {
            refreshNow()
            watchSettling()
        }
    }

    private suspend fun refreshNow() {
        val signer = Runs.get(ctx).signer() ?: return
        val s = AppApi.state(signer, JsonObject.serializer()) ?: return
        if ("edits" in s) {
            state.update { it.took(emptyList(), emptyList(), SentEdit.list(s["edits"])) }
            save()
        }
    }

    /** Something sent and not settled yet. */
    private val unsettled: Boolean get() = state.value.sent.any { it.state == "queued" }

    /** The bot settles an edit in seconds: ask again a few times while the app runs (then on the next open, or the next look at You). */
    private fun watchSettling() {
        if (watching?.isActive == true || !unsettled) return
        watching = scope.launch {
            for (wait in listOf(5, 15, 30, 60, 120)) {
                delay(wait * 1000L)
                if (!unsettled) break
                refreshNow()
            }
        }
    }

    private suspend fun flush() {
        if (!sending.tryLock()) return
        try {
            while (state.value.outbox.isNotEmpty()) {
                val batch = state.value.next
                // not linked yet: kept, and sent once it is
                val signer = Runs.get(ctx).signer() ?: return
                val body = JsonObject(mapOf(
                    "key" to JsonPrimitive(signer.publicKey),
                    "edits" to JsonArray(batch.map { it.json() }),
                )).toString().toByteArray()
                // no answer, a server in trouble: kept, and tried again
                val reply = Net.post(AppApi.app("edits"), body, signer.sign(body), TIMEOUT)
                // dwp-api refuses a whole batch for one bad edit ("edits[3]: why"):
                // that one is refused here, and the rest go again at once, so
                // one edit never holds up the ones after it
                val bad = reply?.takeIf { it.status == 400 }?.let { badEdit(it.body, batch) }
                if (bad != null) {
                    state.update { it.took(emptyList(), listOf(bad), null) }
                    save()
                    continue
                }
                val r = reply?.takeIf { it.status == 200 }?.let { runCatching { runJson.parseToJsonElement(it.body).jsonObject }.getOrNull() }
                    ?: return retryLater()
                val acked = (r["acked"] as? JsonArray)?.map { it.jsonPrimitive.content } ?: emptyList()
                val refused = (r["refused"] as? JsonArray)?.mapNotNull { e ->
                    (e as? JsonObject)?.let { o -> o["id"]?.jsonPrimitive?.content?.let { it to (o["error"]?.jsonPrimitive?.content ?: "refused") } }
                } ?: emptyList()
                val sent = (r["state"] as? JsonObject)?.takeIf { "edits" in it }?.let { SentEdit.list(it["edits"]) }
                state.update { it.took(acked, refused, sent) }
                save()
                if (acked.isEmpty() && refused.isEmpty()) return retryLater() // nothing moved: don't spin
                watchSettling()
            }
        } finally {
            sending.unlock()
        }
    }

    /** The edit a refusal names ("edits[i]: why"), and why. */
    private fun badEdit(body: String, batch: List<Edit>): Pair<String, String>? {
        val error = runCatching { runJson.parseToJsonElement(body).jsonObject["error"]?.jsonPrimitive?.content }.getOrNull() ?: return null
        val m = Regex("""^edits\[(\d+)]: ?(.*)$""", RegexOption.DOT_MATCHES_ALL).find(error) ?: return null
        val edit = batch.getOrNull(m.groupValues[1].toInt()) ?: return null
        return edit.id to m.groupValues[2]
    }

    private fun retryLater() {
        if (retry?.isActive == true) return
        retry = scope.launch {
            delay(60_000)
            flush()
        }
    }

    private fun save() {
        scope.launch {
            saving.withLock {
                runCatching {
                    // what's there when the write starts, so the last write is the latest
                    val tmp = File(file.path + ".tmp")
                    tmp.writeText(state.value.json().toString())
                    tmp.renameTo(file)
                }
            }
        }
    }
}

/** You's "Edits": what's waiting, and how the latest went. Nothing when there are none. */
@Composable
fun EditsCard() {
    val log by EditQueue.log.collectAsState()
    var all by remember { mutableStateOf(false) }
    val rows = log.rows
    if (rows.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("EDITS", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
        for (r in if (all) rows else rows.take(5)) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(r.what, fontSize = 15.sp)
                Row {
                    Text(r.outcome, fontSize = 12.sp, color = color(if (r.replaced) "replaced" else r.state))
                    Spacer(Modifier.weight(1f))
                    Text(RunClock.day(Instant.ofEpochSecond(r.edit.made.toLong())), fontSize = 12.sp, color = Secondary)
                }
                r.again?.let { again ->
                    Text("Use mine", color = MaterialTheme.colorScheme.primary, fontSize = 13.sp,
                        modifier = Modifier.clickable { EditQueue.add(listOf(again)) }.padding(vertical = 2.dp))
                }
            }
        }
        if (rows.size > 5) {
            Text(if (all) "Fewer" else "All ${rows.size}", color = MaterialTheme.colorScheme.primary, fontSize = 14.sp,
                modifier = Modifier.fillMaxWidth().clickable { all = !all }.padding(vertical = 4.dp))
        }
    }
}

private fun color(state: String): Color = when (state) {
    "conflict", "refused", "failed" -> OldColor
    "applied", "same" -> StartGreen
    else -> Secondary
}
