package pro.downwind.phone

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
import pro.downwind.wear.feed.EscortHint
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
 * Hints (#164): one tap sends guidance to one rider or all it's with
 * (EscortHint), right away; Hazard and Head here are placed with a tap on
 * the map first. Riders who trust this escort see them.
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
        /** Hazard or Head here, waiting for a tap on the map to place it. */
        val placing: EscortHint.Kind? = null,
        /** Who the next hint is for: null, all it's with. */
        val hintTo: String? = null,
        /** The last hint sent, and when it got through. */
        val lastHint: EscortHint? = null,
        val hintSentAt: Double? = null,
    ) {
        val on: Boolean get() = info != null
    }

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()

    private var session = ""
    private val pending = ArrayList<LivePoint>()
    private val pendingHints = ArrayList<EscortHint>()
    private var lastT = 0.0
    private var loop: Job? = null
    private var thread: HandlerThread? = null
    private val sending = Mutex()

    fun init(context: Context) {
        ctx = context.applicationContext
    }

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

    /** Hazard or Head here waits for a tap on the map; null puts it back. */
    fun place(kind: EscortHint.Kind?) {
        state.update { it.copy(placing = kind) }
    }

    /** Who the next hints are for (null: all it's with). */
    fun hintTo(rider: String?) {
        state.update { it.copy(hintTo = rider) }
    }

    /** Send a hint now (with a place for Hazard and Head here). */
    fun hint(kind: EscortHint.Kind, at: Pair<Double, Double>? = null) {
        val s = state.value
        if (!s.on) return
        val h = EscortHint.make(Math.round(now()).toDouble(), kind, listOfNotNull(s.hintTo), at)
        synchronized(pendingHints) { pendingHints += h }
        state.update { it.copy(placing = null, lastHint = h, hintSentAt = null) }
        scope.launch { send(ended = false) }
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

    private suspend fun send(ended: Boolean) {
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
                    state.update { st ->
                        st.copy(failing = null, sentAt = now(), hintSentAt = if (st.lastHint?.id in through) now() else st.hintSentAt)
                    }
                }
                r.status in listOf(400, 401, 403) -> {
                    val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                    state.update { it.copy(refused = why ?: "refused (${r.status})", info = null, since = null) }
                    stopLocal()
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
