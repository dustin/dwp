package pro.downwind.phone

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import pro.downwind.wear.feed.LocalRun
import pro.downwind.wear.feed.RunRules
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.UploadState

/**
 * The phone's own runs with their stats before the server has them (dwp
 * #176): each upload's GPX through LocalRun, with runs/run-rules.json
 * (cached; until it has ever arrived, without beaches or land, and again
 * once it does). Off the main thread; the Runs tab lists them
 * (LocalRun.merged) and an upload's page shows them.
 */
object LocalRuns {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val state = MutableStateFlow<Map<String, RunSummary>>(emptyMap())
    /** By upload id. */
    val ui: StateFlow<Map<String, RunSummary>> = state.asStateFlow()
    @Volatile private var rules: RunRules = RunRules.EMPTY
    private val versions = HashMap<String, Int>()
    @Volatile private var started = false
    /** How long after import a run may still be missing from runs.csv (publish lag). */
    private const val RECENT_SEC = 3 * 86_400.0

    /** Once: the cached rules, then the CDN's, and every upload as the log changes. */
    fun start(context: Context) {
        if (started) return
        started = true
        val files = RiderRuns.files(context)
        scope.launch {
            files.cached(SiteFiles.RUN_RULES)?.let { c -> runCatching { RunRules.parse(c.text) }.getOrNull()?.let { rules = it } }
            compute()
            files.refresh(SiteFiles.RUN_RULES)?.let { c ->
                runCatching { RunRules.parse(c.text) }.getOrNull()?.takeIf { it.version >= rules.version }?.let {
                    rules = it
                    compute()
                }
            }
        }
        scope.launch { Uploads.log.collect { compute() } }
    }

    @Synchronized
    private fun compute() {
        val r = rules
        val log = Uploads.log.value
        val nowSec = System.currentTimeMillis() / 1000.0
        for (u in log.uploads) {
            // an old imported run is in runs.csv by now: not worth the work
            val recent = u.state != UploadState.DONE || nowSec - u.created < RECENT_SEC
            if (!LocalRun.listed(u) || !recent || (versions[u.id] ?: -1) >= r.version && u.id in state.value) {
                // a gear change shows at once, without computing again
                state.value[u.id]?.let { old ->
                    val fresh = LocalRun.summaryGear(old, u)
                    if (fresh != old) state.update { it + (u.id to fresh) }
                }
                continue
            }
            val gpx = Uploads.gpx(u.id) ?: continue
            val p = runCatching { LocalRun.process(gpx, r) }.getOrNull() ?: continue
            val s = LocalRun.summary(u, p, r)
            versions[u.id] = r.version
            state.update { it + (u.id to s) }
            // set beside the server's once it's imported (dwp #195); not without the rules
            RunChecks.add(u.id, r.version, LocalRun.checkStats(p.stats))
        }
        val ids = log.uploads.map { it.id }.toSet()
        state.update { m -> m.filterKeys { it in ids } }
    }
}
