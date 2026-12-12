package pro.downwind.phone

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.app.NotificationManagerCompat
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.Wearable
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Asks
import pro.downwind.wear.Runs
import pro.downwind.wear.record.Net

/**
 * Live run notifications (dwp #41, #48), as on iPhone (apps/apple/Shared/LiveAlerts.swift):
 * when someone starts or finishes a live run, dwp-api (live/app_push.py)
 * sends an FCM message to the devices that asked. The settings are the
 * You page's "Notify me"; they go to POST /app/push signed with this
 * phone's key, in the background and retried, only when they (or the
 * token) change. Notification permission is asked only when a switch is
 * turned on. A tapped alert opens the live map on that rider.
 *
 * The watch: a Wear OS watch with Downwind Pro that said it can show
 * alerts (Pairing's /dwp/watch "alerts") gets each one as a Data Layer
 * message (ALERT) and shows it itself, so a tap there opens Out now; the
 * phone's copy is then kept off the watch (local only), so it buzzes once.
 * With no such watch in reach, Android bridges the phone's alert as usual.
 * A Wear watch that registered its own FCM token (#76: "push" in its item)
 * hears "nearly there" alerts itself, for asks it shares with this phone.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object LiveAlerts {
    private val API = AppApi.app("push")
    private const val RIDERS = "https://d2qwe1xndvncw9.cloudfront.net/runs/riders.csv"
    const val CHANNEL = "live"
    const val EXTRA_RIDER = "liveRider"
    /** Phone → watch: one alert to show (the message's data, as JSON). */
    const val ALERT = "/dwp/alert"
    private const val TIMEOUT = 10_000

    @Serializable
    data class Prefs(
        val started: Boolean = false,
        val ended: Boolean = false,
        val everyone: Boolean = true,
        val riders: List<String> = emptyList(),
        /** Replays (dwp-live-replay) notify too: off unless asked for. */
        val replays: Boolean = false,
        /** Unknown riders (devices not linked, live under a made-up name) notify too: off unless asked for. */
        val guests: Boolean = false,
        /** Riders saying they're going to a run (and moving or taking it back). */
        val going: Boolean = false,
    ) {
        /** A switch is on. ("Nearly there" asks are the group's: Asks.) */
        val on: Boolean get() = started || ended || going
        /** Following riders (the Riders choice applies; asks name their own rider). */
        val follows: Boolean get() = started || ended || going
    }

    /** Something to register for: a switch, or the group's asks. */
    private fun wanted(p: Prefs) = p.on || Asks.any

    /** What dwp-api last took: resend only when it changes. The asks go as changes (Asks). */
    @Serializable
    private data class Sent(val prefs: Prefs, val token: String?)

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sending = Mutex()
    private var retry: Job? = null
    /** Ask dwp-api for the group's asks even if nothing changed here. */
    @Volatile private var fetch = false

    private val prefsState = MutableStateFlow(Prefs())
    val prefs: StateFlow<Prefs> = prefsState.asStateFlow()

    /** Notifications are turned off for the app. */
    private val deniedState = MutableStateFlow(false)
    val denied: StateFlow<Boolean> = deniedState.asStateFlow()

    /** Riders to pick from (runs/riders.csv), cached. */
    private val ridersState = MutableStateFlow<List<String>>(emptyList())
    val riders: StateFlow<List<String>> = ridersState.asStateFlow()

    private val store get() = ctx.getSharedPreferences("liveAlerts", Context.MODE_PRIVATE)

    /** At app start: reads a few small prefs, nothing else. */
    fun init(context: Context) {
        ctx = context.applicationContext
        val s = store
        prefsState.value = s.getString("prefs", null)?.let { runCatching { json.decodeFromString(Prefs.serializer(), it) }.getOrNull() } ?: Prefs()
        ridersState.value = s.getString("riders", null)?.split(",")?.filter { it.isNotEmpty() } ?: emptyList()
        Asks.init(ctx)
        Asks.onChange = { refresh() }
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Live runs", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When someone starts or finishes a live run"
            },
        )
    }

    private var token: String?
        get() = store.getString("token", null)
        set(v) {
            store.edit().putString("token", v).apply()
        }

    private var sent: Sent?
        get() = store.getString("sent", null)?.let { runCatching { json.decodeFromString(Sent.serializer(), it) }.getOrNull() }
        set(v) {
            store.edit().putString("sent", v?.let { json.encodeToString(Sent.serializer(), it) }).apply()
        }

    fun update(f: (Prefs) -> Prefs) {
        val p = f(prefsState.value)
        if (p == prefsState.value) return
        prefsState.value = p
        store.edit().putString("prefs", json.encodeToString(Prefs.serializer(), p)).apply()
        Pairing.sendToWatch(ctx) // the watch asks to show alerts once they're on
        refresh()
    }

    /** The app came to the screen, or a switch changed: fetch the token if wanted, then tell dwp-api if anything changed. */
    fun refresh() {
        Asks.prune() // yesterday's are done
        deniedState.value = !NotificationManagerCompat.from(ctx).areNotificationsEnabled()
        val p = prefsState.value
        if (sent?.token != null || Asks.any) fetch = true // asks the watch made since
        if (!wanted(p) && sent?.token == null && Asks.changes().isEmpty()) return
        scope.launch {
            if (wanted(p)) {
                runCatching { withTimeoutOrNull(TIMEOUT.toLong()) { FirebaseMessaging.getInstance().token.await() } }
                    .getOrNull()?.let { if (it != token) token = it }
            }
            flush()
        }
    }

    /** A new token from FCM. */
    fun got(t: String) {
        if (t != token) token = t
        scope.launch { flush() }
    }

    fun loadRiders() {
        scope.launch {
            val r = Net.get(RIDERS, TIMEOUT)?.takeIf { it.status == 200 } ?: return@launch
            val names = r.body.lines().drop(1).mapNotNull { it.split(",").firstOrNull()?.trim()?.takeIf(String::isNotEmpty) }.sorted()
            if (names.isEmpty()) return@launch
            ridersState.value = names
            store.edit().putString("riders", names.joinToString(",")).apply()
        }
    }

    private fun retryLater() {
        if (retry?.isActive == true) return
        retry = scope.launch {
            delay(60_000)
            flush()
        }
    }

    /** Tell dwp-api what this phone wants, if that changed since it last heard. Off (or no token yet) is sent as token null, once. */
    private suspend fun flush() {
        if (!sending.tryLock()) return
        try {
            val p = prefsState.value
            val want = Sent(p, if (wanted(p)) token else null)
            val last = sent
            val changes = Asks.changes()
            val fetching = fetch
            if (want == last && changes.isEmpty() && !fetching) return
            if (want.token == null && last?.token == null && changes.isEmpty() && !fetching) return // nothing registered; a token will come
            val signer = Runs.get(ctx).signer() ?: return
            val body = buildJsonObject {
                put("key", signer.publicKey)
                put("platform", "fcm")
                put("app", ctx.packageName)
                put("token", want.token?.let { JsonPrimitive(it) } ?: JsonNull)
                put("riders", if (p.everyone) JsonPrimitive("all") else JsonArray(p.riders.map { JsonPrimitive(it) }))
                put("started", p.started)
                put("ended", p.ended)
                put("replays", p.replays)
                put("guests", p.guests)
                put("ask", Asks.changesJson(changes))
                put("going", p.going)
            }.toString().toByteArray()
            val r = Net.post(API, body, signer.sign(body), TIMEOUT)
            when (r?.status) {
                200 -> {
                    sent = want
                    if (fetching) fetch = false
                    Asks.took(changes, r.body)
                }
                // Refused (an older dwp-api without FCM, say): not kept as sent, so
                // the next time the app opens it asks again; no retry loop. The
                // asks it refused won't do better next time.
                400 -> Asks.took(changes, null)
                else -> retryLater()
            }
        } finally {
            sending.unlock()
        }
    }

    /** An alert from dwp-api: show it here, and on the watch if it can. Runs on FCM's thread. */
    fun show(context: Context, data: Map<String, String>) {
        val c = context.applicationContext
        val session = data["session"] ?: return
        val rider = data["rider"] ?: return
        val onWatch = runBlocking { withTimeoutOrNull(5_000) { toWatch(c, data) } } ?: false
        // (An arriving alert a watch hears itself (#76) counts as on the watch: toWatch.)
        // A plan (going) has no live map: the tap just opens the app.
        val plan = data["kind"] == "going" || data["kind"] == "not-going"
        val open = Intent(c, MainActivity::class.java)
            .apply { if (!plan) putExtra(EXTRA_RIDER, rider) }
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val n = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_wind)
            .setContentTitle(data["title"] ?: rider)
            .setContentText(data["body"] ?: "")
            .setContentIntent(PendingIntent.getActivity(c, session.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_SOCIAL)
            .setLocalOnly(onWatch)
            .build()
        // One notification per run: the finish replaces the start.
        runCatching { c.getSystemService(NotificationManager::class.java).notify(session, 1, n) }
    }

    /** Send the alert to each connected watch that said it shows alerts. True if any took it. */
    private suspend fun toWatch(c: Context, data: Map<String, String>): Boolean = runCatching {
        val items = Wearable.getDataClient(c).getDataItems(Uri.parse("wear://*${Pairing.WATCH}")).await()
        // A watch registered for push itself (#76) hears the group's arriving alerts
        // straight from dwp-api: none passed on, and the phone's copy stays off it.
        val arriving = data["kind"] == "arriving"
        var own = false
        val watches = try {
            items.filter {
                val m = DataMapItem.fromDataItem(it).dataMap
                if (arriving && m.getBoolean("push", false)) own = true
                m.getBoolean("alerts", false) && !(arriving && m.getBoolean("push", false))
            }.mapNotNull { it.uri.host }
        } finally {
            items.release()
        }
        if (watches.isEmpty()) return@runCatching own
        val near = Wearable.getNodeClient(c).connectedNodes.await().map { it.id }.toSet()
        val payload = buildJsonObject { data.forEach { (k, v) -> put(k, v) } }.toString().toByteArray()
        var any = own
        for (w in watches.filter { it in near }) {
            if (runCatching { Wearable.getMessageClient(c).sendMessage(w, ALERT, payload).await() }.isSuccess) any = true
        }
        any
    }.getOrDefault(false)
}

/** FCM: new tokens and the alerts themselves. */
class LiveAlertService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        LiveAlerts.got(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        if (message.data["kind"] == "export") DataExport.show(this, message.data) else LiveAlerts.show(this, message.data)
    }
}
