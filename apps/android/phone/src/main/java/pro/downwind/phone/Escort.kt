package pro.downwind.phone

import kotlinx.serialization.builtins.ListSerializer
import pro.downwind.wear.feed.EscortMessage
import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.HandlerThread
import android.os.IBinder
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
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.EscortBody
import pro.downwind.wear.feed.Escort as CrewSender
import pro.downwind.wear.feed.EscortHint
import pro.downwind.wear.feed.HintReceipt
import pro.downwind.wear.feed.EscortInfo
import pro.downwind.wear.feed.Live
import pro.downwind.wear.feed.LivePoint
import pro.downwind.wear.feed.liveJson
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.Net
import pro.downwind.wear.record.Recorder
import java.util.UUID

/**
 * Escort mode (dwp #68): someone watching from a boat, a jet ski or the
 * shore shares where they are, so riders and followers see them on the
 * live map, the radar and Who's out. Started from the live map; records
 * and uploads nothing. Every 10 s the points since the last batch that got
 * through go to POST /app/live with `escort` {label (its name), for}, signed like
 * a run's. A foreground service (EscortService) keeps it going with the
 * screen off. Stops by itself after MAX_S, or when a run starts. Mirrors
 * apps/apple/Phone/Escort.swift.
 *
 * Messages (#164, #171): one tap sends a saved message (EscortMessage) to one rider or all it's with, right away;
 * one with a place is placed with a tap on the map first. The escort writes its own and keeps them here;
 * riders in its crews see them, and who acknowledged comes back in the live feed (EscortHint.seen).
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Escort {
    const val MAX_S = 4 * 3600.0
    private const val SPACING_S = 5.0

    data class State(
        /** What it's sharing as, while on. */
        val info: EscortInfo? = null,
        val since: Double? = null,
        val sentAt: Double? = null,
        /** Why the last try didn't get through (it keeps trying). */
        val failing: String? = null,
        /** The server refused it: stopped. */
        val refused: String? = null,
        val problem: String? = null,
        /** A message with a place, waiting for a tap on the map to place it. */
        val placing: EscortMessage? = null,
        /** Who the next message is for: null, all it's with. */
        val hintTo: String? = null,
        /** The messages sent this time out, newest first (#171). */
        val sent: List<EscortHint> = emptyList(),
        /** When each got through. */
        val through: Map<String, Double> = emptyMap(),
        /** A message tapped again too soon: the one already sent, to flash. */
        val echo: String? = null,
        /** What crew-mates sent this escort in the last 10 min (a rider's "Pick me up"), newest first: the reply's `crew`, as a rider's watch gets it. */
        val heard: List<Pair<String, EscortHint>> = emptyList(),
    ) {
        val on: Boolean get() = info != null
    }

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()

    /** This escort's live session (its row in the live feed has who acknowledged what). */
    var session = ""
        private set
    private val messageState = MutableStateFlow<List<EscortMessage>>(emptyList())
    /** The escort's saved messages (#171), kept on this phone. */
    val messages: StateFlow<List<EscortMessage>> = messageState.asStateFlow()
    private val prefs by lazy { ctx.getSharedPreferences("escort", Context.MODE_PRIVATE) }
    private val MESSAGES = ListSerializer(EscortMessage.serializer())
    private val pending = ArrayList<LivePoint>()
    private val pendingHints = ArrayList<EscortHint>()
    private var lastT = 0.0
    /** After a 400 (dwp-api couldn't read a batch), the next try waits till then (epoch ms): sharing stays on, just not every tick (dwp #227). */
    @Volatile private var holdUntil = 0L
    private var loop: Job? = null
    private var thread: HandlerThread? = null
    private val sending = Mutex()

    fun init(context: Context) {
        ctx = context.applicationContext
        messageState.value = prefs.getString("messages", null)
            ?.let { runCatching { recJson.decodeFromString(MESSAGES, it) }.getOrNull() } ?: EscortMessage.starting
    }

    fun setMessages(list: List<EscortMessage>) {
        messageState.value = list
        prefs.edit().putString("messages", recJson.encodeToString(MESSAGES, list)).apply()
    }

    fun saveMessage(m: EscortMessage) {
        val l = messageState.value
        setMessages(if (l.any { it.id == m.id }) l.map { if (it.id == m.id) m else it } else l + m)
    }

    /** The docked bar's: the most sent, then the list's order. */
    fun top(n: Int): List<EscortMessage> {
        val l = messageState.value
        return l.withIndex().sortedWith(compareByDescending<IndexedValue<EscortMessage>> { prefs.getInt("uses-" + it.value.id, 0) }.thenBy { it.index })
            .take(n).map { it.value }
    }

    /** Who a message went to: those named, else everyone it's with. */
    fun targets(h: EscortHint): List<String> = h.to?.takeIf { it.isNotEmpty() } ?: state.value.info?.riders ?: emptyList()

    private fun granted(p: String) = ctx.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    @Synchronized
    fun start(info: EscortInfo) {
        stopLocal()
        session = UUID.randomUUID().toString()
        synchronized(pending) { pending.clear() }
        synchronized(pendingHints) { pendingHints.clear() }
        lastT = 0.0
        state.value = State(info = info, since = now())
        if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
            state.update { it.copy(problem = "Allow location for Downwind Pro") }
        }
        runCatching { ctx.startForegroundService(Intent(ctx, EscortService::class.java)) }
        listen()
        loop = scope.launch {
            while (isActive) {
                // Over the time limit, or riding now (one live position per phone).
                if (now() - (state.value.since ?: now()) > MAX_S || Recorder.ui.value.phase == Recorder.Phase.RUNNING) {
                    stop()
                    return@launch
                }
                send(ended = false)
                delay(10_000)
            }
        }
    }

    /** Changed who they're with or the label: goes with the next batch. */
    fun update(info: EscortInfo) {
        if (state.value.on) state.update { it.copy(info = info) }
    }


    /** Who the next hints are for (null: all it's with). */
    fun hintTo(rider: String?) {
        state.update { it.copy(hintTo = rider) }
    }

    /**
     * Send a message now; one with a place waits for a tap on the map (again: put back). The same message again within
     * [EscortHint.REPEAT_WINDOW] isn't sent: the one already sent flashes. true: sent.
     */
    fun send(m: EscortMessage, at: Pair<Double, Double>? = null): Boolean {
        val s = state.value
        if (!s.on) return false
        if (m.place && at == null) {
            state.update { it.copy(placing = if (it.placing?.id == m.id) null else m) }
            return false
        }
        val h = m.hint(Math.round(now()).toDouble(), listOfNotNull(s.hintTo), at)
        val prior = s.sent.firstOrNull { h.repeats(it) }
        if (prior != null) {
            state.update { it.copy(placing = null, echo = prior.id) }
            scope.launch {
                kotlinx.coroutines.delay(2000)
                state.update { if (it.echo == prior.id) it.copy(echo = null) else it }
            }
            return false
        }
        synchronized(pendingHints) { pendingHints += h }
        prefs.edit().putInt("uses-" + m.id, prefs.getInt("uses-" + m.id, 0) + 1).apply()
        state.update { it.copy(placing = null, sent = (listOf(h) + it.sent).take(30)) }
        scope.launch { send(ended = false) }
        return true
    }

    /** The last time this message went to whoever it'd go to now, within [within] seconds: its chip shows how it's doing. */
    fun recent(m: EscortMessage, within: Double = 120.0): EscortHint? {
        val s = state.value
        val t = now()
        val probe = m.hint(t, listOfNotNull(s.hintTo))
        val to = (probe.to ?: emptyList()).map { it.lowercase() }.toSet()
        return s.sent.firstOrNull {
            t - it.t < within && it.title == probe.title && it.symbol == probe.symbol && it.kind == probe.kind &&
                (it.to ?: emptyList()).map { r -> r.lowercase() }.toSet() == to
        }
    }

    /** How a sent message is doing with each rider: from this escort's row in the live feed (who picked it up, who acknowledged it). */
    fun receipts(h: EscortHint, mine: pro.downwind.wear.feed.Escort?): List<HintReceipt> {
        val l = mine?.hints?.firstOrNull { it.id == h.id }
        return h.copy(got = l?.got, seen = l?.seen).receipts(targets(h), h.id in state.value.through)
    }

    /** Stop sharing: the last batch says so, and the escort leaves the map. */
    fun stop() {
        if (!state.value.on) return
        scope.launch {
            send(ended = true)
            stopLocal()
            state.update { it.copy(info = null, since = null) }
        }
    }

    @Synchronized
    private fun stopLocal() {
        loop?.cancel()
        loop = null
        runCatching { ctx.getSystemService(LocationManager::class.java)?.removeUpdates(listener) }
        thread?.quitSafely()
        thread = null
        runCatching { ctx.stopService(Intent(ctx, EscortService::class.java)) }
    }

    private fun now() = System.currentTimeMillis() / 1000.0

    @SuppressLint("MissingPermission") // checked just before
    private fun listen() {
        val lm = ctx.getSystemService(LocationManager::class.java) ?: return
        if (!granted(Manifest.permission.ACCESS_FINE_LOCATION) || !lm.allProviders.contains(LocationManager.GPS_PROVIDER)) return
        val t = HandlerThread("escort").also { it.start() }
        thread = t
        runCatching { lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 2_000L, 0f, listener, t.looper) }
            .onFailure { e -> state.update { it.copy(problem = "GPS: ${e.message}") } }
    }

    private val listener = LocationListener { l: Location ->
        if (!l.hasAccuracy() || l.accuracy > 100) return@LocationListener
        val t = Math.round(l.time / 1000.0).toDouble()
        if (t - lastT < SPACING_S) return@LocationListener
        lastT = t
        synchronized(pending) {
            pending += LivePoint(t.toLong(), l.latitude, l.longitude, if (l.hasSpeed()) l.speed.toDouble() else null, null)
            if (pending.size > Live.MAX_POINTS) pending.subList(0, pending.size - Live.MAX_POINTS).clear()
        }
    }

    @Serializable
    private data class Problem(val error: String? = null)

    @Serializable
    private data class Reply(val crew: List<CrewSender>? = null)

    private suspend fun send(ended: Boolean) {
        if (!ended && System.currentTimeMillis() < holdUntil) return
        if (!sending.tryLock()) return
        try {
            val s = state.value
            val info = s.info ?: return
            val since = s.since ?: return
            if (s.refused != null) return
            val points = synchronized(pending) { pending.toList() }
            val hints = synchronized(pendingHints) { pendingHints.toList() }
            if (points.isEmpty() && hints.isEmpty() && !ended) return
            val signer = Runs.get(ctx).signer() ?: return
            val body = liveJson.encodeToString(
                EscortBody.serializer(),
                EscortBody(signer.publicKey, session, Live.iso(since), points, if (ended) true else null, info, hints.ifEmpty { null }),
            ).toByteArray()
            val r = Net.post(LiveSender.API, body, signer.sign(body), LiveSender.TIMEOUT_MS)
            when {
                r == null -> state.update { it.copy(failing = "no connection") }
                r.status == 200 -> {
                    val sent = points.map { it.t }.toSet()
                    synchronized(pending) { pending.removeAll { it.t in sent } }
                    val through = hints.map { it.id }.toSet()
                    synchronized(pendingHints) { pendingHints.removeAll { it.id in through } }
                    val crew = runCatching { recJson.decodeFromString(Reply.serializer(), r.body).crew }.getOrNull() ?: emptyList()
                    val heard = crew.flatMap { c -> c.hints.filter { it.showable }.map { c.title to it } }.sortedByDescending { it.second.t }
                    state.update { st ->
                        st.copy(failing = null, sentAt = now(), through = st.through + through.associateWith { now() }, heard = heard)
                    }
                }
                // not linked, banned, the session ended: stop sharing
                r.status == 401 || r.status == 403 -> {
                    val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                    state.update { it.copy(refused = why ?: "refused (${r.status})", info = null, since = null) }
                    stopLocal()
                }
                // dwp-api couldn't read the batch (an app and server that disagree):
                // no reason to leave the map; try again in a while (dwp #227)
                r.status == 400 -> {
                    val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                    state.update { it.copy(failing = "HTTP 400: ${why ?: "refused"}") }
                    holdUntil = System.currentTimeMillis() + 120_000L
                }
                else -> state.update { it.copy(failing = "HTTP ${r.status}") }
            }
        } finally {
            sending.unlock()
        }
    }

    internal fun notification(): Notification {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm?.createNotificationChannel(NotificationChannel("escort", "Sharing as an escort", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(
            ctx, 1, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(ctx, "escort")
            .setSmallIcon(R.drawable.ic_wind)
            .setContentTitle("Sharing your position as an escort")
            .setContentText("Riders and followers can see where you are")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }
}

/** Keeps escort mode going with the screen off: the ongoing notification and nothing else. */
class EscortService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val ok = runCatching { startForeground(2, Escort.notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION) }.isSuccess
        if (!ok || !Escort.ui.value.on) {
            stopSelf()
            return START_NOT_STICKY
        }
        return START_NOT_STICKY
    }
}
