package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import android.util.Base64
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
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.RunRecord
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.UploadLog
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.feed.UploadStatus
import pro.downwind.wear.feed.UploadStatuses
import pro.downwind.wear.feed.recJson
import java.io.File

/**
 * Recorded runs on their way to downwind.pro (feed/Uploads.kt has the
 * states). At Stop the run's GPX is saved on the watch, then goes straight
 * to POST /v1/uploads (there's no phone app on Android to relay it). Every
 * step is saved first and retried in the background: after Stop, when the
 * app opens, and on daytime complication updates. The GPX and journal stay
 * on the watch until the server has the run, plus 7 days. Mirrors
 * watch/App/RunUploads.swift.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object RunUploads {
    const val API = "https://api.downwind.pro/v1/uploads"

    /** Recorded runs are imported for real (Dustin, 2026-12-03); true would keep them on the server for comparison only. */
    const val TRIAL = false
    const val KEEP_DAYS = 7.0

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(UploadLog())
    val log: StateFlow<UploadLog> = state.asStateFlow()

    /** The server said this watch isn't linked to a rider yet: try again after this (epoch ms). */
    private val notLinked = MutableStateFlow(0L)
    val notLinkedUntil: StateFlow<Long> = notLinked.asStateFlow()

    private val stepping = Mutex()
    private val dir get() = File(ctx.filesDir, "runs")
    private val file get() = File(ctx.filesDir, "run-uploads.json")
    private val prefs by lazy { ctx.getSharedPreferences("run-uploads", Context.MODE_PRIVATE) }

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = runCatching { recJson.decodeFromString(UploadLog.serializer(), file.readText()) }.getOrNull() ?: UploadLog()
    }

    fun gpx(id: String) = File(dir, "$id.gpx")

    fun has(id: String) = state.value[id] != null

    /** Pruned from the log long ago: its journal is only waiting to go. */
    fun forgotten(id: String) = prefs.getStringSet("forgotten", emptySet())?.contains(id) == true

    /** Save the finished run as an upload; returns its id (the session's). */
    fun accept(rec: RunRecord): String {
        val id = rec.header.session
        runCatching {
            dir.mkdirs()
            val tmp = File(dir, "$id.gpx.tmp")
            tmp.writeBytes(rec.gpx())
            tmp.renameTo(gpx(id))
        }
        val u = Upload(
            id = id, fileName = rec.fileName, foil = rec.header.foil ?: "unknown", board = rec.header.board,
            summary = rec.summary(), created = rec.header.started, source = rec.header.app, trial = TRIAL,
        )
        state.update { it.accept(u) }
        save()
        kick()
        return id
    }

    /** Send what's unsent and ask about what's waiting, in the background. */
    fun kick() {
        if (!::ctx.isInitialized) return
        scope.launch { step() }
    }

    private suspend fun step() {
        if (!stepping.tryLock()) return
        try {
            if (System.currentTimeMillis() >= notLinked.value) {
                for (u in state.value.unsent) send(u)
            }
            if (state.value.waiting.isNotEmpty() || state.value.unsent.isNotEmpty()) ask()
            prune()
            save()
        } finally {
            stepping.unlock()
        }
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
        val trial: Boolean? = null,
    )

    @Serializable
    private data class Problem(val error: String? = null)

    private suspend fun send(u: Upload) {
        val signer = Runs.get(ctx).signer() ?: return
        val g = runCatching { gpx(u.id).readBytes() }.getOrNull() ?: return
        val body = recJson.encodeToString(
            Body.serializer(),
            Body(signer.publicKey, u.id, u.fileName, u.foil, u.board, Base64.encodeToString(g, Base64.NO_WRAP), u.source, u.trial),
        ).toByteArray()
        val r = Net.post(API, body, signer.sign(body), 30_000) ?: return retryLater()
        val now = System.currentTimeMillis() / 1000.0
        when (r.status) {
            200 -> runCatching { recJson.decodeFromString(UploadStatus.serializer(), r.body) }.getOrNull()
                ?.let { s -> state.update { it.heard(s, now) } }
            400, 413 -> {
                val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull() ?: ""
                when {
                    // Not linked to a rider yet: try again in an hour (or when the name is linked).
                    why.contains("linked") -> notLinked.value = System.currentTimeMillis() + 3_600_000
                    r.status == 413 || why.isEmpty() -> retryLater()
                    else -> state.update { it.refused(u.id, why.replaceFirstChar { c -> c.uppercase() } + ".", now) }
                }
            }
            else -> retryLater()
        }
        save()
    }

    /** The name was just linked: what was waiting on it can go now. */
    fun linked() {
        if (notLinked.value != 0L) {
            notLinked.value = 0L
            kick()
        }
    }

    @Serializable
    private data class StatusAsk(val key: String, val ids: List<String>)

    /** The server's word on everything not settled. */
    private suspend fun ask() {
        val signer = Runs.get(ctx).signer() ?: return
        val ids = (state.value.unsent + state.value.waiting).map { it.id }
        if (ids.isEmpty()) return
        val body = recJson.encodeToString(StatusAsk.serializer(), StatusAsk(signer.publicKey, ids)).toByteArray()
        val r = Net.post("$API/status", body, signer.sign(body), 8_000) ?: return
        if (r.status != 200) return
        val got = runCatching { recJson.decodeFromString(UploadStatuses.serializer(), r.body) }.getOrNull() ?: return
        val now = System.currentTimeMillis() / 1000.0
        state.update { l -> got.uploads.fold(l) { acc, s -> acc.heard(s, now) } }
        if (state.value.waiting.isNotEmpty()) retryLater()
    }

    private var later: Job? = null

    private fun retryLater() {
        if (later?.isActive == true) return
        later = scope.launch {
            delay(120_000)
            step()
        }
    }

    /** Settled runs keep their files 7 days, then go; the log keeps the last 10. A run the server never got is never deleted. */
    private fun prune() {
        val cutoff = System.currentTimeMillis() / 1000.0 - KEEP_DAYS * 86_400
        for (u in state.value.uploads) {
            if (u.state.settled && u.state != UploadState.FAILED && (u.finished ?: Double.MAX_VALUE) < cutoff) forget(u.id)
        }
        var dropped: List<String> = emptyList()
        state.update { l -> l.prune().also { dropped = it.second }.first }
        if (dropped.isNotEmpty()) {
            dropped.forEach { forget(it) }
            val old = prefs.getStringSet("forgotten", emptySet()) ?: emptySet()
            prefs.edit().putStringSet("forgotten", old + dropped).apply()
        }
    }

    private fun forget(id: String) {
        gpx(id).delete()
        Recorder.journal(id).delete()
    }

    private fun save() {
        runCatching {
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(recJson.encodeToString(UploadLog.serializer(), state.value))
            tmp.renameTo(file)
        }
    }
}

/**
 * The rider's foils and boards, from their runs.csv on the site, and the
 * picks last used at each spot. Kept on the watch, so a run starts with
 * nothing to wait for. (The Apple Watch gets these from its phone.)
 */
@SuppressLint("StaticFieldLeak")
object RunPrefs {
    const val BASE = "https://d2qwe1xndvncw9.cloudfront.net/runs/"

    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("run-prefs", Context.MODE_PRIVATE) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(Gear())
    val gear: StateFlow<Gear> = state.asStateFlow()
    private var fetched = 0L

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = Gear(list("foils"), list("boards"))
    }

    private fun list(key: String): List<String> =
        prefs.getString(key, null)?.let { runCatching { recJson.decodeFromString(ListSerializer(String.serializer()), it) }.getOrNull() }
            ?: emptyList()

    /** A fresh gear list for `rider` in the background, at most hourly. */
    fun refresh(rider: String) {
        val now = System.currentTimeMillis()
        if (now - fetched < 3_600_000) return
        fetched = now
        scope.launch {
            val r = Net.get("${BASE}rider=$rider/runs.csv", 10_000) ?: return@launch
            if (r.status != 200) return@launch
            val g = Gear.fromCsv(r.body)
            if (g.foils.isEmpty() && g.boards.isEmpty()) return@launch
            state.value = g
            prefs.edit()
                .putString("foils", recJson.encodeToString(ListSerializer(String.serializer()), g.foils))
                .putString("boards", recJson.encodeToString(ListSerializer(String.serializer()), g.boards))
                .apply()
        }
    }

    /** Last used at this spot, else the most recently used overall. */
    fun foil(spot: Spot?): String? = prefs.getString("foil-${spot?.file ?: "other"}", null) ?: state.value.foils.firstOrNull()
    fun board(spot: Spot?): String? = prefs.getString("board-${spot?.file ?: "other"}", null) ?: state.value.boards.firstOrNull()

    var live: Boolean
        get() = prefs.getBoolean("live", true)
        set(v) {
            prefs.edit().putBoolean("live", v).apply()
        }

    fun used(spot: Spot?, foil: String?, board: String?) {
        val key = spot?.file ?: "other"
        prefs.edit().apply {
            if (foil != null) putString("foil-$key", foil)
            if (board != null) putString("board-$key", board) else remove("board-$key")
        }.apply()
    }
}
