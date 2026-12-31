package pro.downwind.phone

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.MenuAnchorType
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Account
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.GPXSummary
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.failedLine
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.ActivityChoice
import pro.downwind.wear.feed.RunSummary
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale
import pro.downwind.wear.feed.Units

// "You": who this device is, the rider's stats and site, then the last
// uploads. And the upload form for a shared GPX, and one upload's detail.
// Mirrors apps/apple/Phone/UploadViews.swift and apps/apple/Shared/AccountView.swift.

/** A GPX file shared to the app, read in full the moment it arrives. */
data class SharedFile(val data: ByteArray, val name: String, val id: Long = System.nanoTime())

object UploadText {
    private val whenFormat get() = DateTimeFormatter.ofPattern("EEE MMM d ${Units.current.clockPattern}", Locale.US).withZone(FeedTime.hawaii)
    private val dayFormat get() = DateTimeFormatter.ofPattern(Units.current.datePattern, Locale.US).withZone(FeedTime.hawaii)

    fun whenOf(t: Double?): String? = t?.let { whenFormat.format(Instant.ofEpochMilli((it * 1000).toLong())) }

    fun day(t: Double): String = dayFormat.format(Instant.ofEpochMilli((t * 1000).toLong()))

    fun facts(s: GPXSummary?): List<String> {
        if (s == null) return emptyList()
        return listOf(Units.current.distanceKm(s.meters / 1000, 1)) +
            listOfNotNull(s.duration?.let { "${Math.round(it / 60)} min" })
    }

    fun gear(u: Upload): String = (listOf(GearName.shown(u.foil)) + listOfNotNull(u.board?.let(GearName::shown))).joinToString(" · ")

    fun device(u: Upload): String? = if (u.fromWatch) "⌚" else if (u.fromPhone) "📱" else null
}

/** The rider this device is linked to, if it is. */
fun linkedRider(a: Account?): String? = a?.takeIf { it.status == "linked" }?.name

/**
 * The name this device goes by. Saving asks for it with the next send; a
 * room admin links it to that rider (the bot's !link), and until then the
 * status says it's waiting. The device id is what the bot's !people shows.
 */
@Composable
fun AccountCard() {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val account = log.shownAccount
    var name by rememberSaveable { mutableStateOf(account?.name ?: "") }
    // How I heard about downwind.pro: optional, sent with the name.
    var via by rememberSaveable { mutableStateOf("") }
    var device by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { device = runs.deviceId() }
    // Asking for another name once linked takes two deliberate taps (Dustin, 2026-12-03).
    var changing by rememberSaveable { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    val linked = account?.takeIf { it.status == "linked" }?.name
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (linked != null && !changing) {
            Text("You're $linked", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            TextButton(onClick = { confirming = true }) { Text("Not $linked?", fontSize = 14.sp) }
            if (confirming) AlertDialog(
                onDismissRequest = { confirming = false },
                title = { Text("Ask for a different name?") },
                text = { Text("You stay $linked until a different name is approved.") },
                confirmButton = { TextButton(onClick = { confirming = false; name = ""; changing = true }) { Text("Ask for a different name") } },
                dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
            )
        } else {
            Text("Your name", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = name, onValueChange = { name = it }, singleLine = true, placeholder = { Text("rider name") },
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                    modifier = Modifier.weight(1f),
                )
                Button(onClick = { runs.claim(name, via); changing = false }, enabled = name.isNotBlank(), modifier = Modifier.padding(top = 8.dp)) { Text("Save") }
            }
            OutlinedTextField(
                value = via, onValueChange = { via = it }, singleLine = true,
                placeholder = { Text("how did you hear? (optional)") },
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, autoCorrectEnabled = true),
                modifier = Modifier.fillMaxWidth(),
            )
            if (changing) TextButton(onClick = { changing = false }) { Text("Cancel") }
            val shown = account?.name
            if (account != null && shown != null) {
                Text(status(shown, account), fontSize = 14.sp)
            } else {
                Text("Until a name is linked, your plans count anonymously.", fontSize = 14.sp, color = Secondary)
            }
        }
        device?.let { Text("Device ${it.take(8)}", fontSize = 12.sp, color = Secondary, fontFamily = FontFamily.Monospace) }
    }
}

private fun status(name: String, a: Account): String = when (a.status) {
    "linked" -> "You're $name."
    "pending" -> "Asked to be $name; waiting for approval."
    "refused" -> "$name: ${a.why ?: "not approved"}. Email support@downwind.pro to sort it out."
    "expired" -> "Nobody answered about $name. Save to ask again."
    else -> "Asking to be $name…"
}

@Composable
private fun Panel(content: @Composable () -> Unit) = Column(
    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(14.dp),
    verticalArrangement = Arrangement.spacedBy(6.dp),
) { content() }

@Composable
private fun Heading(text: String) = Text(text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)

/**
 * The You page, the likely things high and the rarely used low: the rider home
 * (dwp #106), Equipment, Courses and Versus, Settings (the watch and its
 * screens, live alerts, Health), and Your data last (who this device is, edits,
 * uploads, the rider's site, the export). Unlinked, Your data comes first.
 */
@Composable
fun YouScreen(open: (String) -> Unit, editScreen: () -> Unit, editColors: () -> Unit, openCrews: () -> Unit,
              openCourses: () -> Unit, linkBrowser: (String) -> Unit = {},
              openRun: (String) -> Unit = {}, openCalendar: () -> Unit = {}, openAchievements: () -> Unit = {},
              openEquipment: () -> Unit = {}, openVersus: () -> Unit = {}, editEmoji: () -> Unit = {},
              openUploads: () -> Unit = {}, openEdits: () -> Unit = {}, openAdmin: () -> Unit = {}, editMessages: () -> Unit = {},
              openUnits: () -> Unit = {}) {
    val context = LocalContext.current
    val runs = Runs.get(context)
    val log by runs.log.collectAsState()
    val uploads by Uploads.log.collectAsState()
    val watch by Pairing.watch.collectAsState()
    val edits by EditQueue.log.collectAsState()
    val rider = linkedRider(log.account)
    val isAdmin by runs.isAdmin.collectAsState()
    val adminData by AdminStore.data.collectAsState()
    LaunchedEffect(isAdmin) {
        if (isAdmin) AdminStore.refresh(context)
    }
    LaunchedEffect(rider) {
        Uploads.kick()
        rider?.let {
            EditQueue.kick()
            EditQueue.refresh()
            RunPrefs.refresh(it)
            Uploads.linked()
            HealthExtras.linked()
            RiderRuns.load(context, it)
        }
    }
    LazyColumn(
        Modifier.fillMaxWidth(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Off silences Need help too, so an admin can't miss it.
        if (isAdmin && adminData?.push?.off == true) item { PushOffBanner(adminData?.push?.since, openAdmin) }
        // Who this device is, edits, uploads, the rider's site and the export:
        // at the bottom once linked, first until then.
        val yourData: androidx.compose.foundation.lazy.LazyListScope.() -> Unit = {
            item { Heading("YOUR DATA") }
            item { Panel { AccountCard() } }
            if (rider != null) item { Panel { NameCard(rider) } }
            item {
                Panel {
                    if (edits.rows.isNotEmpty()) Text(
                        "Edits", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openEdits() }.padding(vertical = 4.dp),
                    )
                    Text(
                        "Uploads",
                        color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openUploads() }.padding(vertical = 4.dp),
                    )
                    if (rider != null) {
                        Text(
                            "$rider.downwind.pro",
                            color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                            modifier = Modifier.clickable {
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://$rider.downwind.pro/"))) }
                            },
                        )
                        Text(
                            "Link a browser", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                            modifier = Modifier.fillMaxWidth().clickable { linkBrowser(rider) }.padding(vertical = 4.dp),
                        )
                    }
                }
            }
            if (rider != null) item { Panel { DataExportCard() } }
        }
        if (rider != null) {
            item { RiderHomePanel(openCalendar, openAchievements, openRun) }
            item { Heading("YOUR STATS") }
            item {
                Panel {
                    Text(
                        "Equipment", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openEquipment() }.padding(vertical = 4.dp),
                    )
                    Text("Your foils and boards: stats, and add, rename or retire gear.", color = Secondary, fontSize = 12.sp)
                    Text(
                        "Courses", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openCourses() }.padding(vertical = 4.dp),
                    )
                    Text("Your times from start line to finish line, best and median.", color = Secondary, fontSize = 12.sp)
                    Text(
                        "Versus", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openVersus() }.padding(vertical = 4.dp),
                    )
                    Text("You against another rider, as on downwind.pro/versus.", color = Secondary, fontSize = 12.sp)
                }
            }
        } else {
            yourData()
        }
        item { Heading("SETTINGS") }
        item {
            val units by runs.units.collectAsState()
            Panel {
                Text(
                    "Units", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable { openUnits() }.padding(vertical = 4.dp),
                )
                Text(unitsSummary(units), color = Secondary, fontSize = 12.sp)
            }
        }
        item {
            Panel {
                Heading("WATCH")
                Text(
                    if (watch.device != null) "Your Wear OS watch (${watch.device?.take(8)}) follows this phone's name."
                    else "A Wear OS watch with Downwind Pro shows up here once it's in range.",
                    fontSize = 14.sp, color = if (watch.device != null) androidx.compose.ui.graphics.Color.White else Secondary,
                )
                Text(
                    "Run screen", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable { editScreen() }.padding(vertical = 4.dp),
                )
                Text(
                    "Rider colors", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable { editColors() }.padding(vertical = 4.dp),
                )
                Text(
                    "Map emoji", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable { editEmoji() }.padding(vertical = 4.dp),
                )
                Text(
                    "Messages", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable { editMessages() }.padding(vertical = 4.dp),
                )
                Text("What you can send your crews from a run, on the watch or here.", color = Secondary, fontSize = 12.sp)
            }
        }
        item { Panel { LiveAlertsCard(openCrews) } }
        if (isAdmin) {
            item { Heading("ADMIN") }
            item {
                Panel {
                    Text(
                        "Admin", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { openAdmin() }.padding(vertical = 4.dp),
                    )
                    Text("Notifications for everyone, requests, quiet and bans, admins.", color = Secondary, fontSize = 12.sp)
                }
            }
        }
        item { Panel { HealthCard() } }
        if (rider != null) {
            item { Panel { HealthExtrasCard() } }
            item { RecentlyDeletedCard() }
            yourData()
        }
    }
}

/** One upload in a list: when, gear and device, and how it went. */
@Composable
fun UploadRow(u: Upload, open: (String) -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { open(u.id) }.padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(UploadText.whenOf(u.summary?.start) ?: u.fileName, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        Text((listOf(UploadText.gear(u)) + listOfNotNull(UploadText.device(u))).joinToString(" · "), fontSize = 13.sp, color = Secondary)
        Text(Uploads.line(u), fontSize = 13.sp)
        Uploads.gearLine(u)?.let { Text(it, fontSize = 13.sp) }
    }
}

/** You → Edits: the edit log on its own page. */
@Composable
fun EditsScreen() {
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp)) {
        item { Panel { EditsCard() } }
    }
}

/** Every upload, newest first. */
@Composable
fun AllUploadsScreen(open: (String) -> Unit) {
    val uploads by Uploads.log.collectAsState()
    LazyColumn(
        Modifier.fillMaxWidth(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (uploads.uploads.isEmpty()) item {
            Text("Record a run here or on the watch, or share a GPX file to Downwind Pro, to upload a run.", fontSize = 14.sp, color = Secondary)
        }
        items(uploads.uploads, key = { it.id }) { UploadRow(it, open) }
    }
}

/** Saving runs to Health Connect: allow it, or say it's on. */
@Composable
private fun HealthCard() {
    val context = LocalContext.current
    val status by Health.status.collectAsState()
    val ask = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.health.connect.client.PermissionController.createRequestPermissionResultContract(),
    ) { Health.refresh() }
    LaunchedEffect(Unit) { Health.refresh() }
    Heading("HEALTH CONNECT")
    when (status) {
        Health.Status.ON -> Text("Runs recorded here or on the watch are saved to Health Connect, with their route and heart rate.", fontSize = 14.sp)
        Health.Status.OFF -> {
            Text("Save runs recorded here or on the watch to Health Connect, with their route and heart rate.", fontSize = 14.sp, color = Secondary)
            Button(onClick = { ask.launch(Health.PERMISSIONS) }) { Text("Allow") }
        }
        Health.Status.NEEDS_INSTALL -> {
            Text("Health Connect needs installing or updating to save runs to it.", fontSize = 14.sp, color = Secondary)
            Button(onClick = {
                runCatching {
                    context.startActivity(
                        Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=com.google.android.apps.healthdata&url=healthconnect%3A%2F%2Fonboarding"))
                            .setPackage("com.android.vending"),
                    )
                }
            }) { Text("Get Health Connect") }
        }
        Health.Status.UNAVAILABLE -> Text("Health Connect isn't available on this phone.", fontSize = 14.sp, color = Secondary)
    }
}

/**
 * How one upload stands, and the bot's report once it's imported. A failed
 * one can be tried again: the same upload, so nothing is imported twice
 * (dwp #84); "Change equipment" tries it again with other picks.
 */
@Composable
fun UploadDetail(id: String) {
    val context = LocalContext.current
    val log by Uploads.log.collectAsState()
    val runLog by Runs.get(context).log.collectAsState()
    val u = log[id]
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (u == null) {
            Text("That upload is gone.", color = Secondary)
            return@Column
        }
        Text(UploadText.whenOf(u.summary?.start) ?: u.fileName, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Text(
            (listOf(UploadText.gear(u)) + UploadText.facts(u.summary) +
                listOfNotNull(if (u.fromWatch) "Watch" else if (u.fromPhone) "Recorded on the phone" else null)).joinToString(" · "),
            fontSize = 14.sp, color = Secondary,
        )
        Panel {
            when {
                u.state == UploadState.DONE && u.report?.text != null -> {
                    Text("✅ " + u.report?.text, fontSize = 15.sp)
                    if (u.report?.published == false) {
                        Text("Not published yet: ${u.report?.publishError ?: "publish failed"}", fontSize = 13.sp, color = Secondary)
                    }
                }
                u.state == UploadState.FAILED -> Text(failedLine(u, u.report?.why), fontSize = 15.sp)
                else -> Text(Uploads.line(u), fontSize = 15.sp)
            }
        }
        // Its stats, worked out on this phone until downwind.pro has the run (dwp #176),
        // with this phone's edits on top: an edit made now waits on the server for the import.
        LaunchedEffect(Unit) { LocalRuns.start(context) }
        val local by LocalRuns.ui.collectAsState()
        val runEdits by RunEdits.pending.collectAsState()
        val serverRun = if (u.state == UploadState.DONE) uploadRun(u) else null
        val mine = if (serverRun == null) local[u.id]?.let { RunEdits.shown(it, runEdits) } else null
        mine?.let { LocalStatsPanel(it) }
        if (u.state != UploadState.BACKUP) GearPanel(u)
        // Its activity and Downwind: the run's once it's on downwind.pro, this phone's until then.
        (serverRun ?: mine)?.let { run -> ActivityPanel(run) }
        // #71: the rating sits by the equipment; went came from the run itself.
        u.summary?.start?.let { runLog.went(Instant.ofEpochMilli((it * 1000).toLong())) }?.let { went ->
            Panel { RateRun(went.run) }
        }
        val url = u.report?.url
        if (u.state == UploadState.DONE && url != null) {
            OutlinedButton(onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } }) {
                Text("Open run on downwind.pro")
            }
        }
        if (u.state == UploadState.FAILED && !u.retrying && !u.retryAsked) {
            Button(onClick = { Uploads.retry(u.id) }) { Text("Try again") }
        }
    }
}

/** A run's stats from its GPX on this phone; wind, swell and tides come once it's on downwind.pro. */
@Composable
private fun LocalStatsPanel(r: RunSummary) {
    Panel {
        Heading("STATS")
        Text(RunText.title(r), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        val rows = listOfNotNull(
            "Distance" to Units.current.distanceKm(r.distanceKm, 2),
            "Time" to RunText.duration(r.durationSec),
            r.maxSpeedKmh?.let { "Top speed" to RunText.speed(it) },
            r.bestKmKmh?.let { "Best km" to RunText.pace(it) },
            r.courseSec?.let { "Course" to RunText.duration(it) },
            r.distanceOnFoil?.let { "On foil" to Units.current.distanceKm(it / 1000, 2) },
            r.paddleUps?.let { "Paddle-ups" to it.toString() },
            r.avgFoilingHr?.let { "Foiling HR" to String.format(Locale.US, "%.0f bpm", it) },
            r.maxDistanceFromLand?.let { "From land" to Units.current.distanceKm(it / 1000, 1) },
        )
        rows.forEach { (k, v) ->
            Row(Modifier.fillMaxWidth()) {
                Text(k, fontSize = 14.sp, color = Secondary, modifier = Modifier.weight(1f))
                Text(v, fontSize = 14.sp)
            }
        }
        Text("Worked out on this phone. Wind, swell and tides come once it's on downwind.pro.", fontSize = 12.sp, color = Secondary)
    }
}

/**
 * An upload's foil and board, and changing them whatever state it's in:
 * before it's sent, while it's importing, or once it's on the site (the run
 * changes too).
 */
@Composable
private fun GearPanel(u: Upload) {
    val gear by RunPrefs.gear.collectAsState()
    var editing by rememberSaveable(u.id) { mutableStateOf(false) }
    var foil by rememberSaveable(u.id) { mutableStateOf("") }
    var board by rememberSaveable(u.id) { mutableStateOf("") }
    var newFoil by rememberSaveable(u.id) { mutableStateOf("") }
    var newBoard by rememberSaveable(u.id) { mutableStateOf("") }
    Panel {
        Heading("EQUIPMENT")
        if (!editing) {
            Text("Foil: " + GearName.shown(u.foil), fontSize = 15.sp)
            Text("Board: " + (u.board?.let(GearName::shown) ?: if (u.state == UploadState.DONE) "As imported" else "Your latest run's"),
                fontSize = 15.sp)
            Uploads.gearLine(u)?.let { Text(it, fontSize = 13.sp, color = Secondary) }
            TextButton(onClick = {
                val act = u.summary?.activity
                selectGear(u.foil, gearNames("foil", gear, act, u.foil)).let { foil = it.first; newFoil = it.second }
                u.board?.let { b -> selectGear(b, gearNames("board", gear, act, b)).let { board = it.first; newBoard = it.second } } ?: run { board = "" }
                editing = true
            }) { Text("Change equipment") }
        } else {
            GearFields(gear, u.summary?.activity, foil, { foil = it }, board, { board = it }, newFoil, { newFoil = it },
                newBoard, { newBoard = it }, keepBoard = u.board == null)
            Text(
                if (u.state == UploadState.DONE || u.state == UploadState.IMPORTING) "The run on downwind.pro changes too." else "The run goes in with this.",
                fontSize = 12.sp, color = Secondary,
            )
            val f = pickedGear(foil, newFoil)
            val b = pickedGear(board, newBoard)
            Row {
                TextButton(onClick = { editing = false }) { Text("Cancel") }
                Button(
                    onClick = { f?.let { Uploads.setGear(u.id, it, b) }; editing = false },
                    enabled = f != null && !(board == NEW && b == null),
                ) { Text("Save") }
            }
        }
    }
}

/** The run an imported upload made, from its report's link (run.html?id=…), as shown. */
@Composable
private fun uploadRun(u: Upload): RunSummary? {
    val st by RiderRuns.ui.collectAsState()
    val edits by RunEdits.pending.collectAsState()
    val id = u.report?.url?.let { Uri.parse(it).getQueryParameter("id") }?.lowercase() ?: return null
    return st.runs.firstOrNull { it.id == id }?.let { RunEdits.shown(it, edits) }
}

@Composable
private fun ActivityPanel(run: RunSummary) {
    val activities by RunPrefs.activities.collectAsState()
    var editing by remember(run.id) { mutableStateOf(false) }
    if (editing) RunEditSheet(run, withGear = false, close = { editing = false })
    Panel {
        Heading("ACTIVITY")
        Text(ActivityChoice(run.activity ?: Activity.DEFAULT, run.downwind).label(activities), fontSize = 15.sp)
        TextButton(onClick = { editing = true }) { Text("Change activity") }
    }
}

internal const val NEW = "\u0000new"

/** The name to send for a picker's selection and what's typed: null while a new one has no name yet (or "" is picked). */
fun pickedGear(selection: String, typed: String): String? =
    if (selection == NEW) typed.trim().takeIf { it.isNotEmpty() }?.let { "new $it" } else selection.takeIf { it.isNotEmpty() }

/** The selection and typed name that show a saved name. */
fun selectGear(name: String, known: List<String>): Pair<String, String> = when {
    GearName.isUnspecified(name) -> GearName.UNSPECIFIED to ""
    name.startsWith("new ") -> NEW to name.removePrefix("new ")
    name in known -> name to ""
    else -> NEW to name
}

/**
 * kind's names for an activity: the rider's gear that's for it (gear.csv's
 * "for", !gearfor), else (no gear.csv yet) runs.csv's; keeping on top if
 * it's a name.
 */
fun gearNames(kind: String, gear: Gear, activity: String?, keeping: String? = null): List<String> =
    RunPrefs.gearList.value.options(kind, activity, keeping?.takeIf { it != NEW && it.isNotEmpty() },
        fallback = if (kind == "foil") gear.foils else gear.boards)

/**
 * The foil and board pickers: the rider's gear that's for the run's
 * activity, most recently used first, then a new one (typed in) or
 * Unspecified (the run goes in without one, to be set later). With
 * keepBoard, a board choice for leaving it as it is.
 */
@Composable
fun GearFields(
    gear: Gear,
    activity: String?,
    foil: String, setFoil: (String) -> Unit,
    board: String, setBoard: (String) -> Unit,
    newFoil: String, setNewFoil: (String) -> Unit,
    newBoard: String, setNewBoard: (String) -> Unit,
    keepBoard: Boolean = false,
) {
    val gearList by RunPrefs.gearList.collectAsState()
    val foils = remember(gear, gearList, activity, foil) { gearNames("foil", gear, activity, foil) }
    val boards = remember(gear, gearList, activity, board) { gearNames("board", gear, activity, board) }
    GearPicker("Foil", foils, foil, setFoil, "New foil…", unspecified = true)
    if (foil == NEW) {
        OutlinedTextField(newFoil, setNewFoil, singleLine = true, label = { Text("Full name, e.g. Axis Spitfire 1180") },
            modifier = Modifier.fillMaxWidth())
    }
    GearPicker("Board", boards, board, setBoard, "New board…", noneLabel = if (keepBoard) "As it is" else null, unspecified = true)
    if (board == NEW) {
        OutlinedTextField(newBoard, setNewBoard, singleLine = true, label = { Text("Full name") }, modifier = Modifier.fillMaxWidth())
    }
}

/**
 * Pick the foil and board for a shared GPX, then upload it. The lists are
 * the rider's gear, most recently used first, with that as the default;
 * "New…" for one never ridden. `preset` is a retry's picks.
 */
@Composable
fun UploadForm(file: SharedFile, preset: Upload?, editName: () -> Unit, sent: (String) -> Unit) {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val gear by RunPrefs.gear.collectAsState()
    val rider = linkedRider(log.account)
    val summary = remember(file.id) { GPXSummary.read(file.data) }
    LaunchedEffect(rider) { rider?.let { RunPrefs.refresh(it) } }

    var foil by rememberSaveable(file.id) { mutableStateOf("") }
    var board by rememberSaveable(file.id) { mutableStateOf("") }
    var newFoil by rememberSaveable(file.id) { mutableStateOf("") }
    var newBoard by rememberSaveable(file.id) { mutableStateOf("") }
    // The preset (a retry) or the latest run's gear, until something's picked.
    LaunchedEffect(gear) {
        fun pick(cur: String, newText: String, p: String?, known: List<String>): Pair<String, String> {
            if (cur.isNotEmpty() && !(cur == NEW && newText.isEmpty() && p == null)) return cur to newText
            if (p != null) return selectGear(p, known)
            return (known.firstOrNull() ?: NEW) to newText
        }
        val act = summary?.activity
        pick(foil, newFoil, preset?.foil, gearNames("foil", gear, act, preset?.foil)).let { foil = it.first; newFoil = it.second }
        pick(board, newBoard, preset?.board, gearNames("board", gear, act, preset?.board)).let { board = it.first; newBoard = it.second }
    }
    val pickedFoil = pickedGear(foil, newFoil)
    val pickedBoard = pickedGear(board, newBoard)

    LazyColumn(
        Modifier.fillMaxWidth(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            Column {
                Text(UploadText.whenOf(summary?.start) ?: file.name, fontSize = 24.sp, fontWeight = FontWeight.Bold)
                Text(
                    (listOf(file.name) + UploadText.facts(summary) + listOfNotNull(rider)).joinToString(" · "),
                    fontSize = 13.sp, color = Secondary,
                )
            }
        }
        when {
            summary == null -> item { Text("That isn't a GPX track.", fontSize = 16.sp) }
            rider == null -> item {
                Panel {
                    Text("Uploads need your name linked to a rider.", fontSize = 15.sp)
                    TextButton(onClick = editName) { Text("Your name") }
                }
            }
            else -> {
                item {
                    Panel {
                        Heading("EQUIPMENT")
                        GearFields(gear, summary?.activity, foil, { foil = it }, board, { board = it }, newFoil, { newFoil = it },
                            newBoard, { newBoard = it })
                        gear.latest?.let { Text("Defaults are from your latest run (${UploadText.day(it)}).", fontSize = 12.sp, color = Secondary) }
                    }
                }
                item {
                    Button(
                        onClick = { pickedFoil?.let { f -> Uploads.accept(file.data, file.name, f, pickedBoard)?.let(sent) } },
                        enabled = pickedFoil != null,
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text("Upload", fontSize = 17.sp) }
                }
            }
        }
    }
}

/** A dropdown of the rider's gear plus "New…" (and Unspecified, with unspecified). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GearPicker(
    label: String, names: List<String>, value: String, set: (String) -> Unit, newLabel: String?,
    noneLabel: String? = null, unspecified: Boolean = false,
) {
    var open by remember { mutableStateOf(false) }
    val shown = when {
        value == NEW -> newLabel ?: ""
        value.isEmpty() -> noneLabel ?: ""
        GearName.isUnspecified(value) -> "Unspecified"
        else -> value
    }
    ExposedDropdownMenuBox(expanded = open, onExpandedChange = { open = it }) {
        OutlinedTextField(
            value = shown, onValueChange = {}, readOnly = true, label = { Text(label) },
            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = open) },
            modifier = Modifier.fillMaxWidth().menuAnchor(MenuAnchorType.PrimaryNotEditable),
        )
        ExposedDropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            names.forEach { n -> DropdownMenuItem(text = { Text(n) }, onClick = { set(n); open = false }) }
            if (noneLabel != null) DropdownMenuItem(text = { Text(noneLabel) }, onClick = { set(""); open = false })
            if (newLabel != null) DropdownMenuItem(text = { Text(newLabel) }, onClick = { set(NEW); open = false })
            if (unspecified) DropdownMenuItem(text = { Text("Unspecified") }, onClick = { set(GearName.UNSPECIFIED); open = false })
        }
    }
}
