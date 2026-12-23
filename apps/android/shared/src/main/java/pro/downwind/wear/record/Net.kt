package pro.downwind.wear.record

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import pro.downwind.wear.ApiAgent
import java.net.HttpURLConnection
import java.net.URL

/** Small HTTP calls with short timeouts; null when there was no answer at all. */
object Net {
    data class Reply(val status: Int, val body: String)

    suspend fun post(url: String, body: ByteArray, sig: String?, timeoutMs: Int): Reply? = call(url, timeoutMs) { c ->
        c.requestMethod = "POST"
        c.doOutput = true
        c.setFixedLengthStreamingMode(body.size)
        c.setRequestProperty("Content-Type", "application/json")
        sig?.let { c.setRequestProperty("X-Signature", it) }
        c.outputStream.use { it.write(body) }
    }

    suspend fun get(url: String, timeoutMs: Int): Reply? = call(url, timeoutMs) { c ->
        c.requestMethod = "GET"
        c.useCaches = false
    }

    private suspend fun call(url: String, timeoutMs: Int, setup: (HttpURLConnection) -> Unit): Reply? =
        withContext(Dispatchers.IO) {
            runCatching {
                val c = URL(url).openConnection() as HttpURLConnection
                try {
                    c.connectTimeout = timeoutMs
                    c.readTimeout = timeoutMs
                    c.setRequestProperty("User-Agent", ApiAgent.value)
                    setup(c)
                    val code = c.responseCode
                    val stream = if (code in 200..299) c.inputStream else c.errorStream
                    Reply(code, stream?.bufferedReader()?.use { it.readText() } ?: "")
                } finally {
                    c.disconnect()
                }
            }.getOrNull()
        }
}
