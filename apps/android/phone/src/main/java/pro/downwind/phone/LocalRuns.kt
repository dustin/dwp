package pro.downwind.phone

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.feed.LocalRun
import pro.downwind.wear.feed.RunRules
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.feed.recJson
import java.io.File

/**
 * The phone's own runs with their stats before the server has them (dwp
 * #176): each upload's GPX through LocalRun, with runs/run-rules.json. Off
 * the main thread; the Runs tab lists them (LocalRun.merged) and an
 * upload's page shows them. Mirrors LocalRuns.swift.
 *
 * The least it can do (Dustin, 2026-12-27): each summary is kept on disk
 * with the rules version it was computed with, so a launch with nothing new
 * reads no rules and asks the network for nothing. The rules (2.6 MB, mostly
 * coastline) are read only when an upload needs computing, and asked of the
 * CDN then only if the cached copy is missing, older than a day, or older
 * than these ports. A summary computed without rules (version 0) is
 * computed again once they're here.
 */
object LocalRuns {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val state = MutableStateFlow<Map<String, RunSummary>>(emptyMap())
    /** By upload id. */
    val ui: StateFlow<Map<String, RunSummary>> = state.asStateFlow()
    /** Read when first needed; null until then. */
    @Volatile private var rules: RunRules? = null
    @Volatile private var started = false
    private var kept = HashMap<String, Kept>()
    private lateinit var file: File
    private lateinit var files: SiteFiles
    /** How long after import a run may still be missing from runs.csv (publish lag). */
    private const val RECENT_SEC = 3 * 86_400.0
    /** A cached copy of the rules younger than this is used without asking. */
    private const val RULES_AGE_MS = 86_400_000L

    @Serializable
    private data class Kept(val summary: RunSummary, val version: Int)

    private val keptSerializer = MapSerializer(String.serializer(), Kept.serializer())

    /** Once: the kept summaries, then every upload as the log changes. */
    fun start(context: Context) {
        if (started) return
        started = true
        files = RiderRuns.files(context)
        file = File(context.filesDir, "local-runs.json")
        scope.launch {
            synchronized(this@LocalRuns) {
                runCatching { recJson.decodeFromString(keptSerializer, file.readText()) }.getOrNull()?.let { kept = HashMap(it) }
            }
            Uploads.log.collect { compute() }
        }
    }

    private suspend fun compute() {
        if (todo().isEmpty()) return
        val r = rules ?: loadRules().also { rules = it }
        work(r)
    }

    /** Shows what's kept; the uploads that still need computing. */
    @Synchronized
    private fun todo(): List<String> {
        val log = Uploads.log.value
        val nowSec = System.currentTimeMillis() / 1000.0
        val shown = HashMap<String, RunSummary>()
        val todo = ArrayList<String>()
        for (u in log.uploads) {
            // an old imported run is in runs.csv by now: not worth the work
            val recent = u.state != UploadState.DONE || nowSec - u.created < RECENT_SEC
            if (!LocalRun.listed(u) || !recent) continue
            val k = kept[u.id]
            // a gear change shows at once, without computing again
            if (k != null) shown[u.id] = LocalRun.summaryGear(k.summary, u)
            if (k == null || k.version < RunRules.VERSION) todo += u.id
        }
        if (shown != state.value) state.value = shown
        // Forget what's no longer listed or recent.
        if (kept.keys.any { it !in shown }) {
            kept.keys.retainAll(shown.keys)
            save()
        }
        return todo
    }

    @Synchronized
    private fun work(r: RunRules) {
        val log = Uploads.log.value
        var changed = false
        for (u in log.uploads) {
            val k = kept[u.id]
            val recent = u.state != UploadState.DONE || System.currentTimeMillis() / 1000.0 - u.created < RECENT_SEC
            if (!LocalRun.listed(u) || !recent) continue
            // nothing better to compute with than what's kept
            if (k != null && (k.version >= RunRules.VERSION || k.version >= r.version)) continue
            val gpx = Uploads.gpx(u.id) ?: continue
            val p = runCatching { LocalRun.process(gpx, r) }.getOrNull() ?: continue
            kept[u.id] = Kept(LocalRun.summary(u, p, r), r.version)
            changed = true
            // set beside the server's once it's imported (dwp #195); not without the rules
            RunChecks.add(u.id, r.version, LocalRun.checkStats(p.stats))
        }
        if (changed) {
            save()
            todo()
        }
    }

    /** The cached rules, and the CDN's when that copy is missing, a day old, or older than these ports. */
    private suspend fun loadRules(): RunRules {
        val cached = files.cached(SiteFiles.RUN_RULES)
        val had = cached?.let { c -> runCatching { RunRules.parse(c.text) }.getOrNull() }
        val stale = had == null || had.version < RunRules.VERSION
            || System.currentTimeMillis() - (cached?.fetched ?: 0L) > RULES_AGE_MS
        if (!stale) return had ?: RunRules.EMPTY
        val fresh = files.refresh(SiteFiles.RUN_RULES)?.let { c -> runCatching { RunRules.parse(c.text) }.getOrNull() }
        return when {
            fresh != null && fresh.version >= (had?.version ?: 0) -> fresh
            else -> had ?: RunRules.EMPTY
        }
    }

    private fun save() {
        val text = recJson.encodeToString(keptSerializer, kept)
        runCatching { file.writeText(text) }
    }
}
