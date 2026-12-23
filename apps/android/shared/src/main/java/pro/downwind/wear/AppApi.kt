package pro.downwind.wear

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import pro.downwind.wear.feed.FeedClient
import pro.downwind.wear.feed.runJson
import java.net.HttpURLConnection
import java.net.URL

/**
 * dwp-api's addresses (live/API.md): /public for anyone, /app for this
 * device's signed calls. Every /app reply carries `state`, the device's whole
 * view of itself (account, mine, uploads, export), so nothing polls for
 * status: a client that wants it without a change of its own asks for the
 * plain refresh, an /app/events call with no events. Mirrors
 * apps/apple/Shared/AppAPI.swift.
 */
object AppApi {
    const val HOST = "https://api.downwind.pro"

    /** A signed device call: POST /app/<path>. */
    fun app(path: String) = "$HOST/app/$path"

    /** Anyone's: GET /public/<path>. */
    fun everyone(path: String) = "$HOST/public/$path"

    @Serializable
    private data class Refresh(val key: String, val events: List<String> = emptyList())

    /** The device's state, decoded with [serializer] (only the parts a caller wants), or null. */
    suspend fun <S> state(signer: Signer, serializer: KSerializer<S>): S? = withContext(Dispatchers.IO) {
        runCatching {
            val body = runJson.encodeToString(Refresh.serializer(), Refresh(signer.publicKey)).toByteArray()
            val conn = URL(app("events")).openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.doOutput = true
                conn.connectTimeout = FeedClient.TIMEOUT_MS
                conn.readTimeout = FeedClient.TIMEOUT_MS
                conn.setRequestProperty("Content-Type", "application/json")
                conn.setRequestProperty("X-Signature", signer.sign(body))
                conn.setRequestProperty("User-Agent", ApiAgent.value)
                conn.outputStream.use { it.write(body) }
                if (conn.responseCode != 200) return@runCatching null
                val reply = runJson.parseToJsonElement(conn.inputStream.bufferedReader().use { it.readText() })
                val state = reply.jsonObject["state"] as? JsonObject ?: return@runCatching null
                runJson.decodeFromJsonElement(serializer, state)
            } finally {
                conn.disconnect()
            }
        }.getOrNull()
    }
}
