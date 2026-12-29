package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Escort
import pro.downwind.wear.feed.EscortHint
import pro.downwind.wear.feed.Live
import pro.downwind.wear.feed.LiveBody
import pro.downwind.wear.feed.LiveFeed
import pro.downwind.wear.feed.LiveMessage
import pro.downwind.wear.feed.QuickMessage
import pro.downwind.wear.feed.liveJson
import pro.downwind.wear.feed.recJson

/**
 * Live position for followers: every 10 s while a run records, the points
 * since the server's `last` go to POST /app/live (live/app_live.py), signed
 * like run events. Anything that doesn't get through stays in the journal
 * and goes with the next batch, oldest first, so the trail fills in. The
 * last batch says `ended`. Nothing on screen waits on it. Shared by the
 * watch and the phone app. While its watch records with Live on, the phone
 * sends its points into the watch's session as a filler (dwp #149): the
 * server keeps them only where the watch has nothing, so followers see one
 * rider, from the phone when the watch loses its connection. Mirrors
 * apps/apple/Shared/LiveSender.swift.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object LiveSender {
    val API = AppApi.app("live")
    const val TIMEOUT_MS = 8_000

    data class State(
        /** When a batch last got through (epoch seconds). */
        val sentAt: Double? = null,
        /** Why live is off for this run (the server refused it). */
        val refused: String? = null,
        /** Why the last try didn't get through (it keeps trying). */
        val failing: String? = null,
        /** Quick messages not yet acknowledged, oldest first (#202). */
        val pending: List<LiveMessage> = emptyList(),
        /** The last quick message the server took this run. */
        val lastSaid: LiveMessage? = null,
        /** This run's messages of the last 10 min, with whose devices have them and who acknowledged them (the reply's `sent`, unified messages). */
        val sent: List<EscortHint> = emptyList(),
    )

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()

    private var last = 0L
    /** Pins the server has (dwp #194): a new one is worth a batch with no new points. */
    private var pinsTold = 0
    private var limit = Live.MAX_POINTS
    /** After a 400 (dwp-api couldn't read a batch), the next try waits till then (epoch ms): live sharing stays on, just not every tick (dwp #227). */
    private var holdUntil = 0L
    private const val HOLD_AFTER_REFUSAL_MS = 120_000L
    private var session: String? = null
    private var fillSession: String? = null
    private var fillLast = 0L
    private var loop: Job? = null
    private val sending = Mutex()

    fun init(context: Context) {
        ctx = context.applicationContext
        Nearby.init(context)
    }

    /** A run started (or came back after a crash: the server's `last` says where to pick up). */
    @Synchronized
    fun begin(id: String) {
        if (id != session) {
            session = id
            last = 0
            pinsTold = 0
            limit = Live.MAX_POINTS
            holdUntil = 0L
            state.value = State(pending = loadPending(id))
            lastSent = state.value.pending.lastOrNull()
            Nearby.begin()
        }
        loop?.cancel()
        loop = scope.launch {
            while (isActive) {
                send(ended = false)
                delay(10_000)
            }
        }
    }

    /** Something about the run changed (its destination): tell followers now. */
    fun nudge() {
        if (session == null) return
        scope.launch { send(ended = false) }
    }

    /**
     * The run stopped: send what's left with `ended` now (followers see the
     * run end at once), then retry for a while if that didn't get through.
     * The upload carries the whole track anyway.
     */
    suspend fun finish() {
        synchronized(this) {
            loop?.cancel()
            loop = null
        }
        Nearby.end()
        if (send(ended = true)) return
        synchronized(this) {
            loop = scope.launch {
                for (i in 0 until 40) {
                    delay(if (i == 0) 3_000 else 30_000)
                    if (send(ended = true)) return@launch
                }
            }
        }
    }

    /** The same message again this soon after it is the same message. */
    private const val SAME_AGAIN_AFTER_S = 120.0

    /** The last message this run sent. */
    private var lastSent: LiveMessage? = null

    /**
     * Send a quick message from the run now, and with every batch until the
     * server has it (#202). Turns Live on: followers can't read a message
     * from a run they can't see. false: no run recording.
     */
    fun say(q: QuickMessage): Boolean {
        val h = Recorder.ui.value.header ?: return false
        if (!h.live) Recorder.setLive(true)
        if (session != h.session) begin(h.session)
        val text = QuickMessage.clean(q.text)
        if (text.isEmpty()) return false
        val t = Math.round(System.currentTimeMillis() / 1000.0).toDouble()
        // The same message again this soon is the same message: a second spin
        // or hold must not alert everyone again (2026-12-25: a loop sent Need
        // help 30 times).
        val prior = lastSent
        if (prior != null && prior.text == text && prior.urgent == q.urgent && t - prior.t < SAME_AGAIN_AFTER_S) return true
        val m = q.live(t)
        lastSent = m
        // pinned on the run where it was sent, as on the Apple Watch
        Recorder.pinMessage("${q.symbol} Sent: $text", t)
        state.update { it.copy(pending = it.pending + m, refused = null) } // a message is worth another try
        savePending()
        scope.launch { send(ended = false) }
        return true
    }

    private val MESSAGES = ListSerializer(LiveMessage.serializer())
    private val prefs by lazy { ctx.getSharedPreferences("live-messages", Context.MODE_PRIVATE) }

    /** Kept until acknowledged, across a restart of the app, for this run only. */
    private fun savePending() {
        val id = session ?: return
        prefs.edit().putString("session", id).putString("pending", recJson.encodeToString(MESSAGES, state.value.pending)).apply()
    }

    private fun loadPending(id: String): List<LiveMessage> {
        if (prefs.getString("session", null) != id) return emptyList()
        return prefs.getString("pending", null)?.let { runCatching { recJson.decodeFromString(MESSAGES, it) }.getOrNull() } ?: emptyList()
    }

    @Serializable
    private data class Reply(
        val last: Double? = null,
        val near: LiveFeed? = null,
        val messages: List<String>? = null,
        /** What crew-mates sent this rider (unified messages). */
        val crew: List<Escort>? = null,
        /** This run's own messages, with receipts. */
        val sent: List<EscortHint>? = null,
        /** Messages it can't take (dwp #227), not to send again. */
        @Suppress("PropertyName") val left_out: List<LeftOut>? = null,
    )

    @Serializable
    private data class LeftOut(val id: String)

    @Serializable
    private data class Problem(val error: String? = null)

    /** true: nothing more to send. */
    private suspend fun send(ended: Boolean): Boolean {
        if (!ended && System.currentTimeMillis() < holdUntil) return false
        if (!sending.tryLock()) return false
        try {
            while (true) {
                if (state.value.refused != null) return true
                // The paired watch sends this run's live track: one track per rider, filled from here.
                if (Recorder.config.liveElsewhere()) {
                    if (!ended) return fill()
                    if (last == 0L) return true
                }
                val (h, points, liveAlive, pins) = Recorder.live(last, limit) ?: return true
                if (h.session != session || !h.live) return true
                val more = points.size == limit
                // No new fix for a while (GPS out): say we're still recording (#83).
                val alive = if (ended) null else liveAlive
                val acks = Nearby.acks.take(20) // dwp-api's cap per batch
                val got = Nearby.got.take(20)
                val said = state.value.pending.take(20) // dwp-api's cap per batch
                if (points.isEmpty() && said.isEmpty() && alive == null && acks.isEmpty() && got.isEmpty() && pins.size == pinsTold && !ended) return true
                val signer = Runs.get(ctx).signer() ?: return false // no key yet: later
                val near = if (ended) null else Nearby.ask
                val body = liveJson.encodeToString(LiveBody.serializer(), Live.body(signer.publicKey, h, points, ended && !more, near, alive, Recorder.ui.value.route, acks, got, RunPrefs.mapEmoji.value, said, pins).let { if (TestMode.on) it.copy(test = true) else it })
                    .toByteArray()
                val r = Net.post(API, body, signer.sign(body), TIMEOUT_MS)
                if (r == null) {
                    state.update { it.copy(failing = "no connection") }
                    if (near != null) Nearby.missed()
                    return false
                }
                state.update { it.copy(failing = if (r.status == 200) null else "HTTP ${r.status}") }
                when (r.status) {
                    200 -> {
                        val reply = runCatching { recJson.decodeFromString(Reply.serializer(), r.body) }.getOrNull()
                        if (acks.isNotEmpty() || got.isNotEmpty()) Nearby.told(acks + got)
                        // what crew-mates sent this rider, riders and escorts alike
                        Nearby.took(reply?.crew ?: emptyList())
                        if (reply != null) state.update { it.copy(sent = reply.sent ?: emptyList()) }
                        // the ids it has; an older server without the list took them all
                        // what it has, and what it can't take (no words): neither is sent again
                        val took = (reply?.messages?.toSet() ?: said.map { it.id }.toSet()) +
                            (reply?.left_out ?: emptyList()).map { it.id }
                        if (took.isNotEmpty()) {
                            state.update { st ->
                                st.copy(lastSaid = said.lastOrNull { it.id in took } ?: st.lastSaid, pending = st.pending.filter { it.id !in took })
                            }
                            savePending()
                        }
                        pinsTold = pins.size
                        val got = reply?.last
                        last = maxOf(last, got?.toLong() ?: points.lastOrNull()?.t ?: last)
                        if (near != null) reply?.near?.let { Nearby.took(it) } ?: Nearby.missed()
                        state.update { it.copy(sentAt = System.currentTimeMillis() / 1000.0) }
                        if (!more) return true
                    }
                    413 -> limit = maxOf(60, limit / 2) // smaller batches
                    // not linked, banned, the session ended or taken: stop sharing this run
                    401, 403 -> {
                        val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                        state.update { it.copy(refused = why ?: "refused (${r.status})") }
                        return true
                    }
                    // dwp-api couldn't read the batch (an app and server that disagree):
                    // no reason to leave the map; try again in a while (dwp #227)
                    400 -> {
                        val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                        state.update { it.copy(failing = "HTTP 400: ${why ?: "refused"}") }
                        holdUntil = System.currentTimeMillis() + HOLD_AFTER_REFUSAL_MS
                        return false
                    }
                    else -> return false // 429, 5xx: next tick
                }
            }
        } finally {
            sending.unlock()
        }
    }

    /**
     * This run's points into the watch's live session (dwp #149), after the
     * server's `last` for it: the server drops those the watch has covered.
     * Nothing to tell on screen: the watch is the live one. true: nothing
     * more to send; false: try again next tick (that includes the watch's
     * session not being there yet).
     */
    private suspend fun fill(): Boolean {
        val watch = Recorder.config.liveSession() ?: return true
        if (watch != fillSession) {
            fillSession = watch
            fillLast = 0
        }
        while (true) {
            val (h, points, _) = Recorder.live(fillLast, limit) ?: return true
            if (h.session != session || !h.live || points.isEmpty()) return true
            val more = points.size == limit
            val signer = Runs.get(ctx).signer() ?: return false
            val body = liveJson.encodeToString(LiveBody.serializer(), Live.fill(signer.publicKey, watch, h, points).let { if (TestMode.on) it.copy(test = true) else it }).toByteArray()
            val r = Net.post(API, body, signer.sign(body), TIMEOUT_MS) ?: return false
            when (r.status) {
                200 -> {
                    val got = runCatching { recJson.decodeFromString(Reply.serializer(), r.body) }.getOrNull()?.last
                    fillLast = maxOf(fillLast, got?.toLong() ?: 0L, points.last().t)
                    if (!more) return true
                }
                413 -> limit = maxOf(60, limit / 2)
                else -> return false
            }
        }
    }
}
