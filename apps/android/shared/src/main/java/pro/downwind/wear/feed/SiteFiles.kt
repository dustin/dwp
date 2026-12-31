package pro.downwind.wear.feed

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * The site's published files (dwp #103): runs/riders.csv, a rider's
 * runs.csv, together.csv, run_buoy.csv, crashes.csv, summary.json, and each
 * run's data.csv and run.json, read from the CDN the site reads.
 *
 * Cache first, always: [cached] is the last good copy on disk (however old,
 * with when it was fetched), so a screen draws at once, and [refresh] asks
 * the CDN in the background with a short timeout, conditionally (ETag), so
 * an unchanged file costs a 304. A failed refresh keeps the old copy and
 * returns null; nothing here throws at a screen. Mirrors
 * apps/apple/DwpFeed/Sources/DwpFeed/SiteFiles.swift.
 */
class SiteFiles(private val cacheDir: File?, private val base: String = BASE) {
    companion object {
        const val BASE = "https://d2qwe1xndvncw9.cloudfront.net/runs/"

        /** Lists are small; a track is a few hundred kB on a slow beach connection. */
        const val TIMEOUT_MS = 8_000

        const val RIDERS = "riders.csv"
        const val ACTIVITIES = "activities.csv"
        /** Every beach's start and finish lines (dwp #138). */
        const val BEACH_LINES = "beach-lines.json"
        /** What the apps compute a run's stats with (dwp #176): beaches, timing lines, coastline. */
        const val RUN_RULES = "run-rules.json"
        fun list(rider: String, name: String) = "rider=$rider/$name"
        fun runs(rider: String) = list(rider, "runs.csv")
        fun together(rider: String) = list(rider, "together.csv")
        fun runBuoy(rider: String) = list(rider, "run_buoy.csv")
        fun crashes(rider: String) = list(rider, "crashes.csv")
        fun summary(rider: String) = list(rider, "summary.json")
        fun track(rider: String, id: String) = "rider=$rider/dwid=$id/data.csv"
        fun runJson(rider: String, id: String) = "rider=$rider/dwid=$id/run.json"
        /** A run's ocean current minutes (dwp #241); only runs off Kīhei and the north shore have one. */
        fun current(rider: String, id: String) = "rider=$rider/dwid=$id/current.csv"
    }

    /** A file's text and when it was last fetched (or confirmed unchanged), epoch ms. */
    data class Copy(val text: String, val fetched: Long)

    private fun file(path: String): File? = cacheDir?.let { File(File(it, "site"), path) }

    /** The last good copy on disk, however old. */
    fun cached(path: String): Copy? {
        val f = file(path) ?: return null
        return runCatching { Copy(f.readText(), f.lastModified()) }.getOrNull()
    }

    /**
     * Fetches the file if it changed: the new copy, the cached one when the
     * CDN says it's unchanged, or null when the fetch failed (no network, a
     * timeout, not published yet).
     */
    suspend fun refresh(path: String): Copy? = withContext(Dispatchers.IO) {
        val old = cached(path)
        val f = file(path)
        val tag = f?.let { runCatching { File(it.path + ".etag").readText() }.getOrNull() }
        runCatching {
            val conn = URL(base + path).openConnection() as HttpURLConnection
            try {
                conn.useCaches = false
                conn.connectTimeout = TIMEOUT_MS
                conn.readTimeout = TIMEOUT_MS
                if (old != null && tag != null) conn.setRequestProperty("If-None-Match", tag)
                val now = System.currentTimeMillis()
                when (conn.responseCode) {
                    304 -> old?.let { f?.setLastModified(now); Copy(it.text, now) }
                    200 -> {
                        val text = conn.inputStream.bufferedReader().use { it.readText() }
                        if (f != null) {
                            f.parentFile?.mkdirs()
                            val tmp = File(f.path + ".tmp")
                            tmp.writeText(text)
                            tmp.renameTo(f)
                            conn.getHeaderField("ETag")?.let { File(f.path + ".etag").writeText(it) }
                        }
                        Copy(text, now)
                    }
                    else -> null
                }
            } finally {
                conn.disconnect()
            }
        }.getOrNull()
    }

    /** The cached copy at once if there is one, else a fetch: for a screen that can't draw without the file. */
    suspend fun load(path: String): Copy? = cached(path) ?: refresh(path)
}
