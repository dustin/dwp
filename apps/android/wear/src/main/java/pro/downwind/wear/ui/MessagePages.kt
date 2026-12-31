package pro.downwind.wear.ui

import android.annotation.SuppressLint
import android.content.Context
import android.os.VibrationEffect
import android.os.Vibrator
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import pro.downwind.wear.feed.QuickMessage
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.Nearby
import pro.downwind.wear.record.Recorder
import java.util.Calendar

// Quick messages you can send on the water (#202, ported from the Apple
// Watch, f11881f; mockup water-messages/mockup-v2.png). The crown or bezel
// moves one stack of run pages: Need help at the top, then one message per
// page, the run pages, Who's out under the radar. While recording the app
// locks its own screen (RunView): taps do nothing, the crown still works.
// Sending:
// - A spare stem button, where the watch has one: puts away a full-screen
//   message that is up (#250); otherwise sends the message on
//   screen with 5 s Undo (press again to undo); on Need help the first
//   press arms it and a second within 4 s sends.
// - Unlocked: a big Send button (Need help: hold 3 s).
// - Need help on any watch: hold the crown still on it 3 s, then turn up
//   steadily; the screen turns red and says it's sending while the ring
//   fills. Turning back or stopping 2 s resets (Dustin 2026-12-25).

/** What the stem button does now, and the message waiting out its Undo. */
@SuppressLint("StaticFieldLeak") // the application context only
object RunMessages {
    sealed interface Showing {
        data object Other : Showing
        data class Message(val q: QuickMessage) : Showing
        data class Help(val q: QuickMessage) : Showing
    }

    data class Queued(val q: QuickMessage, val at: Long)

    /** Sent after Need help, it ends the call: the map stops showing it and everyone who got the alert hears it's over. */
    val CANCEL_HELP = QuickMessage("cancel-help", "Need help cancelled")

    const val UNDO_MS = 5_000L
    const val CONFIRM_MS = 4_000L

    private var ctx: Context? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var wait: Job? = null

    private val queuedState = MutableStateFlow<Queued?>(null)
    /** A normal message waiting out its Undo. */
    val queued: StateFlow<Queued?> = queuedState.asStateFlow()
    private val armedState = MutableStateFlow<Long?>(null)
    /** Need help's first press (epoch ms), waiting for the second. */
    val armedAt: StateFlow<Long?> = armedState.asStateFlow()

    /** The page on screen during a run, as RunView last said. */
    @Volatile var showing: Showing = Showing.Other
        set(v) {
            if (v != field) armedState.value = null
            field = v
        }

    fun init(context: Context) {
        ctx = context.applicationContext
    }

    /** A stem button during a run: a message page sends, any other page drops a pin (#193). */
    fun press(): Boolean {
        if (queuedState.value != null) {
            cancel() // a second press while it waits is Undo
            return true
        }
        // A full-screen message is over the pages: the press puts it away, like a tap or the crown, rather than
        // sending or pinning from a page the rider can't see (#250, as on the Apple Watch).
        // The land ask is over them: the press does nothing, so it can't send, pin or arm Need help from a page the
        // rider can't see (#259). The ask's own buttons answer it.
        if (Recorder.ui.value.landAsk != null) return true
        val hint = Nearby.hint(System.currentTimeMillis() / 1000.0)
        if (hint != null && hint.full) {
            Nearby.dismissHint(hint.hint.id)
            buzz(longArrayOf(0, 15))
            return true
        }
        when (val s = showing) {
            is Showing.Message -> queue(s.q)
            is Showing.Help -> {
                val a = armedState.value
                val now = System.currentTimeMillis()
                if (a != null && now - a <= CONFIRM_MS) {
                    armedState.value = null
                    sendNow(s.q)
                } else {
                    armedState.value = now
                    buzz(longArrayOf(0, 80, 80, 80))
                    scope.launch {
                        delay(CONFIRM_MS)
                        if (armedState.value == now) armedState.value = null
                    }
                }
            }
            Showing.Other -> Recorder.dropPin() // a pin, like the Apple Watch's Action button (#193)
        }
        return true
    }

    fun queue(q: QuickMessage) {
        if (queuedState.value != null) return
        queuedState.value = Queued(q, System.currentTimeMillis())
        buzz(longArrayOf(0, 30))
        wait = scope.launch {
            delay(UNDO_MS)
            queuedState.value = null
            sendNow(q)
        }
    }

    fun cancel() {
        wait?.cancel()
        wait = null
        if (queuedState.value != null) buzz(longArrayOf(0, 20, 60, 20))
        queuedState.value = null
    }

    /** Need help, or a message whose Undo ran out. */
    fun sendNow(q: QuickMessage) {
        LiveSender.say(q)
        buzz(if (q.urgent) longArrayOf(0, 300, 100, 300) else longArrayOf(0, 60, 60, 120))
    }

    fun buzz(pattern: LongArray) {
        val v = ctx?.getSystemService(Vibrator::class.java) ?: return
        runCatching { v.vibrate(VibrationEffect.createWaveform(pattern, -1)) }
    }

    /** Where a message stands (null: the last one, for the run screen's top line). */
    fun status(q: QuickMessage?, live: LiveSender.State, nowS: Double): Pair<String, Color>? {
        val text = q?.let { QuickMessage.clean(it.text) }
        live.pending.lastOrNull { text == null || it.text == text }?.let { p ->
            return (if (q == null) "💬 ${p.text}: waiting for signal ⏳" else "⏳ Waiting for signal") to Color(0xFFF5C542)
        }
        val s = live.lastSaid ?: return null
        if (text != null && s.text != text) return null
        if (nowS - s.t >= (if (q == null) 120 else 900)) return null
        val c = Calendar.getInstance().apply { timeInMillis = (s.t * 1000).toLong() }
        val hm = "%02d:%02d".format(c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE))
        return (if (q == null) "💬 Sent $hm ✓" else "✓ Sent $hm") to Color(0xFF5FD38A)
    }
}

private val HelpRed = Color(0xFFFF5B5B)
private val Hint = Color(0xFF9FD3FF)
private val ButtonHint = Color(0xFFFFB27A)
private val Muted = Color(0xFF9AA3AD)

/** One normal message: crown to it, then the stem button or (unlocked) Send. */
@Composable
fun MessagePage(q: QuickMessage, index: Int, count: Int, locked: Boolean, stem: Boolean, nowS: Double) {
    val live by LiveSender.ui.collectAsState()
    val queued by RunMessages.queued.collectAsState()
    Column(
        Modifier.fillMaxSize().padding(horizontal = 26.dp, vertical = 28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text("Message $index/$count", fontSize = 10.sp, color = Muted)
        // in its own look, as crew-mates will see it
        val ink = if (q.tint.darkText) Color.Black else Color.White
        Row(
            Modifier.fillMaxWidth().background(Color(q.tint.argb), RoundedCornerShape(12.dp)).padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(q.symbol, fontSize = 19.sp)
            Text(q.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, color = ink, maxLines = 3)
        }
        val w = queued
        if (w != null && w.q.id == q.id) {
            Spacer(Modifier.weight(1f))
            val gone = ((nowS * 1000 - w.at) / RunMessages.UNDO_MS).coerceIn(0.0, 1.0)
            val left = ((RunMessages.UNDO_MS - (nowS * 1000 - w.at)) / 1000).coerceAtLeast(0.0).let { Math.ceil(it).toInt() }
            Ring(1 - gone, Color(0xFFFF7A1A), "$left")
            if (locked) Text(if (stem) "Press the button again to undo" else "Sending", fontSize = 10.sp, color = Hint, textAlign = TextAlign.Center)
            else Pill("Undo", Color(0xFFFF7A1A)) { RunMessages.cancel() }
        } else {
            RunMessages.status(q, live, nowS)?.let { (s, c) -> Text(s, fontSize = 11.sp, color = c) }
            Spacer(Modifier.weight(1f))
            when {
                !locked -> Pill("Send", Color(q.tint.argb), if (q.tint.darkText) Color.Black else Color.White) { RunMessages.queue(q) }
                stem -> Text("Button to send", fontSize = 11.sp, color = ButtonHint)
                else -> Text("Hold the screen 2 s to unlock, then tap Send", fontSize = 10.sp, color = Muted, textAlign = TextAlign.Center)
            }
        }
    }
}

/** The top page: Need help. Two button presses, or pause then keep turning up, or unlocked, hold 3 s. */
@Composable
fun HelpPage(q: QuickMessage, locked: Boolean, stem: Boolean, spin: Float, ready: Boolean, nowS: Double) {
    val live by LiveSender.ui.collectAsState()
    val armed by RunMessages.armedAt.collectAsState()
    Column(
        Modifier.fillMaxSize().background(Color(0xFF3A0B0B)).padding(horizontal = 24.dp, vertical = 28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text("🆘 ${q.text}", fontSize = 19.sp, fontWeight = FontWeight.Bold, color = HelpRed, textAlign = TextAlign.Center, maxLines = 2)
        val st = RunMessages.status(q, live, nowS)
        if (st != null) Text(st.first, fontSize = 11.sp, color = st.second)
        else Text("Alerts every rider with the app", fontSize = 10.sp, color = Muted)
        Spacer(Modifier.weight(1f))
        val a = armed
        when {
            a != null && nowS * 1000 - a <= RunMessages.CONFIRM_MS -> {
                Ring(1.0, HelpRed, "Again")
                Text("Press the button again", fontSize = 10.sp, color = ButtonHint)
            }
            // sent: take it back for everyone at once (ends the alert on maps, tells who got it)
            !locked && (live.lastSaid?.urgent == true || live.pending.lastOrNull()?.urgent == true) ->
                Pill("Cancel Need help", Color(0xFF555555)) { RunMessages.sendNow(RunMessages.CANCEL_HELP) }
            !locked -> HoldToSend(q)
            else -> {
                if (stem) Text("Button twice to send", fontSize = 10.sp, color = ButtonHint)
                Text(
                    if (ready) "Ready: turn the crown up steadily to send" else "Hold the crown still 3 s, then turn it up",
                    fontSize = 10.sp, color = if (ready) Color(0xFFFFD60A) else Hint, textAlign = TextAlign.Center,
                )
            }
        }
    }
    // Turning up past Need help (Dustin 2026-12-25): unmistakable that it's about to alert everyone.
    if (spin > 0f) {
        Column(
            Modifier.fillMaxSize().background(Color.Red.copy(alpha = 0.55f + 0.45f * spin)).padding(horizontal = 22.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
        ) {
            Text("SENDING NEED HELP", fontSize = 15.sp, fontWeight = FontWeight.Black, color = Color.White, textAlign = TextAlign.Center)
            Ring(spin.toDouble(), Color.White, "${(spin * 100).toInt()}%")
            Text("Keep turning up to alert everyone", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color.White, textAlign = TextAlign.Center)
            Text("Stop or turn back to cancel", fontSize = 10.sp, color = Color.White.copy(alpha = 0.85f), textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Ring(fill: Double, color: Color, label: String) {
    Box(Modifier.size(52.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            drawArc(color.copy(alpha = 0.25f), 0f, 360f, false, style = Stroke(6.dp.toPx()))
            drawArc(color, -90f, (360 * fill).toFloat(), false, style = Stroke(6.dp.toPx(), cap = StrokeCap.Round))
        }
        Text(label, fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.White)
    }
}

@Composable
private fun Pill(label: String, color: Color, ink: Color = Color.White, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth().height(40.dp).background(color, RoundedCornerShape(20.dp)).clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { Text(label, fontSize = 16.sp, fontWeight = FontWeight.Bold, color = ink) }
}

/** Need help unlocked: hold 3 s (as the Apple Watch). */
@Composable
private fun HoldToSend(q: QuickMessage) {
    Row(
        Modifier.fillMaxWidth().height(40.dp).background(HelpRed.copy(alpha = 0.6f), RoundedCornerShape(20.dp))
            .pointerInput(q.id) {
                detectTapGestures(onPress = {
                    kotlinx.coroutines.coroutineScope {
                        val job = launch {
                            delay(3_000)
                            RunMessages.sendNow(q)
                        }
                        tryAwaitRelease() // let go early and nothing is sent
                        job.cancel()
                    }
                })
            },
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) { Text("Hold 3 s: ${q.text}", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.White) }
}
