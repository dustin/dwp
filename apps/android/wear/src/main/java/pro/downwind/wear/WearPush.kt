package pro.downwind.wear

import android.annotation.SuppressLint
import android.content.Context
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.record.Net

/**
 * "Nearly there" alerts straight to this watch (#76), so they come with no
 * phone around: the watch registers its own FCM token with dwp-api, every
 * switch off, and hears the arriving alerts for the asks its group shares
 * (Asks: made here or on the phone). Everything else (starts, finishes,
 * messages) still comes from the phone app (LiveAlert). The phone's item
 * hears "push" (Pairing) so it doesn't pass the same alert on too.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object WearPush {
    private val API = AppApi.app("push")
    private const val TIMEOUT = 10_000

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sending = Mutex()
    private var retry: Job? = null
    @Volatile private var fetch = false

    private val store get() = ctx.getSharedPreferences("wearPush", Context.MODE_PRIVATE)

    /** The token dwp-api has for this watch (null: none). */
    private var sent: String?
        get() = store.getString("sent", null)
        set(v) {
            store.edit().putString("sent", v).apply()
        }

    /** dwp-api sends this watch its own arriving alerts. */
    fun registered(c: Context): Boolean =
        c.applicationContext.getSharedPreferences("wearPush", Context.MODE_PRIVATE).getString("sent", null) != null && Asks.any

    /** At app start: a small pref, nothing else. */
    fun init(context: Context) {
        ctx = context.applicationContext
        Asks.init(ctx)
        Asks.onChange = { refresh() }
    }

    /** The app came to the screen, or an ask changed: hear the group's asks, and register if there are any. */
    fun refresh() {
        Asks.prune()
        if (sent != null || Asks.any) fetch = true // asks the phone made since
        scope.launch { flush() }
    }

    /** A new token from FCM. */
    fun got(t: String) {
        store.edit().putString("token", t).apply()
        scope.launch { flush() }
    }

    private fun retryLater() {
        if (retry?.isActive == true) return
        retry = scope.launch {
            delay(60_000)
            flush()
        }
    }

    private suspend fun flush() {
        if (!sending.tryLock()) return
        try {
            val token = if (Asks.any) {
                store.getString("token", null) ?: runCatching {
                    withTimeoutOrNull(TIMEOUT.toLong()) { FirebaseMessaging.getInstance().token.await() }
                }.getOrNull()?.also { store.edit().putString("token", it).apply() }
            } else {
                null
            }
            val changes = Asks.changes()
            val fetching = fetch
            if (token == sent && changes.isEmpty() && !fetching) return
            if (token == null && sent == null && changes.isEmpty() && !fetching) return
            val signer = Runs.get(ctx).signer() ?: return
            val body = buildJsonObject {
                put("key", signer.publicKey)
                put("platform", "fcm")
                put("app", ctx.packageName)
                put("token", token?.let { JsonPrimitive(it) } ?: JsonNull)
                // Only the asks: the rest comes through the phone app.
                put("riders", "all")
                put("started", false)
                put("ended", false)
                put("messages", false)
                put("help", false)
                put("replays", false)
                put("guests", false)
                put("going", false)
                put("ask", Asks.changesJson(changes))
            }.toString().toByteArray()
            val r = Net.post(API, body, signer.sign(body), TIMEOUT)
            when (r?.status) {
                200 -> {
                    val was = sent
                    sent = token
                    if (fetching) fetch = false
                    Asks.took(changes, r.body)
                    if ((was != null) != (token != null)) Pairing.tellPhone(ctx)
                    // The group's list may have asks now that weren't here: register for them.
                    if (token == null && Asks.any) scope.launch { flush() }
                }
                400 -> Asks.took(changes, null)
                else -> retryLater()
            }
        } finally {
            sending.unlock()
        }
    }
}

/** FCM: new tokens and the watch's own arriving alerts. */
class WearAlertService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        WearPush.got(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val payload = buildJsonObject { message.data.forEach { (k, v) -> put(k, v) } }.toString().toByteArray()
        LiveAlert.show(this, payload)
    }
}
