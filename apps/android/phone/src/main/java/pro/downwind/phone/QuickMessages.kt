package pro.downwind.phone

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import pro.downwind.wear.feed.EscortMessage
import pro.downwind.wear.feed.HintColor
import pro.downwind.wear.feed.QuickMessage
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.RunPrefs
import java.util.UUID
import pro.downwind.wear.feed.Units

// Quick messages from a run (#63, #64): the rider's list, kept in RunPrefs
// and sent to the watch with the run screen (Pairing). Mirrors
// apps/apple/Phone/QuickMessagesEditor.swift and
// apps/apple/Shared/QuickMessagesView.swift.

private const val UNDO_MS = 5_000L
private const val HOLD_MS = 3_000

/** Where a message waits out its Undo: not the sheet's, so closing the sheet doesn't stop it. */
private val waits = CoroutineScope(SupervisorJob() + Dispatchers.Main)

private val HM get() = java.time.format.DateTimeFormatter.ofPattern(Units.current.clockPattern, java.util.Locale.US).withZone(java.time.ZoneId.systemDefault())

/** A message in its own color, its emoji first. */
@Composable
private fun QuickChip(q: QuickMessage, modifier: Modifier = Modifier, dim: Boolean = false) {
    val fg = if (q.tint.darkText) Color.Black else Color.White
    Row(
        modifier.fillMaxWidth().background(Color(q.tint.argb).copy(alpha = if (dim) 0.4f else 1f), RoundedCornerShape(10.dp))
            .padding(horizontal = 12.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(q.symbol, fontSize = 18.sp)
        Text(q.text, fontSize = 16.sp, fontWeight = FontWeight.Bold, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * You › Messages: the everyday messages, each with its emoji and color (the
 * same look as an escort's, unified messages 2026-12-29), and apart from
 * them the urgent one (Need help): its words can change, but it stays, 🆘 in
 * red, on top of the watch's pages, sent with a hold.
 */
@Composable
fun QuickMessagesScreen() {
    val list by RunPrefs.quickMessages.collectAsState()
    val plain = list.filter { !it.urgent }
    val urgent = list.filter { it.urgent }
    var editing by remember { mutableStateOf<QuickMessage?>(null) }
    fun setPlain(p: List<QuickMessage>) = RunPrefs.setQuickMessages(p + urgent)
    // A list from before this editor may have no urgent message left.
    LaunchedEffect(Unit) {
        if (urgent.isEmpty()) QuickMessage.STARTING.firstOrNull { it.urgent }?.let { RunPrefs.setQuickMessages(list + it) }
    }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("MESSAGES", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
        plain.forEachIndexed { i, q ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                QuickChip(q, Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).clickable { editing = q })
                // the watch shows them in this order
                Text("▲", fontSize = 16.sp, color = if (i > 0) Color.White else Color.DarkGray, modifier = Modifier
                    .clickable(enabled = i > 0) { setPlain(plain.toMutableList().also { it.add(i - 1, it.removeAt(i)) }) }
                    .padding(horizontal = 8.dp, vertical = 10.dp))
                Text("▼", fontSize = 16.sp, color = if (i < plain.lastIndex) Color.White else Color.DarkGray, modifier = Modifier
                    .clickable(enabled = i < plain.lastIndex) { setPlain(plain.toMutableList().also { it.add(i + 1, it.removeAt(i)) }) }
                    .padding(horizontal = 8.dp, vertical = 10.dp))
            }
        }
        Text("＋ New message", fontSize = 16.sp, color = Color(0xFF0A84FF), modifier = Modifier
            .clickable { editing = QuickMessage(UUID.randomUUID().toString(), "", emoji = "💬", color = HintColor.BLUE.id) }
            .padding(vertical = 6.dp))
        Text("Your crews get these during a run. Tap one to edit it.", fontSize = 12.sp, color = Secondary)

        Spacer(Modifier.height(12.dp))
        Text("ASKING FOR HELP", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
        urgent.forEach { m ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(m.symbol, fontSize = 18.sp)
                // Spaces stay while typing; LiveSender trims when it sends.
                OutlinedTextField(m.text, { t ->
                    val one = EscortMessage.fit(t.filter { it != '\n' })
                    RunPrefs.setQuickMessages(RunPrefs.quickMessages.value.map { if (it.id == m.id) it.copy(text = one) else it })
                }, singleLine = true, modifier = Modifier.weight(1f))
            }
        }
        Text(
            "Needs a 3 second hold. Alerts everyone with the app, even people who don't follow you, " +
                "and keeps you red on the maps until your next message. It alerts friends, not 911.",
            fontSize = 12.sp, color = Secondary,
        )

        Spacer(Modifier.height(12.dp))
        Text("Start over with the standard list", fontSize = 16.sp, color = Color(0xFF0A84FF), modifier = Modifier
            .clickable { RunPrefs.setQuickMessages(QuickMessage.STARTING) }
            .padding(vertical = 6.dp))
    }
    editing?.let { m ->
        val known = list.any { it.id == m.id }
        QuickComposer(m, known, done = { made ->
            if (made != null) {
                if (known) RunPrefs.setQuickMessages(RunPrefs.quickMessages.value.map { if (it.id == made.id) made else it })
                else setPlain(plain + made)
            }
            editing = null
        }, delete = { setPlain(plain.filterNot { it.id == m.id }); editing = null })
    }
}

/**
 * Writing or changing one message: its words, one emoji, one color. The
 * escort's composer (EscortViews) without what only an escort's message has
 * (an acknowledgement, a place): rider messages never ask for one (Dustin 2026-12-29).
 */
@Composable
private fun QuickComposer(start: QuickMessage, editing: Boolean, done: (QuickMessage?) -> Unit, delete: () -> Unit) {
    var text by remember { mutableStateOf(start.text) }
    var emoji by remember { mutableStateOf(start.emoji ?: "💬") }
    var color by remember { mutableStateOf(start.color?.let { HintColor.of(it) } ?: HintColor.BLUE) }
    AlertDialog(
        onDismissRequest = { done(null) },
        title = { Text(if (editing) "Edit message" else "New message") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(text, { text = EscortMessage.fit(it.filter { c -> c != '\n' }) }, singleLine = true,
                    placeholder = { Text("Going to be a while") },
                    supportingText = { Text("Up to ${QuickMessage.MAX_LENGTH} characters, so it fits the watch in big type.") })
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
            }
        },
        confirmButton = {
            TextButton(enabled = text.isNotBlank(), onClick = {
                done(start.copy(text = text.trim(), emoji = emoji, color = color.id, ack = null))
            }) { Text("Save") }
        },
        dismissButton = {
            if (editing) TextButton(onClick = delete) { Text("Delete", color = BadColor) }
            else TextButton(onClick = { done(null) }) { Text("Cancel") }
        },
    )
}

/**
 * The run screen's Message sheet: Where you're headed stays on the run
 * screen; this is the list, a tap to send. A normal one waits 5 s with Undo
 * first; Need help needs a 3 s hold and goes at once. LiveSender sends it
 * with the next batch, now, and keeps resending until dwp-api has it.
 */
@Composable
fun QuickMessagesSheet(close: () -> Unit) {
    val list by RunPrefs.quickMessages.collectAsState()
    val live by LiveSender.ui.collectAsState()
    val haptic = LocalHapticFeedback.current
    var queued by remember { mutableStateOf<Pair<QuickMessage, Long>?>(null) }
    var wait by remember { mutableStateOf<Job?>(null) }
    var now by remember { mutableDoubleStateOf(System.currentTimeMillis().toDouble()) }
    LaunchedEffect(queued) {
        while (queued != null) {
            now = System.currentTimeMillis().toDouble()
            delay(250)
        }
    }
    fun say(q: QuickMessage) {
        LiveSender.say(q)
        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
    }
    AlertDialog(
        // The wait goes on if the sheet is closed: it sends then.
        onDismissRequest = close,
        title = { Text("Message") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (Pairing.watchLive) {
                    Text("Your watch is sharing this run live: send messages from the watch.", fontSize = 13.sp, color = Secondary)
                }
                val q = queued
                if (q != null) {
                    val left = ((UNDO_MS - (now - q.second)) / 1000).coerceAtLeast(0.0).let { kotlin.math.ceil(it).toInt() }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Sending “${q.first.text}” in $left s", fontSize = 13.sp, modifier = Modifier.weight(1f))
                        TextButton(onClick = { wait?.cancel(); wait = null; queued = null }) { Text("Undo", color = OldColor) }
                    }
                } else {
                    val p = live.pending.lastOrNull()
                    val s = live.lastSaid
                    when {
                        p != null -> Text("“${p.text}” goes as soon as there's signal" + (live.refused?.let { " ($it)" } ?: ""),
                            fontSize = 13.sp, color = OldColor)
                        s != null -> Text("Sent ${HM.format(java.time.Instant.ofEpochSecond(s.t.toLong()))}: ${s.text}",
                            fontSize = 13.sp, color = Color(0xFF30D158))
                    }
                }
                list.filter { QuickMessage.clean(it.text).isNotEmpty() }.forEach { m ->
                    if (m.urgent) {
                        HoldToSend(m) { say(m) }
                    } else {
                        QuickChip(m, Modifier.clip(RoundedCornerShape(10.dp)).clickable(enabled = queued == null) {
                            val at = System.currentTimeMillis()
                            queued = m to at
                            wait = waits.launch {
                                delay(UNDO_MS)
                                queued = null
                                say(m)
                            }
                        }, dim = queued != null)
                    }
                }
                Text(
                    "Goes to your crews: on their watch if they're out, a notification if not; shown next to you on the live maps. " +
                        "Urgent ones alert everyone with the app. They alert friends, not 911.",
                    fontSize = 11.sp, color = Secondary,
                )
            }
        },
        confirmButton = { TextButton(onClick = close) { Text("Done") } },
    )
}

/** An urgent message: hold to send, the bar fills as you hold. */
@Composable
private fun HoldToSend(q: QuickMessage, action: () -> Unit) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val red = Color(q.tint.argb)
    BoxWithConstraints(
        Modifier.fillMaxWidth().height(48.dp).clip(RoundedCornerShape(24.dp)).border(3.dp, red, RoundedCornerShape(24.dp))
            .pointerInput(q.id) {
                detectTapGestures(onPress = {
                    val job = scope.launch {
                        progress.animateTo(1f, tween(HOLD_MS, easing = LinearEasing))
                        action()
                    }
                    tryAwaitRelease()
                    job.cancel()
                    scope.launch { progress.animateTo(0f, tween(200)) }
                })
            },
    ) {
        Box(Modifier.fillMaxHeight().width(maxWidth * progress.value).background(red.copy(alpha = 0.6f)))
        Text("Hold: ${q.symbol} ${q.text}", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = Color.White,
            modifier = Modifier.align(Alignment.Center))
    }
}
