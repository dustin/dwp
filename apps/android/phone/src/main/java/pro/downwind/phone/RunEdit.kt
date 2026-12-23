package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.RunEdit
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.record.Net
import pro.downwind.wear.record.RunPrefs

// Edit run (the run page's Edit, and a done upload's Change activity): the
// activity, Downwind, and the gear of each kind the activity takes, offered
// as the gear's "for" says (gear.csv, !gearfor). Each change is a POST
// /app/run-gear; the bot does it and republishes. Shown at once, kept on top
// of runs.csv for an hour (RunEdit in shared). As apps/apple/Phone/RunEdit.swift.

/** This phone's run changes, until runs.csv shows them. */
object RunEdits {
    private const val TIMEOUT = 10_000
    private val LIST = ListSerializer(RunEdit.serializer())
    private val json = Json { ignoreUnknownKeys = true }
    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("run-edits", Context.MODE_PRIVATE) }
    private val state = MutableStateFlow<List<RunEdit>>(emptyList())
    val pending: StateFlow<List<RunEdit>> = state.asStateFlow()

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = prefs.getString("edits", null)?.let { runCatching { json.decodeFromString(LIST, it) }.getOrNull() } ?: emptyList()
    }

    /** run with this phone's changes on top. */
    fun shown(run: RunSummary, edits: List<RunEdit> = state.value): RunSummary =
        RunEdit.apply(RunEdit.live(edits, System.currentTimeMillis() / 1000.0), run)

    /** Send each change in order; false at the first not sent (no link, no network, or refused): the ones before it stand. */
    suspend fun send(context: Context, run: String, changes: List<Pair<String, String>>): Boolean {
        val signer = Runs.get(context).signer() ?: return false
        for ((kind, value) in changes) {
            val body = buildJsonObject {
                put("key", signer.publicKey)
                put("run", run)
                put("kind", kind)
                put("name", value)
            }.toString().toByteArray()
            if (Net.post(AppApi.app("run-gear"), body, signer.sign(body), TIMEOUT)?.status != 200) return false
            val now = System.currentTimeMillis() / 1000.0
            state.value = RunEdit.live(state.value + RunEdit(run, kind, value, now), now)
            prefs.edit().putString("edits", json.encodeToString(LIST, state.value)).apply()
        }
        return true
    }
}

/** The Edit run sheet over a page. withGear false: only the activity and Downwind. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RunEditSheet(run: RunSummary, withGear: Boolean = true, close: () -> Unit, sent: () -> Unit = {}) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val activities by RunPrefs.activities.collectAsState()
    val gear by RunPrefs.gearList.collectAsState()
    var slug by remember(run.id) { mutableStateOf(run.activity ?: Activity.DEFAULT) }
    var downwind by remember(run.id) { mutableStateOf(run.downwind) }
    // kind -> pick: a name, "new <name>", unspecified, or "" (as it is).
    val picks = remember(run.id) {
        mutableStateMapOf<String, String>().apply {
            for (k in listOf("foil", "board", "tail")) put(k, RunEdit.current(run, k) ?: GearName.UNSPECIFIED)
        }
    }
    var sending by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val activity = Activity.find(slug, activities)
    val list = if (activities.any { it.slug == slug }) activities else listOf(activity) + activities

    // What's to send, the activity first so the bot checks gear against it.
    val changes = buildList {
        if (slug != (run.activity ?: Activity.DEFAULT)) add("activity" to slug)
        if (downwind != run.downwind) add("downwind" to downwind.toString())
        if (withGear) for (kind in activity.shownKinds) {
            val p = (picks[kind] ?: "").trim()
            if (p.isEmpty()) continue
            val was = if (RunEdit.published(kind)) RunEdit.current(run, kind) ?: GearName.UNSPECIFIED else null
            if (p != was) add(kind to p)
        }
    }
    val incomplete = withGear && activity.shownKinds.any { (picks[it] ?: "").trim() == "new" }

    ModalBottomSheet(onDismissRequest = close) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(if (withGear) "Edit run" else "Activity", fontSize = 19.sp, fontWeight = FontWeight.Bold)
            GearPicker("Activity", list.map { it.name }, activity.name,
                { n -> list.firstOrNull { it.name == n }?.let { slug = it.slug } }, newLabel = null)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Downwind", fontSize = 17.sp, modifier = Modifier.weight(1f))
                Switch(checked = downwind, onCheckedChange = { downwind = it })
            }
            if (withGear) {
                Text("EQUIPMENT", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
                for (kind in activity.shownKinds) {
                    val cur = picks[kind] ?: if (RunEdit.published(kind)) GearName.UNSPECIFIED else ""
                    val names = gear.options(kind, slug, keeping = RunEdit.current(run, kind))
                    GearPicker(
                        kind.replaceFirstChar { it.uppercase() }, names, if (cur.startsWith("new ") || cur == "new") NEW else cur,
                        { v -> picks[kind] = if (v == NEW) "new " else v },
                        "New $kind…", noneLabel = if (RunEdit.published(kind)) null else "As it is", unspecified = true,
                    )
                    if (cur.startsWith("new ")) {
                        OutlinedTextField(cur.removePrefix("new "), { picks[kind] = "new $it" },
                            singleLine = true, label = { Text("Full name") }, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
            Text(problem ?: "Takes a minute or two to show on downwind.pro.", color = Secondary, fontSize = 12.sp)
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = close) { Text("Cancel") }
                Spacer(Modifier.weight(1f))
                Button(enabled = !sending && changes.isNotEmpty() && !incomplete, onClick = {
                    sending = true
                    problem = null
                    scope.launch {
                        val ok = RunEdits.send(context, run.id, changes)
                        sending = false
                        if (ok) { sent(); close() } else problem = "Couldn't reach downwind.pro. Try again in a bit."
                    }
                }) {
                    if (sending) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Text("Save")
                }
            }
        }
    }
}
