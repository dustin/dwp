package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.Edit
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.RunEdit
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.editName
import pro.downwind.wear.record.RunPrefs

// Edit run (the run page's Edit, and a done upload's Change activity): the
// activity, Downwind, and the gear of each kind the activity takes, offered
// as the gear's "for" says (gear.csv, !gearfor). Each change is a queued
// Edit (Edits.kt, dwp #175), sent when there's signal. Shown at once, kept on top
// of runs.csv for an hour (RunEdit in shared). As apps/apple/Phone/RunEdit.swift.

/** This phone's run changes, until runs.csv shows them. */
object RunEdits {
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
    fun shown(run: RunSummary, edits: List<RunEdit> = state.value): RunSummary {
        val log = EditQueue.log.value
        return RunEdit.apply(RunEdit.live(edits.filterNot { log.undone(it.id) }, System.currentTimeMillis() / 1000.0, log::open), run)
    }

    /**
     * Queue each change as an Edit (Edits.kt) from what run shows now, and
     * show it at once. The activity goes first so the bot checks gear against it.
     */
    fun send(run: RunSummary, changes: List<Pair<String, String>>) {
        val now = System.currentTimeMillis() / 1000.0
        val edits = changes.map { (kind, value) ->
            val to = value.removePrefix("new ").takeUnless { GearName.isUnspecified(it) }
            val e = when (kind) {
                "activity" -> Edit.activity(run.id, run.activity ?: Activity.DEFAULT, value)
                "downwind" -> Edit.downwind(run.id, run.downwind, value == "true")
                else -> Edit.gear(run.id, kind, if (RunEdit.published(kind)) editName(RunEdit.current(run, kind)) else null, to)
            }
            e to RunEdit(run.id, kind, value, now, e.id)
        }
        val log = EditQueue.log.value
        state.value = RunEdit.live(state.value + edits.map { it.second }, now) { it in edits.map { e -> e.first.id } || log.open(it) }
        prefs.edit().putString("edits", json.encodeToString(LIST, state.value)).apply()
        EditQueue.add(edits.map { it.first })
    }
}

/** The Edit run sheet over a page. withGear false: only the activity and Downwind. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RunEditSheet(run: RunSummary, withGear: Boolean = true, close: () -> Unit, sent: () -> Unit = {}) {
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
            Text("Shows here at once, and on downwind.pro a minute or two after it's sent.", color = Secondary, fontSize = 12.sp)
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = close) { Text("Cancel") }
                Spacer(Modifier.weight(1f))
                Button(enabled = changes.isNotEmpty() && !incomplete, onClick = {
                    RunEdits.send(run, changes)
                    sent()
                    close()
                }) {
                    Text("Save")
                }
            }
        }
    }
}
