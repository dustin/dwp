package pro.downwind.phone

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import pro.downwind.wear.Runs
import pro.downwind.wear.record.Net
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * "Export my data" on the You page (dwp #42), as on iPhone
 * (apps/apple/Phone/DataExport.swift): dwp-api (live/app_exports.py) queues
 * it, the server builds the zip, and an FCM message says when it's ready;
 * tapping it opens the You page, where the link is to copy. The last answer
 * is kept, so the page shows it at once, then asks for news in the
 * background while one is being built.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object DataExport {
    private const val API = "https://api.downwind.pro/v1/exports"
    const val CHANNEL = "exports"
    const val EXTRA_EXPORT = "dataExport"
    private const val TIMEOUT = 10_000

    @Serializable
    data class Export(
        val id: String,
        val state: String, // queued, building, done, expired, failed
        val requested: Double,
        val finished: Double? = null,
        val url: String? = null,
        val expires: Double? = null,
        val runs: Int? = null,
        val size: Long? = null,
        val why: String? = null,
    ) {
        val working: Boolean get() = state == "queued" || state == "building"
    }

    @Serializable
    private data class Reply(val export: Export? = null)

    private val json = Json { ignoreUnknownKeys = true }
    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var polling: Job? = null

    private val exportState = MutableStateFlow<Export?>(null)
    val export: StateFlow<Export?> = exportState.asStateFlow()
    private val askingState = MutableStateFlow(false)
    val asking: StateFlow<Boolean> = askingState.asStateFlow()
    private val problemState = MutableStateFlow<String?>(null)
    val problem: StateFlow<String?> = problemState.asStateFlow()

    private val store get() = ctx.getSharedPreferences("dataExport", Context.MODE_PRIVATE)

    /** At app start: one small pref, nothing else. */
    fun init(context: Context) {
        ctx = context.applicationContext
        exportState.value = store.getString("export", null)?.let { runCatching { json.decodeFromString(Export.serializer(), it) }.getOrNull() }
        ctx.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Data exports", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "When an export of your data is ready"
            },
        )
    }

    fun request() {
        if (askingState.value) return
        askingState.value = true
        problemState.value = null
        scope.launch {
            try {
                // A token for the "ready" notification; without one it still works.
                val token = runCatching { withTimeoutOrNull(5_000) { FirebaseMessaging.getInstance().token.await() } }.getOrNull()
                if (call(API, token)) poll()
            } finally {
                askingState.value = false
            }
        }
    }

    /** The You page is showing: fresh news, and more while it's being built. */
    fun refresh() {
        scope.launch { if (call("$API/status", null)) poll() }
    }

    fun stop() {
        polling?.cancel()
        polling = null
    }

    private fun poll() {
        if (exportState.value?.working != true || polling?.isActive == true) return
        polling = scope.launch {
            while (isActive) {
                delay(10_000)
                call("$API/status", null)
                if (exportState.value?.working != true) break
            }
        }
    }

    /** POST a signed body; true when the server answered with an export. */
    private suspend fun call(url: String, token: String?): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val body = buildJsonObject {
            put("key", signer.publicKey)
            if (token != null) {
                put("platform", "fcm")
                put("app", ctx.packageName)
                put("token", token)
            }
        }.toString().toByteArray()
        val r = Net.post(url, body, signer.sign(body), TIMEOUT)
        if (r == null) {
            problemState.value = "Can't reach downwind.pro right now."
            return false
        }
        if (r.status != 200) {
            val why = runCatching { json.parseToJsonElement(r.body).jsonObject["error"]?.jsonPrimitive?.content }.getOrNull()
            problemState.value = why?.let { "The server said: $it" } ?: "The server said ${r.status}."
            return false
        }
        val e = runCatching { json.decodeFromString(Reply.serializer(), r.body) }.getOrNull() ?: return false
        exportState.value = e.export
        store.edit().putString("export", e.export?.let { json.encodeToString(Export.serializer(), it) }).apply()
        return true
    }

    /** "Your export is ready" from dwp-api: a notification that opens the You page. Runs on FCM's thread. */
    fun show(context: Context, data: Map<String, String>) {
        val c = context.applicationContext
        val open = Intent(c, MainActivity::class.java)
            .putExtra(EXTRA_EXPORT, true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val n = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_wind)
            .setContentTitle(data["title"] ?: "Your data export")
            .setContentText(data["body"] ?: "")
            .setStyle(Notification.BigTextStyle().bigText(data["body"] ?: ""))
            .setContentIntent(PendingIntent.getActivity(c, EXTRA_EXPORT.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .setAutoCancel(true)
            .build()
        runCatching { c.getSystemService(NotificationManager::class.java).notify(EXTRA_EXPORT, 1, n) }
        if (::ctx.isInitialized) refresh()
    }

    fun detail(e: Export, c: Context): String = listOfNotNull(
        e.runs?.let { "$it runs" },
        e.size?.let { Formatter.formatShortFileSize(c, it) },
        e.expires?.let {
            "link works until " + DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")
                .format(Instant.ofEpochSecond(it.toLong()).atZone(ZoneId.systemDefault()))
        },
    ).joinToString(" · ")
}

/** The You page's "Your data" panel. */
@Composable
fun DataExportCard() {
    val context = LocalContext.current
    val e by DataExport.export.collectAsState()
    val asking by DataExport.asking.collectAsState()
    val problem by DataExport.problem.collectAsState()
    var copied by remember { mutableStateOf(false) }
    // Ask for notifications on the way (Android 13+), then ask for the export either way.
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { DataExport.request() }
    fun start() {
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) ask.launch(Manifest.permission.POST_NOTIFICATIONS) else DataExport.request()
    }
    DisposableEffect(Unit) {
        DataExport.refresh()
        onDispose { DataExport.stop() }
    }
    LaunchedEffect(copied) { if (copied) { delay(2_000); copied = false } }

    Text("YOUR DATA", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
    val x = e
    when {
        x != null && x.working -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            Text("Building your export. You'll get a notification when it's ready.", fontSize = 14.sp)
        }
        x != null && x.state == "done" && x.url != null -> {
            Text("Your export is ready", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Text(DataExport.detail(x, context), fontSize = 13.sp, color = Secondary)
            Link(if (copied) "Copied ✓" else "Copy download link") {
                context.getSystemService(ClipboardManager::class.java)
                    .setPrimaryClip(ClipData.newPlainText("Downwind Pro export", x.url))
                copied = true
            }
            Link(if (asking) "Asking…" else "Export again", enabled = !asking) { start() }
        }
        else -> {
            if (x?.state == "failed") Text(x.why ?: "The last export didn't work.", fontSize = 13.sp, color = Color(0xFFFF6B6B))
            if (x?.state == "expired") Text("Your last export's link has expired.", fontSize = 13.sp, color = Secondary)
            Link(if (asking) "Asking…" else "Export my data", enabled = !asking) { start() }
            Text(
                "A zip of everything downwind.pro has about you: a GPX file for each run, a spreadsheet of your runs, " +
                    "a database, and a summary. You'll get a notification when it's ready.",
                fontSize = 13.sp, color = Secondary,
            )
        }
    }
    problem?.let { Text(it, fontSize = 13.sp, color = Color(0xFFFF6B6B)) }
}

@Composable
private fun Link(label: String, enabled: Boolean = true, onClick: () -> Unit) {
    Text(
        label, fontSize = 16.sp,
        color = if (enabled) MaterialTheme.colorScheme.primary else Secondary,
        modifier = Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(vertical = 4.dp),
    )
}
