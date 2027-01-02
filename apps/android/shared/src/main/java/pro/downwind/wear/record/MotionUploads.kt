package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import android.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.recJson
import java.io.File

/**
 * Motion captures (MotionCapture) on their way to the dwp database (dwp
 * #253, #265; live/API.md /app/motion), straight from the watch. Each is
 * offered first, a small call, so when the server has motion off for this
 * rider nothing of the file is sent; then only the 4 MiB parts the server
 * doesn't have yet go. The file stays on the watch until the server has
 * all of it. Turned down, it's deleted and the run is as it always was:
 * there's no other copy to keep it in (no iCloud Drive on Wear OS). "Later"
 * (the run's own upload isn't on the server yet) or no connection: it's
 * tried again in 10 minutes and on every upload pass, and dropped after 14
 * days, as the server drops half-sent ones.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object MotionUploads {
    private const val KEEP_DAYS = 14L

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val stepping = Mutex()
    private var later: Job? = null

    fun init(context: Context) {
        ctx = context.applicationContext
    }

    fun kick() {
        if (!::ctx.isInitialized) return
        scope.launch { step() }
    }

    @Serializable
    data class Reply(
        val accept: Boolean,
        val retry: Boolean = false,
        val have: List<Int> = emptyList(),
        val parts: Int = 0,
        val part_bytes: Int? = null,
        val complete: Boolean = false,
    )

    @Serializable
    private data class Answer(val motion: Reply)

    private enum class Outcome { DONE, LATER }

    private suspend fun step() {
        if (!stepping.tryLock()) return
        try {
            val files = MotionCapture.dir(ctx).listFiles()?.filter { it.name.endsWith(".csv.gz") } ?: return
            val old = System.currentTimeMillis() - KEEP_DAYS * 86_400_000
            var again = false
            for (f in files) {
                if (f.lastModified() < old) {
                    f.delete()
                    continue
                }
                // still being written: the run it belongs to hasn't ended
                if (Recorder.ui.value.running && Recorder.ui.value.header?.session == run(f)) continue
                when (send(f)) {
                    Outcome.DONE -> f.delete()
                    Outcome.LATER -> again = true
                }
            }
            if (again) retryLater()
        } finally {
            stepping.unlock()
        }
    }

    private fun run(f: File) = f.name.removeSuffix(".csv.gz")

    private suspend fun send(f: File): Outcome {
        val data = runCatching { f.readBytes() }.getOrNull() ?: return Outcome.DONE
        if (data.isEmpty()) return Outcome.DONE
        val upload = run(f)
        val offer = call("offer", 30_000) { put("upload", upload); put("bytes", data.size) } ?: return Outcome.LATER
        if (!offer.accept) return if (offer.retry) Outcome.LATER else Outcome.DONE
        if (offer.complete) return Outcome.DONE
        val size = offer.part_bytes ?: (4 * 1024 * 1024)
        for (i in 0 until offer.parts) {
            if (i in offer.have) continue
            val part = data.copyOfRange(i * size, minOf((i + 1) * size, data.size))
            val r = call("part", 120_000) {
                put("upload", upload); put("part", i); put("data", Base64.encodeToString(part, Base64.NO_WRAP))
            } ?: return Outcome.LATER
            if (!r.accept) return if (r.retry) Outcome.LATER else Outcome.DONE
            if (r.complete) return Outcome.DONE
        }
        return Outcome.LATER // all sent and still not complete: ask again
    }

    /** A signed POST /app/motion/<path>; null when there was no answer to go by. */
    private suspend fun call(path: String, timeoutMs: Int, fields: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit): Reply? {
        val signer = Runs.get(ctx).signer() ?: return null
        val body: JsonObject = buildJsonObject {
            put("key", JsonPrimitive(signer.publicKey))
            fields()
        }
        val bytes = body.toString().toByteArray()
        val r = Net.post(AppApi.app("motion/$path"), bytes, signer.sign(bytes), timeoutMs) ?: return null
        return when (r.status) {
            200 -> runCatching { recJson.decodeFromString(Answer.serializer(), r.body).motion }.getOrNull()
            // refused as sent (or a server without these calls): sending it again won't change that
            400, 404 -> Reply(accept = false)
            else -> null
        }
    }

    private fun retryLater() {
        if (later?.isActive == true) return
        later = scope.launch {
            delay(600_000)
            step()
        }
    }
}
