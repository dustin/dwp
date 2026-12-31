package pro.downwind.wear

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import androidx.core.app.NotificationManagerCompat
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Live run alerts on the watch (dwp #48). The phone app gets them from
 * dwp-api over FCM and, when this watch said it can show them (Pairing's
 * "alerts"), passes each one here as a Data Layer message and keeps its
 * own copy off the watch: one buzz, and a tap opens Out now. The watch
 * registers nothing itself. Turning alerts on in the phone app ("liveAlerts"
 * in its data item) has this app ask for notification permission the
 * next time it opens.
 */
object LiveAlert {
    const val ALERT = "/dwp/alert"
    private const val CHANNEL = "live"
    private const val HELP_CHANNEL = "help"

    private fun prefs(c: Context) = c.getSharedPreferences("liveAlerts", Context.MODE_PRIVATE)

    /** The phone app has alerts on. */
    fun wanted(c: Context): Boolean = prefs(c).getBoolean("wanted", false)

    fun setWanted(c: Context, on: Boolean) {
        if (on != wanted(c)) prefs(c).edit().putBoolean("wanted", on).apply()
    }

    /** This watch can show them. */
    fun canShow(c: Context): Boolean = NotificationManagerCompat.from(c).areNotificationsEnabled()

    fun show(context: Context, payload: ByteArray) {
        val c = context.applicationContext
        val data = runCatching { Json.parseToJsonElement(payload.decodeToString()) as JsonObject }.getOrNull() ?: return
        fun s(k: String) = runCatching { data[k]?.jsonPrimitive?.content }.getOrNull()
        val session = s("session") ?: return
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Live runs", NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(NotificationChannel(HELP_CHANNEL, "Help requests", NotificationManager.IMPORTANCE_HIGH))
        // A quick message from the run (#64): Need help on its own channel, as on the phone.
        val message = s("kind") == "message"
        val urgent = message && s("urgent") == "1"
        val n = Notification.Builder(c, if (urgent) HELP_CHANNEL else CHANNEL)
            .setSmallIcon(R.drawable.ic_wind)
            .setContentTitle(s("title") ?: s("rider") ?: "Live run")
            .setContentText(s("body") ?: "")
            .setContentIntent(Pages.tap(c, Pages.OUT))
            .setAutoCancel(true)
            .setCategory(if (urgent) Notification.CATEGORY_ALARM else if (message) Notification.CATEGORY_MESSAGE else Notification.CATEGORY_SOCIAL)
            .build()
        // One per run (the finish replaces the start), and one for its messages.
        runCatching { nm.notify(if (message) "$session-message" else session, 1, n) }
    }
}
