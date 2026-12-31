package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.runJson
import pro.downwind.wear.record.Net
import pro.downwind.wear.feed.Units

// Admin controls (api/src/API/Admin.hs): what the bot's room admins do with
// !push, !quiet, !hide, !refuse, !ban, !end and link requests, from a phone
// linked to an admin rider. Shown only when the state says `admin`.
// Mirrors apps/apple/Phone/AdminViews.swift.
//
// Never blocks: the last view is kept on disk and shown at once, the push
// switch flips before dwp-api answers (and back if it says no), and every
// change says it's sending until it's done.

/** What POST /app/admin answers. */
@Serializable
data class AdminData(
    val push: Push = Push(),
    val requests: List<Device> = emptyList(),
    val devices: List<Device> = emptyList(),
    val bans: List<Ban> = emptyList(),
    val admins: List<Admin> = emptyList(),
    val crews: List<Crew> = emptyList(),
) {
    @Serializable
    data class Push(val off: Boolean = false, val since: Double? = null)

    @Serializable
    data class Device(
        val device: String,
        val rider: String? = null,
        val claim: String? = null,
        val claimed: String? = null,
        val model: String? = null,
        val os: String? = null,
        val ver: String? = null,
        val via: String? = null,
        val seen: String? = null,
        val last: String? = null,
        val hidden: Int? = null,
        val quiet: Int? = null,
    ) {
        val short: String get() = device.take(8)
        val isQuiet: Boolean get() = (quiet ?: 0) != 0
        val isHidden: Boolean get() = (hidden ?: 0) != 0
        val about: String get() = listOfNotNull(model, os, ver?.let { "app $it" }).joinToString(" · ")
    }

    @Serializable
    data class Ban(val who: String, val until: Double)

    @Serializable
    data class Admin(val rider: String, val added_by: String? = null, val added_at: Double? = null)

    /** A real crew and who is in it; each rider's own flags aren't here. */
    @Serializable
    data class Crew(val id: String, val name: String, val riders: List<String> = emptyList())
}

object AdminStore {
    private const val TIMEOUT = 10_000

    private val dataState = MutableStateFlow<AdminData?>(null)
    /** The last view dwp-api sent, kept so the page has something at once. */
    val data: StateFlow<AdminData?> = dataState.asStateFlow()

    private val pushTappedState = MutableStateFlow<Boolean?>(null)
    /** The push switch as tapped, until dwp-api answers. */
    val pushTapped: StateFlow<Boolean?> = pushTappedState.asStateFlow()

    private val busyState = MutableStateFlow<Set<String>>(emptySet())
    /** Changes on their way, by [key]. */
    val busy: StateFlow<Set<String>> = busyState.asStateFlow()

    private val problemState = MutableStateFlow<String?>(null)
    /** The last thing that went wrong, shown until the next change. */
    val problem: StateFlow<String?> = problemState.asStateFlow()

    private val daysState = MutableStateFlow(7)
    val days: StateFlow<Int> = daysState.asStateFlow()

    private var loaded = false

    fun key(op: String, target: String = "") = "$op:$target"

    private fun file(context: Context) = File(context.filesDir, "admin.json")

    /** The kept view, once. */
    fun load(context: Context) {
        if (loaded) return
        loaded = true
        dataState.value = runCatching { runJson.decodeFromString(AdminData.serializer(), file(context).readText()) }.getOrNull()
    }

    fun setDays(context: Context, days: Int, scope: kotlinx.coroutines.CoroutineScope) {
        daysState.value = days
        scope.launch { refresh(context) }
    }

    suspend fun refresh(context: Context) {
        load(context)
        post(context, "admin", emptyMap())?.let { take(context, it) }
    }

    /** One change (live/API.md POST /app/admin/change): true once done. */
    /** [extra] tells apart changes of one kind on different things (a crew's riders) without sending it. */
    suspend fun change(context: Context, op: String, target: String = "", fields: Map<String, JsonElement> = emptyMap(), extra: String = ""): Boolean {
        val k = key(op, target.ifEmpty { extra })
        if (k in busyState.value) return false
        busyState.value = busyState.value + k
        problemState.value = null
        if (op == "push") (fields["off"] as? JsonPrimitive)?.booleanOrNull?.let { pushTappedState.value = it }
        try {
            val body = fields + mapOf("op" to JsonPrimitive(op)) + (if (target.isEmpty()) emptyMap() else mapOf("target" to JsonPrimitive(target)))
            val got = post(context, "admin/change", body) ?: return false
            take(context, got)
            return true
        } finally {
            busyState.value = busyState.value - k
            if (op == "push") pushTappedState.value = null
        }
    }

    private fun take(context: Context, got: AdminData) {
        dataState.value = got
        runCatching { file(context).writeText(runJson.encodeToString(AdminData.serializer(), got)) }
    }

    /** A signed POST; the view, or null with [problem] saying why. */
    private suspend fun post(context: Context, path: String, fields: Map<String, JsonElement>): AdminData? {
        val runs = Runs.get(context)
        val signer = runs.signer() ?: run { problemState.value = "This device has no key yet."; return null }
        val body = JsonObject(fields + mapOf("days" to JsonPrimitive(daysState.value), "key" to JsonPrimitive(signer.publicKey)))
            .toString().toByteArray()
        val reply = Net.post(AppApi.app(path), body, signer.sign(body), TIMEOUT)
            ?: run { problemState.value = "Couldn't reach downwind.pro. Try again in a bit."; return null }
        when (reply.status) {
            200 -> {
                val json = runCatching { runJson.parseToJsonElement(reply.body).jsonObject }.getOrNull()
                json?.get("state")?.jsonObject?.get("admin")?.jsonPrimitive?.booleanOrNull?.let { runs.heardAdmin(it) }
                val got = runCatching { runJson.decodeFromString(AdminData.serializer(), reply.body) }.getOrNull()
                    ?: run { problemState.value = "downwind.pro answered with something this app doesn't understand."; return null }
                // it answered, so an earlier failure no longer stands (#256)
                problemState.value = null
                return got
            }
            403 -> {
                runs.heardAdmin(false)
                problemState.value = "This device isn't an admin's any more."
            }
            400 -> problemState.value = runCatching {
                runJson.parseToJsonElement(reply.body).jsonObject["error"]?.jsonPrimitive?.content
            }.getOrNull() ?: "downwind.pro said no."
            else -> problemState.value = "downwind.pro said ${reply.status}. Try again in a bit."
        }
        return null
    }
}

/** Times as the admin screens show them: 24-hour, the date only when it isn't today. */
object AdminTime {
    private val time get() = DateTimeFormatter.ofPattern(Units.current.clockPattern, java.util.Locale.US)
    private val dated get() = DateTimeFormatter.ofPattern(Units.current.dateTimePattern, java.util.Locale.US)

    fun show(epoch: Double): String = show(Instant.ofEpochMilli((epoch * 1000).toLong()))

    fun show(iso: String?): String? = iso?.let { runCatching { show(OffsetDateTime.parse(it).toInstant()) }.getOrNull() }

    private fun show(i: Instant): String {
        val t = i.atZone(ZoneId.systemDefault())
        return (if (t.toLocalDate() == LocalDate.now()) time else dated).format(t)
    }
}

/** The red line that says notifications are off for everyone, Need help included. */
@Composable
fun PushOffBanner(since: Double?, onClick: (() -> Unit)? = null) {
    Column(
        Modifier.fillMaxWidth().background(Color(0xFFFF453A), RoundedCornerShape(12.dp))
            .let { if (onClick != null) it.clickable { onClick() } else it }.padding(12.dp),
    ) {
        Text("Notifications are OFF for everyone", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 15.sp)
        Text((since?.let { "Since ${AdminTime.show(it)} · " } ?: "") + "Need help alerts are not going out either",
            color = Color.White, fontSize = 12.sp)
    }
}

@Composable
private fun AdminPanel(content: @Composable () -> Unit) = Column(
    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(14.dp),
    verticalArrangement = Arrangement.spacedBy(6.dp),
) { content() }

@Composable
private fun LinkText(text: String, detail: String? = null, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onClick() }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, color = MaterialTheme.colorScheme.primary, fontSize = 16.sp, modifier = Modifier.weight(1f))
        detail?.let { Text(it, color = Secondary, fontSize = 14.sp) }
    }
}

@Composable
private fun Problem() {
    val problem by AdminStore.problem.collectAsState()
    problem?.let { Text(it, color = Color(0xFFFF9800), fontSize = 14.sp) }
}

@Composable
private fun Tag(text: String, color: Color) =
    Text(text, color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.Bold,
        modifier = Modifier.padding(start = 4.dp).background(color, RoundedCornerShape(5.dp)).padding(horizontal = 5.dp, vertical = 2.dp))

/** You → Admin. */
@Composable
fun AdminScreen(openRequests: () -> Unit, openDevices: () -> Unit, openBans: () -> Unit, openAdmins: () -> Unit, openCrews: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    val tapped by AdminStore.pushTapped.collectAsState()
    val busy by AdminStore.busy.collectAsState()
    val off = tapped ?: data?.push?.off ?: false
    LaunchedEffect(Unit) { AdminStore.refresh(context) }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (off) item { PushOffBanner(data?.push?.since) }
        item {
            AdminPanel {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Notifications for everyone", fontSize = 16.sp, modifier = Modifier.weight(1f))
                    Switch(!off, { on -> scope.launch { AdminStore.change(context, "push", fields = mapOf("off" to JsonPrimitive(!on))) } },
                        enabled = AdminStore.key("push") !in busy)
                }
                Text("Off: nothing goes to anyone's phone or watch, Need help included. Each one is posted to the admin room instead, never sent later.",
                    color = Secondary, fontSize = 12.sp)
            }
        }
        item {
            AdminPanel {
                LinkText("Requests", data?.requests?.size?.takeIf { it > 0 }?.toString(), openRequests)
                LinkText("Recent devices", data?.devices?.size?.toString(), openDevices)
                LinkText("Bans", data?.bans?.let { if (it.isEmpty()) "none" else "${it.size} now" }, openBans)
                LinkText("Admins", data?.admins?.joinToString(", ") { it.rider }, openAdmins)
                LinkText("Crews", data?.crews?.size?.toString(), openCrews)
            }
        }
        item { Problem() }
    }
}

/** Device claims waiting for an answer, as the bot posts them. */
@Composable
fun AdminRequestsScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    val busy by AdminStore.busy.collectAsState()
    val riders by LiveAlerts.riders.collectAsState()
    var adding by remember { mutableStateOf<AdminData.Device?>(null) }
    var linking by remember { mutableStateOf<AdminData.Device?>(null) }
    LaunchedEffect(Unit) { LiveAlerts.loadRiders() }
    fun link(d: AdminData.Device, rider: String, new: Boolean = false) = scope.launch {
        AdminStore.change(context, "link", d.device, mapOf("rider" to JsonPrimitive(rider), "new" to JsonPrimitive(new)))
    }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        val requests = data?.requests.orEmpty()
        if (requests.isEmpty()) item { Text("No requests waiting.", color = Secondary) }
        items(requests, key = { it.device }) { d ->
            val name = d.claim ?: "?"
            val known = name in riders
            AdminPanel {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("“$name”", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    Text(if (known) "  existing rider" else "  new rider", color = Secondary, fontSize = 12.sp, modifier = Modifier.weight(1f))
                    Text(d.short, fontFamily = FontFamily.Monospace, color = Secondary, fontSize = 12.sp)
                }
                Text(listOfNotNull(d.about.ifEmpty { null }, d.via?.let { "Heard about it from: $it" },
                    AdminTime.show(d.claimed)?.let { "Asked $it" }).joinToString("\n"), color = Secondary, fontSize = 12.sp)
                if (AdminStore.key("link", d.device) in busy || AdminStore.key("refuse", d.device) in busy) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                } else {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        TextButton({ if (known) { link(d, name) } else { adding = d } }) {
                            Text(if (known) "Link" else "Add $name", color = Color(0xFF30D158))
                        }
                        TextButton({ linking = d }) { Text("Link to…") }
                        TextButton({ scope.launch { AdminStore.change(context, "refuse", d.device) } }) {
                            Text("Decline", color = Color(0xFFFF6961))
                        }
                    }
                }
            }
        }
        item {
            Text("A link is done by the bot, which edits the request's post in the admin room; the request goes from here once it has.",
                color = Secondary, fontSize = 12.sp)
        }
        item { Problem() }
    }
    adding?.let { d ->
        val name = d.claim ?: ""
        AlertDialog(
            onDismissRequest = { adding = null },
            title = { Text("Add $name as a new rider?") },
            text = { Text("They get a page at $name.downwind.pro after the next publish.") },
            confirmButton = { TextButton({ adding = null; link(d, name, new = true) }) { Text("Add $name and link") } },
            dismissButton = { TextButton({ adding = null }) { Text("Cancel") } },
        )
    }
    linking?.let { d ->
        AlertDialog(
            onDismissRequest = { linking = null },
            title = { Text("Link ${d.short} to…") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                    riders.forEach { r ->
                        Text(r, fontSize = 16.sp, modifier = Modifier.fillMaxWidth().clickable { linking = null; link(d, r) }.padding(vertical = 8.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton({ linking = null }) { Text("Cancel") } },
        )
    }
}

/** How long a ban lasts: the bot's 30m, 2h, 1d, and a week. */
private val BAN_CHOICES = listOf("30 minutes" to 30, "2 hours" to 120, "1 day" to 1440, "7 days" to 10080)

@Composable
private fun BanDialog(who: String, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = close,
        title = { Text("No live sharing from $who for…") },
        text = {
            Column {
                BAN_CHOICES.forEach { (label, minutes) ->
                    Text(label, color = Color(0xFFFF6961), fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable {
                            close()
                            scope.launch { AdminStore.change(context, "ban", fields = mapOf("who" to JsonPrimitive(who), "minutes" to JsonPrimitive(minutes))) }
                        }.padding(vertical = 8.dp))
                }
                Text("Ends their open live sessions too. Their app keeps recording.", color = Secondary, fontSize = 12.sp)
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

/** Devices heard from lately: quiet, hide, end and ban from here. */
@Composable
fun AdminDevicesScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    val days by AdminStore.days.collectAsState()
    var picked by remember { mutableStateOf<AdminData.Device?>(null) }
    var banning by remember { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(8.dp))) {
                listOf("Today" to 1, "7 days" to 7, "30 days" to 30).forEach { (label, n) ->
                    Text(label, fontSize = 13.sp, color = if (n == days) Color.White else Secondary,
                        modifier = Modifier.weight(1f).background(if (n == days) Color(0xFF636366) else Color.Transparent, RoundedCornerShape(8.dp))
                            .clickable { AdminStore.setDays(context, n, scope) }.padding(vertical = 6.dp),
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                }
            }
        }
        items(data?.devices.orEmpty(), key = { it.device }) { d ->
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { picked = d }.padding(12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(listOfNotNull(d.rider ?: d.claim?.let { "asks: $it" } ?: "unlinked", d.model).joinToString(" · "), fontSize = 15.sp)
                    Text(listOfNotNull(d.short, AdminTime.show(d.seen ?: d.last)?.let { "seen $it" }, d.ver?.let { "app $it" }).joinToString(" · "),
                        color = Secondary, fontSize = 12.sp)
                }
                if (d.rider != null && data?.bans?.any { it.who == d.rider } == true) Tag("BANNED", Color(0xFFFF453A))
                if (d.isQuiet) Tag("QUIET", Color(0xFF5E5CE6))
                if (d.isHidden) Tag("HIDDEN", Color.Gray)
            }
        }
        item { Problem() }
    }
    picked?.let { d ->
        fun act(op: String) {
            picked = null
            scope.launch { AdminStore.change(context, op, d.device) }
        }
        AlertDialog(
            onDismissRequest = { picked = null },
            title = { Text(listOfNotNull(d.rider ?: "unlinked", d.model).joinToString(" · ")) },
            text = {
                Column {
                    Text(if (d.isQuiet) "Notify as usual" else "Quiet (notifies only like a guest)", fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { act(if (d.isQuiet) "unquiet" else "quiet") }.padding(vertical = 8.dp))
                    Text(if (d.isHidden) "Count again" else "Hide from counts", fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { act(if (d.isHidden) "unhide" else "hide") }.padding(vertical = 8.dp))
                    d.rider?.let { r ->
                        Text("End $r's live sessions now", fontSize = 16.sp,
                            modifier = Modifier.fillMaxWidth().clickable {
                                picked = null
                                scope.launch { AdminStore.change(context, "end", fields = mapOf("who" to JsonPrimitive(r))) }
                            }.padding(vertical = 8.dp))
                        Text("Ban $r from live sharing…", fontSize = 16.sp, color = Color(0xFFFF6961),
                            modifier = Modifier.fillMaxWidth().clickable { picked = null; banning = r }.padding(vertical = 8.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton({ picked = null }) { Text("Cancel") } },
        )
    }
    banning?.let { BanDialog(it) { banning = null } }
}

/** Who can't share live right now, and lifting it; also banning a guest by the name the live map shows. */
@Composable
fun AdminBansScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    var name by remember { mutableStateOf("") }
    var banning by remember { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        val bans = data?.bans.orEmpty()
        if (bans.isEmpty()) item { Text("Nobody is banned from live sharing.", color = Secondary) }
        items(bans, key = { it.who }) { b ->
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(b.who, fontSize = 15.sp)
                    Text("until ${AdminTime.show(b.until)}", color = Secondary, fontSize = 12.sp)
                }
                TextButton({ scope.launch { AdminStore.change(context, "unban", fields = mapOf("who" to JsonPrimitive(b.who))) } }) { Text("Lift") }
            }
        }
        item {
            AdminPanel {
                OutlinedTextField(name, { name = it.take(40) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("Rider, or a guest's name (flying-ray-417)") })
                TextButton({ banning = name.trim().lowercase() }, enabled = name.isNotBlank()) {
                    Text("Ban from live sharing…", color = if (name.isNotBlank()) Color(0xFFFF6961) else Secondary)
                }
            }
        }
        item { Problem() }
    }
    banning?.let { BanDialog(it) { banning = null } }
}

/** Who has these controls; any admin adds or removes others, not themselves. */
@Composable
fun AdminAdminsScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    val riders by LiveAlerts.riders.collectAsState()
    val log by Runs.get(context).log.collectAsState()
    val me = linkedRider(log.account)
    var picking by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { LiveAlerts.loadRiders() }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        items(data?.admins.orEmpty(), key = { it.rider }) { a ->
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(a.rider, fontSize = 15.sp)
                    a.added_by?.let { by ->
                        Text("added by $by" + (a.added_at?.let { ", ${AdminTime.show(it)}" } ?: ""), color = Secondary, fontSize = 12.sp)
                    }
                }
                if (a.rider != me) {
                    TextButton({ scope.launch { AdminStore.change(context, "admin-remove", fields = mapOf("rider" to JsonPrimitive(a.rider))) } }) {
                        Text("Remove", color = Color(0xFFFF6961))
                    }
                }
            }
        }
        item { LinkText("Make a rider an admin") { picking = true } }
        item {
            Text("Any admin can add or remove other admins, but not themselves. Everything an admin does here is also posted in the admin room.",
                color = Secondary, fontSize = 12.sp)
        }
        item { Problem() }
    }
    if (picking) {
        val have = data?.admins.orEmpty().map { it.rider }.toSet()
        AlertDialog(
            onDismissRequest = { picking = false },
            title = { Text("Make an admin") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                    riders.filter { it !in have }.forEach { r ->
                        Text(r, fontSize = 16.sp, modifier = Modifier.fillMaxWidth().clickable {
                            picking = false
                            scope.launch { AdminStore.change(context, "admin-add", fields = mapOf("rider" to JsonPrimitive(r))) }
                        }.padding(vertical = 8.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton({ picking = false }) { Text("Cancel") } },
        )
    }
}

/** Every crew: make one, or open one to rename, fill, empty or delete it. */
@Composable
fun AdminCrewsScreen(open: (String) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    var naming by remember { mutableStateOf(false) }
    var name by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { AdminStore.refresh(context) }
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (data?.crews.isNullOrEmpty()) item { Text("No crews yet.", color = Secondary, fontSize = 14.sp) }
        items(data?.crews.orEmpty(), key = { it.id }) { c ->
            AdminPanel { LinkText(c.name, if (c.riders.size == 1) "1 rider" else "${c.riders.size} riders") { open(c.id) } }
        }
        item { LinkText("New crew") { name = ""; naming = true } }
        item {
            Text("A rider you add hears about everyone in the crew (going, start, end and messages) until they change it on the crew's page under Notifications.",
                color = Secondary, fontSize = 12.sp)
        }
        item { Problem() }
    }
    if (naming) {
        AlertDialog(
            onDismissRequest = { naming = false },
            title = { Text("New crew") },
            text = { OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true) },
            confirmButton = {
                TextButton({
                    naming = false
                    val n = name.trim()
                    if (n.isNotEmpty()) scope.launch { AdminStore.change(context, "crew-new", fields = mapOf("name" to JsonPrimitive(n))) }
                }) { Text("Make it") }
            },
            dismissButton = { TextButton({ naming = false }) { Text("Cancel") } },
        )
    }
}

/** One crew: who is in it, adding and removing riders, renaming and deleting. */
@Composable
fun AdminCrewScreen(id: String, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val data by AdminStore.data.collectAsState()
    val busy by AdminStore.busy.collectAsState()
    val riders by LiveAlerts.riders.collectAsState()
    val crew = data?.crews?.firstOrNull { it.id == id }
    var picking by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var name by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { LiveAlerts.loadRiders() }
    val crewField = mapOf("crew" to JsonPrimitive(id))
    LazyColumn(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (crew == null) {
            item { Text("This crew isn't there any more.", color = Secondary, fontSize = 14.sp) }
        } else {
            item { Text(crew.name, fontSize = 20.sp, fontWeight = FontWeight.Bold) }
            if (crew.riders.isEmpty()) item { Text("Nobody in it yet.", color = Secondary, fontSize = 14.sp) }
            items(crew.riders, key = { it }) { r ->
                Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(r, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    if (AdminStore.key("crew-remove", r) in busy) {
                        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    } else {
                        TextButton({
                            scope.launch { AdminStore.change(context, "crew-remove", fields = crewField + ("rider" to JsonPrimitive(r)), extra = r) }
                        }) { Text("Remove", color = Color(0xFFFF6961)) }
                    }
                }
            }
            item {
                AdminPanel {
                    LinkText("Add a rider") { picking = true }
                    LinkText("Rename") { name = crew.name; renaming = true }
                    Text("Delete crew", color = Color(0xFFFF6961), fontSize = 16.sp,
                        modifier = Modifier.fillMaxWidth().clickable { deleting = true }.padding(vertical = 6.dp))
                }
            }
        }
        item { Problem() }
    }
    if (picking) {
        val have = crew?.riders.orEmpty().toSet()
        AlertDialog(
            onDismissRequest = { picking = false },
            title = { Text("Add to ${crew?.name ?: "crew"}") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                    riders.filter { it !in have }.forEach { r ->
                        Text(r, fontSize = 16.sp, modifier = Modifier.fillMaxWidth().clickable {
                            picking = false
                            scope.launch { AdminStore.change(context, "crew-add", fields = crewField + ("rider" to JsonPrimitive(r)), extra = r) }
                        }.padding(vertical = 8.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton({ picking = false }) { Text("Cancel") } },
        )
    }
    if (renaming) {
        AlertDialog(
            onDismissRequest = { renaming = false },
            title = { Text("Rename crew") },
            text = { OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true) },
            confirmButton = {
                TextButton({
                    renaming = false
                    val n = name.trim()
                    if (n.isNotEmpty()) scope.launch { AdminStore.change(context, "crew-rename", fields = crewField + ("name" to JsonPrimitive(n))) }
                }) { Text("Rename") }
            },
            dismissButton = { TextButton({ renaming = false }) { Text("Cancel") } },
        )
    }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete ${crew?.name ?: "this crew"}?") },
            text = { Text("Everyone in it stops hearing about each other through it. Their other crews don't change.") },
            confirmButton = {
                TextButton({
                    deleting = false
                    scope.launch { if (AdminStore.change(context, "crew-delete", fields = crewField)) back() }
                }) { Text("Delete crew", color = Color(0xFFFF6961)) }
            },
            dismissButton = { TextButton({ deleting = false }) { Text("Cancel") } },
        )
    }
}
