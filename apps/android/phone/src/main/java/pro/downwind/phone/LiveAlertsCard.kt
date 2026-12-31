package pro.downwind.phone

import android.Manifest
import android.content.Intent
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Asks
import pro.downwind.wear.record.RunPrefs

/**
 * "Notify me" on the You page, like apps/apple/Phone/LiveAlertsView.swift.
 * Who hears what is a matter of crews now, so this card links to the list;
 * the asks stay here, since they name their own rider rather than a crew.
 */
@Composable
fun LiveAlertsCard(openCrews: () -> Unit) {
    val context = LocalContext.current
    val denied by LiveAlerts.denied.collectAsState()
    val crews by LiveAlerts.crews.collectAsState()
    val list by Asks.list.collectAsState()
    var nearly by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { LiveAlerts.loadCrews() }
    val riders by LiveAlerts.riders.collectAsState()
    // askChoices reads these three: worked out again when any of them comes in
    val choices = remember(riders, crews, list) { LiveAlerts.askChoices }
    val asked = list.filter { it.every || it.day == Asks.today() }
    Text("NOTIFY ME", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
    Row(
        Modifier.fillMaxWidth().clickable { openCrews() }.padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("Crews and who they tell", fontSize = 15.sp, modifier = Modifier.weight(1f))
        Text("${crews.count { it.real }} crews", fontSize = 15.sp, color = MaterialTheme.colorScheme.primary)
    }
    // When they're nearly there (#75): a bell per rider, in a list that opens here.
    Row(
        Modifier.fillMaxWidth().clickable { nearly = !nearly; if (nearly) LiveAlerts.loadRiders() }.padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("When they're nearly there", fontSize = 15.sp, modifier = Modifier.weight(1f))
        Text(
            if (asked.isEmpty()) "Nobody" else asked.joinToString(", ") { a -> a.rider },
            fontSize = 15.sp, color = MaterialTheme.colorScheme.primary,
        )
    }
    if (nearly) {
        // the riders in this phone's crews first, then the rest who ride (#254)
        val crewRiders = crews.filter { it.real }.flatMap { it.riders }.map { it.lowercase() }.toSet()
        val (mates, others) = choices.partition { it.lowercase() in crewRiders }
        val row: @Composable (String) -> Unit = { r ->
            Row(Modifier.fillMaxWidth().padding(start = 12.dp, top = 2.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(r, fontSize = 15.sp, modifier = Modifier.weight(1f))
                asked.firstOrNull { it.rider == r }?.let {
                    Text(it.label, fontSize = 13.sp, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(end = 8.dp))
                }
                ArrivalBell(r)
            }
        }
        if (mates.isNotEmpty()) {
            Text("YOUR CREWS", fontSize = 12.sp, color = Secondary, modifier = Modifier.padding(start = 12.dp, top = 4.dp))
            mates.forEach { row(it) }
            Text("OTHER RIDERS", fontSize = 12.sp, color = Secondary, modifier = Modifier.padding(start = 12.dp, top = 8.dp))
        }
        others.forEach { row(it) }
        Text(
            "Only you are told. It needs a destination set on the run. \"Today\" is once for each time, and ends at midnight. Your phone and watch share this list.",
            fontSize = 12.sp, color = Secondary, modifier = Modifier.padding(start = 12.dp, bottom = 6.dp),
        )
    }
    if (denied) {
        Text(
            "Notifications are off for Downwind Pro. Turn them on in Settings.",
            fontSize = 13.sp, color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.clickable {
                runCatching {
                    context.startActivity(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName),
                    )
                }
            },
        )
    }
}

/**
 * The crews this phone is shown: the ones its rider is in, then the two that
 * cover everyone. A phone that isn't linked to a rider is in no real crew and
 * is shown only the two, which are its own switches — so there is still
 * something to set here, however the name goes.
 */
@Composable
fun CrewsScreen(open: (String) -> Unit) {
    val crews by LiveAlerts.crews.collectAsState()
    val note by LiveAlerts.crewNote.collectAsState()
    LaunchedEffect(Unit) { LiveAlerts.loadCrews() }
    Column(
        Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        // An empty list is a failure, not an empty crew: say which.
        if (crews.isEmpty()) {
            Text(note ?: "Asking dwp-api which crews you're in…", fontSize = 14.sp, color = Secondary)
        } else {
            note?.let { Text(it, fontSize = 13.sp, color = Secondary) }
        }
        crews.forEach { crew -> section(crew, open) }
        conditionsSection()
    }
}

/**
 * Conditions alerts (dwp #139): per side, off or the lowest level to hear,
 * as the bot tells its room.
 */
@Composable
private fun conditionsSection() {
    val p by LiveAlerts.prefs.collectAsState()
    Text("CONDITIONS", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary, modifier = Modifier.padding(top = 16.dp))
    LiveAlerts.conditionSides.forEach { (side, name) ->
        Text(name, fontSize = 16.sp, modifier = Modifier.padding(top = 8.dp))
        val picked = p.conditions[side]
        val choices = listOf(Triple<String?, String, String>(null, "Off", "")) +
            LiveAlerts.conditionLevels.map { (k, n, from) -> Triple<String?, String, String>(k, n, from) }
        choices.forEach { (key, label, from) ->
            Row(
                Modifier.fillMaxWidth().clickable {
                    LiveAlerts.update { it.copy(conditions = if (key == null) it.conditions - side else it.conditions + (side to key)) }
                }.padding(start = 12.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(label, fontSize = 15.sp, modifier = Modifier.weight(1f))
                if (from.isNotEmpty()) Text(from, fontSize = 13.sp, color = Secondary, modifier = Modifier.padding(end = 8.dp))
                Text(if (picked == key) "✓" else "", fontSize = 15.sp, color = MaterialTheme.colorScheme.primary)
            }
        }
    }
    Text(
        "Once as a run shapes up, at the level you pick or higher, and once when it drops off. Before 11:00 only a run that's already looking good.",
        fontSize = 12.sp, color = Secondary,
    )
}

/**
 * A switch that asks for notification permission the first time this phone
 * has something to say: dwp-api can't tell anybody anything until it can.
 * "Something to say" is a switch, a crew that says something, or an ask — and
 * "the first time" is remembered, not read off a switch going from off to on.
 * Help requests are on from the start, so nothing ever went from off to on and
 * a fresh install could go unasked and then find notifications off.
 */
@Composable
private fun notificationSwitch(label: String, on: Boolean, change: (Boolean) -> Unit) {
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { LiveAlerts.refresh() }
    Toggle(label, on) { what ->
        change(what)
        if (LiveAlerts.wantsPermission()) {
            LiveAlerts.askedPermission()
            ask.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
}

/** One crew: its name and what it is, opening what it says. */
@Composable
private fun section(crew: LiveAlerts.Crew, open: (String) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { open(crew.id) }.padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(crew.name, fontSize = 16.sp, modifier = Modifier.weight(1f))
        Text(summary(crew), fontSize = 14.sp, color = Secondary)
    }
}

/** What a crew tells this phone, in a word: On, Off, Help only or Some of the five. A real crew also says how many riders it has. */
private fun summary(crew: LiveAlerts.Crew): String {
    val f = LiveAlerts.flags(crew)
    val on = listOf(f.going, f.started, f.ended, f.messages, f.help).count { it }
    val says = when {
        on == 0 -> "Off"
        on == 5 -> "On"
        on == 1 && f.help -> "Help only"
        else -> "Some"
    }
    if (!crew.real) return says
    return (if (crew.riders.size == 1) "1 rider" else "${crew.riders.size} riders") + " · " + says
}

/**
 * What one crew says. A real crew's five flags go to dwp-api; the two that
 * cover everyone are this phone's own switches.
 */
@Composable
fun CrewNotifications(id: String) {
    val crews by LiveAlerts.crews.collectAsState()
    val p by LiveAlerts.prefs.collectAsState()
    val note by LiveAlerts.crewNote.collectAsState()
    val crew = crews.firstOrNull { it.id == id }
    if (crew == null) {
        Text("That crew is gone.", fontSize = 15.sp, color = Secondary, modifier = Modifier.padding(16.dp))
        return
    }
    val riders = crew.riders.joinToString(", ")
    // Read from and written to the one place, so a toggle doesn't snap back
    // while a real crew's request is in flight. Collecting crews and prefs
    // above is what recomposes this when either changes.
    val current = LiveAlerts.flags(crew, p)
    Column(
        Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        notificationSwitch("When someone says they're going", current.going) { LiveAlerts.setCrewFlags(crew, current.copy(going = it)) }
        notificationSwitch("When someone starts a run", current.started) { LiveAlerts.setCrewFlags(crew, current.copy(started = it)) }
        notificationSwitch("When they finish", current.ended) { LiveAlerts.setCrewFlags(crew, current.copy(ended = it)) }
        notificationSwitch("Their messages from the water", current.messages) { LiveAlerts.setCrewFlags(crew, current.copy(messages = it)) }
        Text(if (riders.isEmpty()) crew.standsFor else riders, fontSize = 12.sp, color = Secondary)
        note?.let { Text(it, fontSize = 13.sp, color = Secondary) }
        whichRuns(crew, current)
        notificationSwitch("When someone asks for help", current.help) { LiveAlerts.setCrewFlags(crew, current.copy(help = it)) }
        Text(helpNote(crew), fontSize = 12.sp, color = Secondary)
    }
}

/**
 * Which runs a crew hears about (dwp #116): downwinds only, or any run, and
 * of those every activity or the ones picked. A call for help never goes by it.
 */
@Composable
private fun whichRuns(crew: LiveAlerts.Crew, current: LiveAlerts.Flags) {
    val activities by RunPrefs.activities.collectAsState()
    Text("WHICH RUNS", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary, modifier = Modifier.padding(top = 10.dp))
    Toggle("Downwind runs only", current.downwindOnly) { LiveAlerts.setCrewFlags(crew, current.copy(downwindOnly = it)) }
    val picked = current.activities.orEmpty()
    Toggle("Every activity", picked.isEmpty()) { every ->
        LiveAlerts.setCrewFlags(crew, current.copy(activities = if (every) null else activities.map { it.slug }))
    }
    if (picked.isNotEmpty()) {
        activities.forEach { a ->
            Toggle(a.name, a.slug in picked, indent = true) { on ->
                val next = activities.map { it.slug }.filter { if (it == a.slug) on else it in picked }
                // none picked would hear nothing: that's every activity
                LiveAlerts.setCrewFlags(crew, current.copy(activities = next.ifEmpty { null }))
            }
        }
    }
    Text(
        "Starts, finishes and messages only for these runs. Going says no activity, so it always comes through, and so does a call for help.",
        fontSize = 12.sp, color = Secondary,
    )
}

/**
 * What turning help off here does, as on the iPhone. Crews add up: off here
 * stops Need help coming through this crew only, and it still comes through
 * any other crew that covers that rider and has it on.
 */
private fun helpNote(crew: LiveAlerts.Crew): String {
    val only = "Need help comes at once, as an urgent alert. Off here stops it coming through "
    return only + when (crew.virtual) {
        "registered" -> "this one only: you still hear it from riders in your crews that have it on."
        "unregistered" -> "this one only: it covers riders who aren't linked or are live under a made-up name."
        else -> "this crew only: you still hear these riders through Any Registered User, or another crew, if help is on there."
    }
}

@Composable
private fun Toggle(label: String, on: Boolean, indent: Boolean = false, set: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { set(!on) }.padding(start = if (indent) 12.dp else 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Switch(checked = on, onCheckedChange = set)
    }
}