package pro.downwind.wear.feed

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.roundToInt

/** Fetches the watch files from the CDN in front of the bucket. */
object FeedClient {
    const val BASE = "https://d2qwe1xndvncw9.cloudfront.net/live/watch/"

    val json = Json {
        ignoreUnknownKeys = true
        // A class or spot the app doesn't know yet reads as none, not a failure.
        coerceInputValues = true
    }

    fun decode(text: String): SpotFeed = json.decodeFromString(SpotFeed.serializer(), text)

    fun decodeSummary(text: String): Summary = json.decodeFromString(Summary.serializer(), text)

    fun decodeBuoys(text: String): BuoysFeed = json.decodeFromString(BuoysFeed.serializer(), text)

    /** Short, so a server that's down costs a few seconds, not a stuck screen. */
    const val TIMEOUT_MS = 4_000

    suspend fun spot(spot: Spot): SpotFeed = decode(get(spot.file + ".json"))

    suspend fun summary(): Summary = decodeSummary(get("summary.json"))

    /** The raw file, for FeedCache to keep on disk. */
    suspend fun get(name: String): String = withContext(Dispatchers.IO) {
        val conn = URL(BASE + name).openConnection() as HttpURLConnection
        try {
            conn.useCaches = false
            conn.connectTimeout = TIMEOUT_MS
            conn.readTimeout = TIMEOUT_MS
            val code = conn.responseCode
            if (code != 200) throw FeedError("HTTP $code")
            conn.inputStream.bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }
}

class FeedError(message: String) : Exception(message)

/**
 * The last good feed per spot, shared by the app, its tiles and its
 * complications (all one process), so they don't each fetch the same file
 * within a minute. Also kept on disk (attach(), from DwpApp), so a fresh
 * start shows the last good data at once, with its age, while it fetches.
 */
object FeedCache {
    private val feeds = ConcurrentHashMap<Spot, Pair<Instant, SpotFeed>>()
    @Volatile private var dir: File? = null

    /** Load what the last run saved and keep saving there. */
    fun attach(cacheDir: File) {
        val d = File(cacheDir, "feed").apply { mkdirs() }
        dir = d
        for (spot in Spot.entries) {
            val f = File(d, spot.file + ".json")
            runCatching { feeds.putIfAbsent(spot, Instant.ofEpochMilli(f.lastModified()) to FeedClient.decode(f.readText())) }
        }
        val f = File(d, "summary.json")
        runCatching { if (summary == null) summary = Instant.ofEpochMilli(f.lastModified()) to FeedClient.decodeSummary(f.readText()) }
        val b = File(d, "buoys.json")
        runCatching { if (buoys == null) buoys = Instant.ofEpochMilli(b.lastModified()) to FeedClient.decodeBuoys(b.readText()) }
    }

    private fun keep(name: String, text: String) {
        val d = dir ?: return
        runCatching {
            val tmp = File(d, "$name.tmp")
            tmp.writeText(text)
            tmp.renameTo(File(d, name))
        }
    }

    suspend fun fetch(spot: Spot): SpotFeed {
        val text = FeedClient.get(spot.file + ".json")
        val feed = FeedClient.decode(text)
        feeds[spot] = Instant.now() to feed
        withContext(Dispatchers.IO) { keep(spot.file + ".json", text) }
        return feed
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** How long a tile or complication waits on a fetch when it has something to show. */
    private const val QUICK_MS = 1_500L

    /**
     * A fresh fetch, but with a last good one in hand only a short wait for
     * it: past that the old one (its age shows) and the fetch finishes in the
     * background for next time. With nothing in hand, the fetch's own short
     * timeouts bound the wait.
     */
    private suspend fun <T> quick(cached: T?, get: suspend () -> T): T? {
        val job = scope.async { runCatching { get() }.getOrNull() }
        if (cached == null) return job.await()
        return withTimeoutOrNull(QUICK_MS) { job.await() } ?: cached
    }

    /**
     * One fetched in the last minute, else a fresh fetch (see quick()); if
     * that fails, the last good one. With fetch false, only what's already here.
     */
    suspend fun recent(spot: Spot, maxAge: Duration = Duration.ofMinutes(1), fetch: Boolean = true): SpotFeed? {
        feeds[spot]?.let { (at, feed) ->
            if (!fetch || Duration.between(at, Instant.now()) < maxAge) return feed
        }
        if (!fetch) return null
        return quick(feeds[spot]?.second) { fetch(spot) } ?: feeds[spot]?.second
    }

    fun all(): Map<Spot, SpotFeed> = feeds.mapValues { it.value.second }

    @Volatile private var summary: Pair<Instant, Summary>? = null

    suspend fun fetchSummary(): Summary {
        val text = FeedClient.get("summary.json")
        val s = FeedClient.decodeSummary(text)
        summary = Instant.now() to s
        withContext(Dispatchers.IO) { keep("summary.json", text) }
        return s
    }

    /** Like recent(), for summary.json. */
    suspend fun recentSummary(maxAge: Duration = Duration.ofMinutes(1), fetch: Boolean = true): Summary? {
        summary?.let { (at, s) -> if (!fetch || Duration.between(at, Instant.now()) < maxAge) return s }
        if (!fetch) return null
        return quick(summary?.second) { fetchSummary() } ?: summary?.second
    }

    fun lastSummary(): Summary? = summary?.second

    @Volatile private var buoys: Pair<Instant, BuoysFeed>? = null

    suspend fun fetchBuoys(): BuoysFeed {
        val text = FeedClient.get("buoys.json")
        val b = FeedClient.decodeBuoys(text)
        buoys = Instant.now() to b
        withContext(Dispatchers.IO) { keep("buoys.json", text) }
        return b
    }

    /**
     * Like recent(), for buoys.json; buoys report every 30-60 min, so five
     * minutes old is recent enough.
     */
    suspend fun recentBuoys(maxAge: Duration = Duration.ofMinutes(5), fetch: Boolean = true): BuoysFeed? {
        buoys?.let { (at, b) -> if (!fetch || Duration.between(at, Instant.now()) < maxAge) return b }
        if (!fetch) return null
        return quick(buoys?.second) { fetchBuoys() } ?: buoys?.second
    }

    fun lastBuoys(): BuoysFeed? = buoys?.second
}

// Times

object FeedTime {
    val hawaii: ZoneId = ZoneId.of("Pacific/Honolulu")
    private val clockFormat: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm").withZone(hawaii)

    /**
     * A feed stamp ("2026-11-30T09:50:37-10:00") as an Instant. Pages read
     * these on every draw, so the feed's own shape is read by hand (the
     * java.time parser is slow on a watch); anything else goes to it.
     */
    fun instant(s: String?): Instant? {
        if (s == null) return null
        return fast(s) ?: runCatching { OffsetDateTime.parse(s).toInstant() }.getOrNull()
    }

    /** "2026-11-30T09:50:37-10:00", "…+00:00" or "…Z", else null. */
    internal fun fast(s: String): Instant? {
        val zulu = s.length == 20 && s[19] == 'Z'
        if (s.length != 25 && !zulu) return null
        if (s[4] != '-' || s[7] != '-' || s[10] != 'T' || s[13] != ':' || s[16] != ':') return null
        fun n(from: Int, to: Int): Int {
            var v = 0
            for (i in from until to) {
                val c = s[i]
                if (c !in '0'..'9') return -1
                v = v * 10 + (c - '0')
            }
            return v
        }
        val y = n(0, 4); val mo = n(5, 7); val d = n(8, 10)
        val h = n(11, 13); val mi = n(14, 16); val sec = n(17, 19)
        if (y < 0 || mo !in 1..12 || d !in 1..31 || h !in 0..23 || mi !in 0..59 || sec !in 0..59) return null
        var offset = 0
        if (!zulu) {
            val sign = when (s[19]) { '+' -> 1; '-' -> -1; else -> return null }
            if (s[22] != ':') return null
            val oh = n(20, 22); val om = n(23, 25)
            if (oh !in 0..18 || om !in 0..59) return null
            offset = sign * (oh * 3600 + om * 60)
        }
        val day = runCatching { LocalDate.of(y, mo, d) }.getOrNull() ?: return null
        return Instant.ofEpochSecond(day.toEpochDay() * 86_400 + h * 3600 + mi * 60 + sec - offset)
    }

    /**
     * "14:00", Hawaii time, on the person's clock ("2:00 PM" on 12-hour,
     * dwp #255). On 24-hour, a Hawaii stamp's own digits, when it is one.
     */
    fun clock(s: String): String {
        if (Units.current.clock == "12") return instant(s)?.let { Units.current.clock(it.epochSecond.toDouble()) } ?: ""
        if (s.length == 25 && s.endsWith("-10:00") && s[10] == 'T' && s[13] == ':') return s.substring(11, 16)
        return instant(s)?.let { clockFormat.format(it) } ?: ""
    }

    /** "Tue" for a "2026-12-01" day, or "Today". */
    fun weekday(day: String, now: Instant = Instant.now()): String {
        val d = runCatching { LocalDate.parse(day) }.getOrNull() ?: return day
        if (d == now.atZone(hawaii).toLocalDate()) return "Today"
        return d.dayOfWeek.getDisplayName(TextStyle.SHORT, Locale.US)
    }
}

// Staleness

/**
 * How fresh a reading is, by the same rule as the hub's "● live": under 15
 * minutes is live, under an hour is stale (greyed), older is gone.
 */
enum class Freshness {
    LIVE, STALE, GONE;

    companion object {
        val LIVE_FOR: Duration = Duration.ofMinutes(15)
        val STALE_FOR: Duration = Duration.ofMinutes(60)

        fun of(stamp: String?, now: Instant = Instant.now()): Freshness {
            val t = FeedTime.instant(stamp) ?: return GONE
            val age = Duration.between(t, now)
            return when {
                age < LIVE_FOR -> LIVE
                age < STALE_FOR -> STALE
                else -> GONE
            }
        }

        fun minutes(stamp: String?, now: Instant = Instant.now()): Int? {
            val t = FeedTime.instant(stamp) ?: return null
            return maxOf(0L, Duration.between(t, now).toMinutes()).toInt()
        }

        /** "just now", "4 min ago", "1 h 5 min ago". */
        fun ago(stamp: String?, now: Instant = Instant.now()): String {
            val m = minutes(stamp, now) ?: return "no time"
            return when {
                m < 1 -> "just now"
                m < 60 -> "$m min ago"
                m % 60 == 0 -> "${m / 60} h ago"
                else -> "${m / 60} h ${m % 60} min ago"
            }
        }

        /** "4 min ago · 11:38", the age and the reading's HST time. */
        fun agoAndClock(stamp: String, now: Instant = Instant.now()): String =
            "${ago(stamp, now)} · ${FeedTime.clock(stamp)}"
    }
}

/** Seconds since a stamp, or null. */
fun ageOf(stamp: String?, now: Instant): Duration? = FeedTime.instant(stamp)?.let { Duration.between(it, now) }

// Directions

object Compass {
    private val points = listOf(
        "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
        "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW",
    )

    private fun norm(deg: Int): Double = ((deg % 360 + 360) % 360).toDouble()

    /** "NNE" for 22°. */
    fun name(deg: Int): String = points[(norm(deg) / 22.5).roundToInt() % 16]

    /** An arrow for where the wind blows to (downwind), for inline text. */
    fun downwindArrow(deg: Int): String {
        val arrows = listOf("↓", "↙", "←", "↖", "↑", "↗", "→", "↘")
        return arrows[(norm(deg) / 45).roundToInt() % 8]
    }
}

/**
 * Wind in knots as the person reads it (dwp #255): "17" knots, "20" mph,
 * "8.7" m/s; or "–". [windUnit] is its label.
 */
fun kn(v: Double?): String = v?.let { Units.current.windNum(it) } ?: "–"

/** The person's wind unit: "kn", "mph", "km/h" or "m/s". */
fun windUnit(): String = Units.current.windLabel

/** Average and gust as the site writes wind: "14g20", or "14" without a gust. */
fun knGust(avg: Double?, gust: Double?): String = kn(avg) + (gust?.let { "g${kn(it)}" } ?: "")

/** One decimal: "1.5". */
fun one(v: Double): String = String.format(Locale.US, "%.1f", v)

/** "3.4" for −3.4. */
fun oneAbs(v: Double): String = one(abs(v))
