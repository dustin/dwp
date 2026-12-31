package pro.downwind.phone

import pro.downwind.wear.feed.OutRider
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.HintColor
import pro.downwind.wear.feed.EscortMessage
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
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
import pro.downwind.wear.feed.HintReceipt
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import pro.downwind.wear.feed.EscortInfo
import pro.downwind.wear.feed.ESCORT_ICON
import pro.downwind.wear.feed.ESCORT_ICONS
import pro.downwind.wear.feed.LiveTrails
import pro.downwind.wear.feed.OutText
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.feed.Units

/** The live map's line about escort mode (#68): a button to start it, or what it's sharing and a Stop. Messages are a dialog (the panel's Messages); how the last one did is [SendBanner]. */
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
                val with = if (info.riders.isEmpty()) null else "with " + info.riders.joinToString(", ")
                val status = e.problem ?: e.failing?.let { "Not getting through ($it), retrying" }
                    ?: listOfNotNull(with, e.sentAt?.let { "sent ${OutText.age(System.currentTimeMillis() / 1000.0 - it)} ago" } ?: "starting…").joinToString(" · ")
                Text(status, fontSize = 12.sp, color = if (e.failing != null) OldColor else Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            TextButton(onClick = { setup = true }) { Text("Edit") }
            Button(onClick = { Escort.stop() }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFE5322D))) { Text("Stop") }
        }
        e.placing?.let { Text("Tap the map to place ${it.text.lowercase()}", fontSize = 12.sp, color = Color(0xFFFFD60A)) }
        // what riders in your crews sent you, newest first
        e.heard.take(2).forEach { (from, h) ->
            Row(Modifier.fillMaxWidth().padding(top = 4.dp).background(Color(h.tint.argb), RoundedCornerShape(10.dp)).padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val fg = if (h.tint.darkText) Color.Black else Color.White
                Text(h.symbol, fontSize = 18.sp)
                Text(h.title, fontSize = 14.sp, fontWeight = FontWeight.Bold, color = fg, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(from, fontSize = 12.sp, color = fg.copy(alpha = 0.8f), maxLines = 1)
            }
        }
    } else if (rec.phase != Recorder.Phase.RUNNING && rec.phase != Recorder.Phase.SAVING) {
        Text("$ESCORT_ICON Be an escort", fontSize = 13.sp, color = Color(0xFF0A84FF),
            modifier = Modifier.padding(top = 6.dp).clickable { setup = true })
        e.refused?.let { Text("Escort stopped: $it", fontSize = 12.sp, color = OldColor) }
    }
    if (setup) {
        EscortSetup(trails.filter { !it.finished && !it.isReplay }.map { it.rider }, info) { setup = false }
    }
}

/**
 * How the escort's last message is doing, over the map (Dustin 2026-12-24: very obvious that it's being sent,
 * delivered, acknowledged, and on screen for at least a few seconds). It stays until every rider has it (or
 * acknowledged it, when it asks for that) and [LINGER] seconds more, or a minute at most (two for an acknowledgement).
 * Mirrors SendBanner in apps/apple/Phone/Escort.swift.
 */
@Composable
fun SendBanner(mine: pro.downwind.wear.feed.Escort?, now: Double) {
    val e by Escort.ui.collectAsState()
    val h = e.sent.firstOrNull() ?: return
    val rs = Escort.receipts(h, mine)
    val through = h.id in e.through
    if (!bannerShowing(h, rs, through, System.currentTimeMillis() / 1000.0) && e.echo != h.id) return
    val (mark, color) = receiptBadge(h, rs, through)
    Row(
        Modifier.fillMaxWidth().background(Color(0xE61C1C1E), RoundedCornerShape(12.dp))
            .border(2.dp, if (e.echo == h.id) Color(0xFFFFD60A) else Color(h.tint.argb), RoundedCornerShape(12.dp)).padding(10.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top,
    ) {
        Text(h.symbol, fontSize = 20.sp)
        Column(Modifier.weight(1f)) {
            val to = h.to?.joinToString(", ") ?: "everyone"
            Text("${h.title} → $to", fontSize = 14.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            ReceiptLine(h, rs, through)
        }
        Text(mark, fontSize = 16.sp, fontWeight = FontWeight.ExtraBold, color = color)
    }
}

private const val LINGER = 8.0

private fun bannerShowing(h: EscortHint, rs: List<HintReceipt>, through: Boolean, now: Double): Boolean {
    val giveUp = if (h.needsAck) 120.0 else 60.0
    val target = if (h.needsAck) HintReceipt.State.ACKNOWLEDGED else HintReceipt.State.GOT
    val done = through && rs.isNotEmpty() && rs.all { it.state == target || it.state == HintReceipt.State.ACKNOWLEDGED }
    val last = rs.mapNotNull { it.after }.maxOrNull()
    if (done && last != null) return now < h.t + last + LINGER
    return now - h.t < giveUp
}

/** The riders an escort is with: how far and which way from it, and how fast; off course in orange (#170). */
@Composable
fun RiderStrip(with: List<LiveTrails.Trail>, here: OutRider.Pt?, now: Double) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        with.forEach { t ->
            val line = run {
                val off = if (t.offCourse) t.route?.offWords?.substringBefore(" · ") else null
                off ?: t.stats(now)?.let { s ->
                    listOfNotNull(
                        here?.let { h ->
                            val (v, u) = Geo.distance(Geo.meters(h.lat, h.lon, s.last.lat, s.last.lon))
                            "$v $u ${Geo.compass(Geo.bearing(h.lat, h.lon, s.last.lat, s.last.lon))}"
                        },
                        s.speed?.let { "${Units.current.speedWhole(it * 3.6)}" },
                    ).joinToString(" · ")
                } ?: "—"
            }
            Column(
                Modifier.background(Color.Black.copy(alpha = 0.35f), RoundedCornerShape(9.dp))
                    .then(if (t.offCourse) Modifier.border(2.dp, Color(0xFFFF9F0A), RoundedCornerShape(9.dp)) else Modifier)
                    .padding(horizontal = 8.dp, vertical = 5.dp),
            ) {
                Text(t.rider, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                Text(line, fontSize = 11.sp, color = if (t.offCourse) Color(0xFFFF9F0A) else Secondary, maxLines = 1)
            }
        }
    }
}

/** Who the next message is for. */
@Composable
private fun ToMenu(riders: List<String>, e: Escort.State) {
    var picking by remember { mutableStateOf(false) }
    val all = if (riders.size > 1) "everyone (${riders.size})" else "everyone"
    Box {
        Text("To ${e.hintTo ?: all} ▾", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            color = Color(0xFF0A84FF), modifier = Modifier.clickable { picking = true }.padding(vertical = 4.dp))
        DropdownMenu(expanded = picking, onDismissRequest = { picking = false }) {
            DropdownMenuItem(text = { Text(all.replaceFirstChar { it.uppercase() }) }, onClick = { Escort.hintTo(null); picking = false })
            riders.forEach { r ->
                DropdownMenuItem(text = { Text(r) }, onClick = { Escort.hintTo(r); picking = false })
            }
        }
    }
}

/** One saved message: a tap sends it (or, with a place, waits for the map); a long press edits it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MessageChip(m: EscortMessage, armed: Boolean, modifier: Modifier = Modifier, mine: pro.downwind.wear.feed.Escort? = null, edit: (() -> Unit)? = null, after: () -> Unit = {}) {
    val fg = if (m.tint.darkText) Color.Black else Color.White
    val e by Escort.ui.collectAsState()
    val haptic = LocalHapticFeedback.current
    val last = Escort.recent(m)
    Row(
        modifier.background(Color(m.tint.argb), RoundedCornerShape(10.dp))
            .then(if (armed) Modifier.border(3.dp, Color.White, RoundedCornerShape(10.dp)) else Modifier)
            .then(if (last != null && e.echo == last.id) Modifier.border(3.dp, Color(0xFFFFD60A), RoundedCornerShape(10.dp)) else Modifier)
            .combinedClickable(onClick = {
                if (Escort.send(m)) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                after()
            }, onLongClick = edit)
            .padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(m.emoji, fontSize = 15.sp)
        Text(m.text, fontSize = 13.sp, fontWeight = FontWeight.Bold, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (m.ack) Text("ACK", fontSize = 9.sp, fontWeight = FontWeight.ExtraBold, color = fg.copy(alpha = 0.85f))
        m.placeAim?.let { Text(if (it == EscortHint.Aim.AVOID) "⚠️" else "📍", fontSize = 10.sp) }
        // sent lately: how it's doing, so nobody taps it again to be sure
        if (last != null) {
            val (mark, color) = receiptBadge(last, Escort.receipts(last, mine), last.id in e.through)
            Text(mark, fontSize = 10.sp, fontWeight = FontWeight.ExtraBold, color = color,
                modifier = Modifier.background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(8.dp)).padding(horizontal = 4.dp, vertical = 1.dp))
        }
    }
}

/**
 * How a sent message is doing, rider by rider (#171 receipts): "✓✓ Dustin acknowledged 4 s · ✓ Walter not picked up yet".
 * ✓ on the server, ✓✓ on the rider's watch or phone, green once acknowledged. Mirrors ReceiptLine in apps/apple/Phone/Escort.swift.
 */
@Composable
private fun ReceiptLine(h: EscortHint, receipts: List<HintReceipt>, through: Boolean) {
    if (receipts.isEmpty()) {
        Text(if (through) "✓ Sent · not picked up yet" else "Sending…", fontSize = 11.sp, color = if (through) Secondary else OldColor)
        return
    }
    val green = Color(0xFF30D158)
    val yellow = Color(0xFFFFD60A)
    val text = buildAnnotatedString {
        receipts.forEachIndexed { i, r ->
            if (i > 0) append(" · ")
            val name = r.rider
            val age = r.after?.let { " " + OutText.age(it) } ?: ""
            when (r.state) {
                HintReceipt.State.SENDING -> withStyle(SpanStyle(color = OldColor)) { append("… $name sending") }
                HintReceipt.State.SENT -> withStyle(SpanStyle(color = yellow)) { append("✓ $name not picked up yet") }
                HintReceipt.State.GOT -> if (h.needsAck) withStyle(SpanStyle(color = yellow)) { append("✓✓ $name has it, not acknowledged") }
                    else withStyle(SpanStyle(color = green)) { append("✓✓ $name has it$age") }
                HintReceipt.State.ACKNOWLEDGED -> withStyle(SpanStyle(color = green)) { append("✓✓ $name acknowledged$age") }
            }
        }
    }
    Text(text, fontSize = 11.sp)
}

/** A message's state in one mark, for its chip: … sending, ✓ sent, ✓✓ every rider has it (acknowledged, when it asks for that). */
private fun receiptBadge(h: EscortHint, rs: List<HintReceipt>, through: Boolean): Pair<String, Color> {
    if (!through) return "…" to OldColor
    if (rs.isEmpty()) return "✓" to Color.White
    val done = if (h.needsAck) HintReceipt.State.ACKNOWLEDGED else HintReceipt.State.GOT
    if (rs.all { it.state == done || it.state == HintReceipt.State.ACKNOWLEDGED }) return "✓✓" to Color(0xFF30D158)
    if (rs.any { it.state == HintReceipt.State.GOT || it.state == HintReceipt.State.ACKNOWLEDGED }) return "✓✓" to Color.White
    return "✓" to Color.White
}


private val HM get() = java.time.format.DateTimeFormatter.ofPattern(Units.current.clockPattern, java.util.Locale.US).withZone(java.time.ZoneId.systemDefault())

/** All the saved messages (send; long press to edit or delete), a new one, and the ones sent with who acknowledged them. */
@Composable
fun MessagesDialog(riders: List<String>, e: Escort.State, mine: pro.downwind.wear.feed.Escort?, close: () -> Unit) {
    val saved by Escort.messages.collectAsState()
    var editing by remember { mutableStateOf<EscortMessage?>(null) }
    var composing by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Messages") },
        text = {
            LazyColumn(Modifier.heightIn(max = 480.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                item { ToMenu(riders, e) }
                items(saved, key = { it.id }) { m -> MessageChip(m, e.placing?.id == m.id, Modifier.fillMaxWidth(), mine, edit = { editing = m }, after = close) }
                item {
                    Text("＋ New message", fontSize = 14.sp, color = Color(0xFF0A84FF), modifier = Modifier.clickable { composing = true }.padding(vertical = 6.dp))
                    Text("A tap sends; hold one to edit or delete it. Riders in your crews see these. ✓ sent, ✓✓ on their watch or phone, green once they have it (or acknowledged it).", fontSize = 11.sp, color = Secondary)
                }
                if (e.sent.isNotEmpty()) {
                    item { Text("SENT", fontSize = 11.sp, color = Secondary, modifier = Modifier.padding(top = 8.dp)) }
                    items(e.sent, key = { "sent-" + it.id }) { h ->
                        Column {
                            val to = h.to?.joinToString(", ") ?: "everyone"
                            Text("${h.symbol} ${h.title} → $to · ${HM.format(java.time.Instant.ofEpochSecond(h.t.toLong()))}", fontSize = 13.sp)
                            ReceiptLine(h, Escort.receipts(h, mine), h.id in e.through)
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = close) { Text("Done") } },
    )
    editing?.let { m -> ComposerDialog(m, editing = true) { editing = null } }
    if (composing) ComposerDialog(null, editing = false) { sent -> composing = false; if (sent) close() }
}

/** Writing a message (#171): text, one emoji, one of seven colors, and whether it needs an acknowledgement, has a place, and is kept. */
@Composable
private fun ComposerDialog(start: EscortMessage?, editing: Boolean, done: (sent: Boolean) -> Unit) {
    val e by Escort.ui.collectAsState()
    var text by remember { mutableStateOf(start?.text ?: "") }
    var emoji by remember { mutableStateOf(start?.emoji ?: "💬") }
    var color by remember { mutableStateOf(start?.tint ?: HintColor.BLUE) }
    var ack by remember { mutableStateOf(start?.ack ?: false) }
    // A place picked on the map, and whether the rider goes there or keeps clear (Dustin 2026-12-24).
    var place by remember { mutableStateOf(start?.placeAim) }
    var keep by remember { mutableStateOf(true) }
    fun made(): EscortMessage {
        val base = start ?: EscortMessage(text = "", emoji = emoji)
        var m = base.copy(text = text.trim(), emoji = emoji, color = color.id, ack = ack, place = place != null, aim = place?.id)
        // edited into something else: no longer the old fixed hint
        val fixed = EscortMessage.starting.firstOrNull { it.kind != null && it.kind == m.kind }
        if (fixed != null && (fixed.text != m.text || fixed.placeAim != m.placeAim)) m = m.copy(kind = null)
        return m
    }
    AlertDialog(
        onDismissRequest = { done(false) },
        title = { Text(if (editing) "Edit message" else "New message") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(text, { text = EscortMessage.fit(it) }, singleLine = true, placeholder = { Text("Stop, look around") },
                    supportingText = { Text("Up to ${EscortMessage.MAX_TEXT} characters, so it fits the watch in big type.") })
                EscortMessage.emojis.chunked(8).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { x ->
                            Text(x, fontSize = 20.sp, modifier = Modifier
                                .background(if (x == emoji) Color(0xFF3A3A3C) else Color.Transparent, RoundedCornerShape(7.dp))
                                .clickable { emoji = x }.padding(3.dp))
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HintColor.entries.forEach { c ->
                        Box(Modifier.size(28.dp).background(Color(c.argb), CircleShape)
                            .then(if (c == color) Modifier.border(3.dp, Color.White, CircleShape) else Modifier)
                            .clickable { color = c })
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(ack, { ack = it }); Text("Needs acknowledgement") }
                Text("Place on the map", fontSize = 13.sp, color = Secondary)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf(null to "None", EscortHint.Aim.GO to "Go here", EscortHint.Aim.AVOID to "Keep clear").forEach { (a, label) ->
                        androidx.compose.material3.FilterChip(selected = place == a, onClick = { place = a }, label = { Text(label) })
                    }
                }
                if (!editing) Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(keep, { keep = it }); Text("Save for next time") }
            }
        },
        confirmButton = {
            if (editing) {
                TextButton(enabled = text.isNotBlank(), onClick = { Escort.saveMessage(made()); done(false) }) { Text("Save") }
            } else {
                TextButton(enabled = text.isNotBlank() && e.on, onClick = {
                    val m = made()
                    if (keep) Escort.saveMessage(m)
                    Escort.send(m)
                    done(true)
                }) { Text(e.hintTo?.let { "Send to $it" } ?: "Send to everyone") }
            }
        },
        dismissButton = {
            if (editing && start != null) {
                TextButton(onClick = { Escort.setMessages(Escort.messages.value.filterNot { it.id == start.id }); done(false) }) {
                    Text("Delete", color = Color(0xFFE5322D))
                }
            } else {
                TextButton(onClick = { done(false) }) { Text("Cancel") }
            }
        },
    )
}

/** Starting escort mode, or changing it: its name and icon, and which riders out now they're with (none is fine). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EscortSetup(riders: List<String>, current: EscortInfo?, close: () -> Unit) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("escort", Context.MODE_PRIVATE) }
    // a new escort starts as the rider's real name, else their username as it is
    var label by remember {
        mutableStateOf(current?.label ?: prefs.getString("label", "")?.takeIf { it.isNotBlank() }
            ?: EscortInfo.defaultLabel(pro.downwind.wear.Runs.get(context).log.value.account?.takeIf { it.status == "linked" }?.name,
                RiderRuns.files(context).cached(pro.downwind.wear.feed.SiteFiles.RIDERS)?.text) ?: "")
    }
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
                        Text(r)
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
