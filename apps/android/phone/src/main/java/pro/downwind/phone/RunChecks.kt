package pro.downwind.phone

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import pro.downwind.wear.ApiAgent
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.runJson
import pro.downwind.wear.record.Net

/**
 * What this phone computed of its runs, sent so the database can set it
 * beside what the import computed (dwp #195, POST /app/run-checks): once
 * per upload, rules version and build, kept until dwp-api acks it: not
 * while this phone isn't linked, nor before the upload reaches it (dwp
 * #200). Nothing on screen waits on it. As apps/apple/Phone/RunChecks.swift.
 */
object RunChecks {
    private const val TIMEOUT = 10_000
    private const val KEEP = 200
    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("run-checks", Context.MODE_PRIVATE) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sending = Mutex()

    fun init(context: Context) {
        ctx = context.applicationContext
    }

    /** The build, as the User-Agent names it: "DownwindPro-phone/1.0.123". */
    private val build: String get() = ApiAgent.value.substringBefore(" (").take(80)

    private fun key(upload: String, rules: Int) = "$upload|$rules|$build"

    /** One run's stats with rules version rules (≥ 1): queued unless already sent. */
    @Synchronized
    fun add(upload: String, rules: Int, stats: JsonObject) {
        if (rules < 1 || !::ctx.isInitialized) return
        val k = key(upload, rules)
        if (k in sent()) return
        // the newest kept: one whose upload never arrives goes in time
        val q = (pending().filterNot { it["upload"]?.jsonPrimitive?.content == upload } + JsonObject(mapOf(
            "upload" to JsonPrimitive(upload), "rules" to JsonPrimitive(rules),
            "app" to JsonPrimitive(build), "stats" to stats,
        ))).takeLast(KEEP)
        prefs.edit().putString("pending", JsonArray(q).toString()).apply()
        scope.launch { flush() }
    }

    private fun sent(): List<String> = prefs.getString("sent", null)?.split('\n')?.filter { it.isNotEmpty() } ?: emptyList()

    private fun pending(): List<JsonObject> = runCatching {
        runJson.parseToJsonElement(prefs.getString("pending", null) ?: "[]").jsonArray.map { it.jsonObject }
    }.getOrDefault(emptyList())

    @Synchronized
    private fun acked(done: List<JsonObject>) {
        val ids = done.map { key(it["upload"]!!.jsonPrimitive.content, it["rules"]!!.jsonPrimitive.content.toInt()) }
        val left = pending().filterNot { it in done }
        prefs.edit()
            .putString("pending", JsonArray(left).toString())
            .putString("sent", (sent() + ids).takeLast(KEEP).joinToString("\n"))
            .apply()
    }

    private suspend fun flush() {
        if (!sending.tryLock()) return
        try {
            // the newest, so ones still waiting for their upload don't hold up the rest
            val batch = pending().takeLast(50).takeIf { it.isNotEmpty() } ?: return
            // no key yet: kept, and sent with the next run's check
            val signer = Runs.get(ctx).signer() ?: return
            val body = JsonObject(mapOf("key" to JsonPrimitive(signer.publicKey), "checks" to JsonArray(batch)))
                .toString().toByteArray()
            val reply = Net.post(AppApi.app("run-checks"), body, signer.sign(body), TIMEOUT)
            when (reply?.status) {
                // the uploads it acked; the rest wait (not linked, or the upload not there yet)
                200 -> {
                    val ids = runCatching {
                        runJson.parseToJsonElement(reply!!.body).jsonObject["acked"]!!.jsonArray
                            .map { it.jsonPrimitive.content.lowercase() }.toSet()
                    }.getOrNull() ?: return
                    acked(batch.filter { it["upload"]!!.jsonPrimitive.content.lowercase() in ids })
                }
                // refused: it won't be taken however often it's sent
                400 -> acked(batch)
                else -> Unit // no answer: kept for the next try
            }
        } finally {
            sending.unlock()
        }
    }

    /** Send what's waiting (at launch: the last tries may have had no signal). */
    fun kick() {
        if (::ctx.isInitialized) scope.launch { flush() }
    }
}
