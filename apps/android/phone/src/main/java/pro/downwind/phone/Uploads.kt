package pro.downwind.phone

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.serialization.Serializable
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.GPXSummary
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.RunRecord
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.failedLine
import pro.downwind.wear.feed.UploadLog
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.feed.UploadReply
import pro.downwind.wear.feed.UploadStatus
import pro.downwind.wear.feed.UploadStatuses
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.Net
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunSink
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit

/** A run file from the watch and what it says about itself (Pairing). */
data class WatchRun(
    val id: String,
    val name: String,
    val foil: String,
    val board: String?,
    val source: String,
    val created: Double,
)

/**
 * Everything this phone uploads (feed/Uploads.kt has the states): GPX files
 * shared to the app, runs recorded on the phone, and runs the watch hands
 * over. An upload is accepted the moment it's saved on the phone; sending
 * it and hearing how the import went happen afterwards, on their own
 * (in the app, and every 15 min from WorkManager while anything is
 * unfinished), and a notification says when it's done. Nothing on screen
 * waits on the network. Mirrors apps/apple/Phone/Uploads.swift.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Uploads : RunSink {
    val API = AppApi.app("uploads")

    /** A long run's GPX on a slow connection; nothing waits on it. */
    const val SEND_TIMEOUT_MS = 60_000

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(UploadLog())
    val log: StateFlow<UploadLog> = state.asStateFlow()

    /** An upload a notification was tapped for: the app shows it. */
    val opened = MutableStateFlow<String?>(null)

    /** The server said this phone isn't linked to a rider yet: try again after this (epoch ms). */
    private val notLinked = MutableStateFlow(0L)
    val notLinkedUntil: StateFlow<Long> = notLinked.asStateFlow()

    private val stepping = Mutex()
    private val dir get() = File(ctx.filesDir, "uploads")
    private val file get() = File(ctx.filesDir, "uploads.json")
    private val prefs by lazy { ctx.getSharedPreferences("uploads", Context.MODE_PRIVATE) }

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = runCatching { recJson.decodeFromString(UploadLog.serializer(), file.readText()) }.getOrNull() ?: UploadLog()
        dir.mkdirs()
        // A new version sends again what the server never took (dwp #84).
        state.value = state.value.revive(appVersion(ctx)) { path(it).exists() }
        save()
    }

    private fun path(id: String) = File(dir, "$id.gpx")

    /** This build's version code: a new one sends again what the server never took. */
    private fun appVersion(c: Context): String =
        runCatching { c.packageManager.getPackageInfo(c.packageName, 0).longVersionCode.toString() }.getOrDefault("?")

    fun gpx(id: String): ByteArray? = runCatching { path(id).readBytes() }.getOrNull()

    private fun now() = System.currentTimeMillis() / 1000.0

    private fun write(id: String, data: ByteArray): Boolean = runCatching {
        dir.mkdirs()
        val tmp = File(dir, "$id.gpx.tmp")
        tmp.writeBytes(data)
        check(tmp.renameTo(path(id)))
    }.isSuccess

    // Taking runs in

    /** A file shared to the app, with the picks: saved at once. Returns the new upload's id. */
    fun accept(data: ByteArray, fileName: String, foil: String, board: String?): String? {
        val u = Upload(
            id = UUID.randomUUID().toString(), fileName = fileName, foil = foil, board = board,
            summary = GPXSummary.read(data), created = now(),
        )
        if (!write(u.id, data)) return null
        update { it.accept(u) }
        kick()
        return u.id
    }

    /**
     * A run recorded on the watch (Pairing): into the list, same id, and a
     * copy in Downloads. The watch sends it too; whichever gets there
     * first, the server keeps one.
     */
    fun acceptWatchRun(run: WatchRun, data: ByteArray) {
        saveCopy(data, run.name)
        if (state.value[run.id] != null) return
        val u = Upload(
            id = run.id, fileName = run.name, foil = run.foil, board = run.board, summary = GPXSummary.read(data),
            created = run.created, source = run.source,
        )
        if (!write(u.id, data)) return
        update { it.accept(u).supersede(u, now()).first } // the phone's own copy of this run stays a backup
        kick()
    }

    /**
     * A run recorded on the phone (Recorder): into the list and Downloads.
     * If the watch recorded the same run, the watch's goes (it has heart
     * rate) and this one is kept as a backup; if the watch was recording
     * but its run isn't here yet, this one waits for it. null: it couldn't
     * be saved (the journal stays for the next try).
     */
    override fun accept(rec: RunRecord): String? {
        val id = rec.header.session
        if (state.value[id] != null) return id
        val data = rec.gpx()
        saveCopy(data, rec.fileName.replace(".gpx", " phone.gpx"))
        val saw = sawWatch(id)
        val u = Upload(
            id = id, fileName = rec.fileName, foil = rec.header.foil ?: GearName.UNSPECIFIED, board = rec.header.board,
            summary = GPXSummary.read(data), created = rec.header.started, source = rec.header.app,
            state = if (saw) UploadState.HELD else UploadState.ACCEPTED,
        )
        if (!write(id, data)) return null
        update { l ->
            val next = l.accept(u)
            val w = next.uploads.firstOrNull { it.fromWatch && it.overlaps(u) }
            if (w != null) next.supersede(w, now()).first else next
        }
        prefs.edit().remove("saw-watch").apply()
        kick()
        return id
    }

    override fun has(id: String) = state.value[id] != null

    override fun forgotten(id: String) = prefs.getStringSet("forgotten", emptySet())?.contains(id) == true

    /** The watch recorded during this phone run (Pairing): its upload waits for the watch's copy. */
    private fun sawWatch(session: String) = prefs.getString("saw-watch", null) == session

    /** The recorder started, stopped or changed Live; and Pairing heard the watch is recording. */
    fun recorderChanged() {
        val r = Recorder.ui.value
        val h = r.header ?: return
        if (r.phase == Recorder.Phase.RUNNING && Pairing.watchRecordingNow) prefs.edit().putString("saw-watch", h.session).apply()
    }

    private fun update(f: (UploadLog) -> UploadLog) {
        state.update(f)
        save()
        Health.sync() // a new run, or a held one let go
    }

    /** "Try again" on a failed upload: the server tries the same one again (dwp #84), sent in the background. */
    fun retry(id: String) {
        update { it.askRetry(id) }
        kick()
    }

    /** Change a run's foil and board (the You page), whatever state it's in: saved at once, sent on in the background. */
    fun setGear(id: String, foil: String, board: String?) {
        update { it.setGear(id, foil, board) }
        kick()
    }

    // Sending and asking

    /** One pass in the background. */
    fun kick() {
        if (!::ctx.isInitialized) return
        scope.launch { step() }
    }

    private var later: Job? = null

    private fun again(afterMs: Long) {
        if (later?.isActive == true) return
        later = scope.launch {
            delay(afterMs)
            step()
        }
    }

    /** Send what's unsent, ask about what's waiting, say what's finished. Whatever's left goes again later. */
    suspend fun step() {
        if (!stepping.tryLock()) return
        try {
            update { it.release(now()) } // phone runs whose watch copy never came
            var failed = false
            if (System.currentTimeMillis() >= notLinked.value) {
                // The watch may have sent its runs already: ask before sending again.
                val fromWatch = state.value.unsent.filter { it.fromWatch }.map { it.id }
                if (fromWatch.isNotEmpty() && !ask(fromWatch)) failed = true
                for (u in state.value.unsent) if (!send(u)) failed = true
            }
            for (u in state.value.gearUnsent) if (!sendGear(u)) failed = true
            for (u in state.value.retryUnsent) if (!sendRetry(u)) failed = true
            // Failures too: the server tries them again itself (dwp #84).
            val waiting = (state.value.waiting + state.value.failedOnServer).map { it.id }.distinct()
            if (waiting.isNotEmpty() && !ask(waiting)) failed = true
            tell()
            prune()
            val l = state.value
            if (l.unsent.isNotEmpty() || l.waiting.isNotEmpty() || l.gearUnsent.isNotEmpty() || l.retryUnsent.isNotEmpty()) {
                again(if (failed) 60_000 else 15_000)
            }
            UploadWorker.schedule(ctx)
        } finally {
            stepping.unlock()
        }
    }

    /** Anything left for the background: unsent, waiting on the import, or held for the watch's copy. */
    val unfinished: Boolean
        get() = state.value.let {
            it.unsent.isNotEmpty() || it.waiting.isNotEmpty() || it.held.isNotEmpty() || it.gearUnsent.isNotEmpty() || it.retryUnsent.isNotEmpty()
        }

    @Serializable
    private data class Body(
        val key: String,
        val id: String,
        val name: String,
        val foil: String,
        val board: String? = null,
        val gpx: String,
        val source: String? = null,
    )

    @Serializable
    private data class Problem(val error: String? = null)

    /** false: try again later. */
    private suspend fun send(u: Upload): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val data = gpx(u.id)
        if (data == null) {
            update { it.refused(u.id, "The file is gone from the phone.", now()) }
            return true
        }
        val body = recJson.encodeToString(
            Body.serializer(),
            Body(signer.publicKey, u.id, u.fileName, u.foil, u.board, Base64.encodeToString(data, Base64.NO_WRAP), u.source),
        ).toByteArray()
        val r = Net.post(API, body, signer.sign(body), SEND_TIMEOUT_MS) ?: return false
        when (r.status) {
            200 -> {
                update { it.sentWith(u.id, u.foil, u.board) }
                runCatching { recJson.decodeFromString(UploadReply.serializer(), r.body).upload }.getOrNull()
                    ?.let { s -> update { it.heard(s, now()) } }
                return true
            }
            400, 413 -> {
                val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull() ?: ""
                if (why.contains("linked")) {
                    // Not linked to a rider yet: try again in an hour, or as soon as the name is linked.
                    notLinked.value = System.currentTimeMillis() + 3_600_000
                    return true
                }
                val text = why.ifEmpty { "The server refused it" }
                update { it.refused(u.id, text.replaceFirstChar { c -> c.uppercase() } + ".", now()) }
                return true
            }
            else -> return false
        }
    }

    /** The name was just linked: what was waiting on it can go now. */
    fun linked() {
        if (notLinked.value != 0L) {
            notLinked.value = 0L
            kick()
        }
    }

    @Serializable
    private data class GearBody(val key: String, val id: String, val foil: String, val board: String? = null)

    /** false: try again later. */
    private suspend fun sendGear(u: Upload): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val body = recJson.encodeToString(GearBody.serializer(), GearBody(signer.publicKey, u.id, u.foil, u.board)).toByteArray()
        val r = Net.post("$API/gear", body, signer.sign(body), 8_000) ?: return false
        when (r.status) {
            200 -> {
                val s = runCatching { recJson.decodeFromString(UploadReply.serializer(), r.body).upload }.getOrNull() ?: return false
                update { it.gearSent(s, u.foil, u.board, now()) }
                return true
            }
            400 -> { // the server doesn't know it (an old upload): keep it here
                val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull()
                    ?.ifEmpty { null } ?: "the server refused it"
                val s = UploadStatus(u.id, u.state, gearPending = false, gearError = why.replaceFirstChar { c -> c.uppercase() } + ".")
                update { it.gearSent(s, u.foil, u.board, now()) }
                return true
            }
            else -> return false
        }
    }

    @Serializable
    private data class RetryBody(val key: String, val id: String, val gpx: String? = null)

    /**
     * "Try again" to the server: the same upload, queued at once, with this
     * phone's GPX in case the server has none. A server that doesn't know it
     * never took it, so it's sent again. false: try again later.
     */
    private suspend fun sendRetry(u: Upload): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val data = gpx(u.id)?.let { Base64.encodeToString(it, Base64.NO_WRAP) }
        val body = recJson.encodeToString(RetryBody.serializer(), RetryBody(signer.publicKey, u.id, data)).toByteArray()
        val r = Net.post("$API/retry", body, signer.sign(body), SEND_TIMEOUT_MS) ?: return false
        when (r.status) {
            200 -> {
                val s = runCatching { recJson.decodeFromString(UploadReply.serializer(), r.body).upload }.getOrNull() ?: return false
                update { it.retrySent(s, now()) }
                return true
            }
            400 -> {
                update { it.retryUnknown(u.id) }
                return true
            }
            else -> return false
        }
    }

    /** The server's word on these, from the uploads in the device's state (the rider's latest). */
    private suspend fun ask(ids: List<String>): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val got = AppApi.state(signer, UploadStatuses.serializer()) ?: return false
        update { l -> got.uploads.filter { it.id in ids }.fold(l) { acc, s -> acc.heard(s, now()) } }
        return true
    }

    /** Settled uploads past the last 10 go, with their files; done ones' files go at once. */
    private fun prune() {
        for (u in state.value.uploads) if (u.state == UploadState.DONE) path(u.id).delete()
        var dropped: List<String> = emptyList()
        update { l -> l.prune().also { dropped = it.second }.first }
        if (dropped.isNotEmpty()) {
            dropped.forEach {
                path(it).delete()
                Recorder.journal(it).delete()
            }
            val old = prefs.getStringSet("forgotten", emptySet()) ?: emptySet()
            prefs.edit().putStringSet("forgotten", old + dropped).apply()
        }
    }

    // Telling

    private const val CHANNEL = "uploads"
    const val EXTRA_UPLOAD = "upload"

    /** A notification for each upload that's finished. */
    private fun tell() {
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Uploads", NotificationManager.IMPORTANCE_DEFAULT))
        val allowed = ctx.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        for (u in state.value.untold) {
            if (u.state != UploadState.BACKUP && allowed) {
                val title = when (u.state) {
                    UploadState.DONE -> "Run imported"
                    UploadState.TRIAL -> "Run kept for comparison"
                    else -> "Upload failed"
                }
                val text = if (u.state != UploadState.FAILED) {
                    u.report?.text?.lineSequence()?.firstOrNull()?.takeIf { it.isNotBlank() } ?: u.fileName
                } else {
                    u.report?.why ?: u.fileName
                }
                val open = PendingIntent.getActivity(
                    ctx, u.id.hashCode(),
                    Intent(ctx, MainActivity::class.java).putExtra(EXTRA_UPLOAD, u.id).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                val n = android.app.Notification.Builder(ctx, CHANNEL)
                    .setSmallIcon(R.drawable.ic_wind)
                    .setContentTitle(title)
                    .setContentText(text)
                    .setStyle(android.app.Notification.BigTextStyle().bigText(text))
                    .setContentIntent(open)
                    .setAutoCancel(true)
                    .build()
                runCatching { nm.notify(u.id.hashCode(), n) }
            }
            update { it.told(u.id) }
        }
    }

    /**
     * Each recorded run is also saved as a GPX in Downloads/Downwind Pro/Runs
     * (the iPhone's iCloud Drive copy). Skipped quietly if that fails; the
     * run still uploads.
     */
    private fun saveCopy(data: ByteArray, name: String) {
        scope.launch {
            runCatching {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, name)
                    put(MediaStore.Downloads.MIME_TYPE, "application/gpx+xml")
                    put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Downwind Pro/Runs")
                }
                val resolver = ctx.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return@runCatching
                resolver.openOutputStream(uri)?.use { it.write(data) }
            }
        }
    }

    private fun save() {
        runCatching {
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(recJson.encodeToString(UploadLog.serializer(), state.value))
            tmp.renameTo(file)
        }
    }

    /** How a gear change stands, if there is one. */
    fun gearLine(u: Upload): String? = when {
        u.gearBusy -> if (u.state == UploadState.DONE || u.state == UploadState.IMPORTING) "⏳ Changing the run's equipment" else null
        u.gearError != null -> "❌ Couldn't change the equipment: ${u.gearError}"
        else -> null
    }

    /** The report's first line, or the state. */
    fun line(u: Upload): String = when (u.state) {
        UploadState.ACCEPTED -> if (notLinked.value > System.currentTimeMillis()) "⏳ Waiting for your name to be linked" else "⏳ Waiting to send"
        UploadState.QUEUED -> "⏳ Waiting to import"
        UploadState.IMPORTING -> "⏳ Importing"
        UploadState.DONE -> "✅ " + (u.report?.text?.lineSequence()?.firstOrNull()?.takeIf { it.isNotBlank() } ?: "Imported")
        UploadState.FAILED -> failedLine(u, u.report?.why)
        UploadState.TRIAL -> "🧪 Kept for comparison (trial, not imported)"
        UploadState.HELD -> "⌚ Waiting for your watch's copy of this run"
        UploadState.BACKUP -> "📱 Kept on the phone: your watch's run went instead"
    }
}

/** Carries uploads on while the app is in the background, every 15 min while anything's unfinished. */
class UploadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Uploads.step()
        return Result.success()
    }

    companion object {
        private const val NAME = "uploads"

        fun schedule(context: Context) {
            val wm = WorkManager.getInstance(context)
            if (!Uploads.unfinished) {
                wm.cancelUniqueWork(NAME)
                return
            }
            val req = PeriodicWorkRequestBuilder<UploadWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(5, TimeUnit.MINUTES)
                .build()
            wm.enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, req)
        }
    }
}
