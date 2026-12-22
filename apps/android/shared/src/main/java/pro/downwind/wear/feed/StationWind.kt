package pro.downwind.wear.feed

import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.temporal.ChronoField
import java.util.Locale
import kotlin.math.abs

// The wind station's readings for a run's day (published
// wind/site=SITE/day=YYYY-MM-DD/data.csv) and the wind at any moment of the
// run, interpolated between the readings either side of it. Mirrors
// web/lib/components/wind-at.js (dwp #115) and StationWind.swift: speeds
// linearly, direction the short way round, nothing across a gap.

/** Epoch seconds, knots, degrees the wind comes from; approx: interpolated or held, shown with ≈. */
data class WindReading(
    val t: Double,
    val wavg: Double?,
    val wgust: Double?,
    val wlull: Double?,
    val wdir: Double?,
    val approx: Boolean = false,
) {
    /** "19g27 kn 356°", null without speeds. */
    val short: String?
        get() {
            val a = wavg ?: return null
            val g = wgust ?: return null
            return String.format(Locale.US, "%.0fg%.0f kn", a, g) + (wdir?.let { " ${Math.round(it) % 360}°" } ?: "")
        }
}

object StationWind {
    /** A reading further than this (s) from the moment asked about is a hole in the record. */
    const val MAX_GAP = 30.0 * 60

    /** Holding the nearest reading past either end is "read", not ≈, while it's this fresh. */
    const val HELD_EXACT = 5.0 * 60

    /** Where the wind files are; a SiteFiles with this base caches them apart from runs/. */
    const val BASE = "https://d2qwe1xndvncw9.cloudfront.net/wind/"

    /** The station for a run's region (data.js fetchWind), null where there is none. */
    fun site(region: String): String? = when (region) {
        "Kihei" -> "kihei"
        "Maui North Shore" -> "hookipa"
        else -> null
    }

    fun path(site: String, day: String) = "site=$site/day=$day/data.csv"

    private val dayF = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US).withZone(ZoneId.of("Pacific/Honolulu"))

    /** The HST day a run starting at t is filed under. */
    fun day(t: Double): String = dayF.format(Instant.ofEpochMilli((t * 1000).toLong()))

    private val tsF = DateTimeFormatterBuilder()
        .appendPattern("yyyy-MM-dd HH:mm:ss")
        .optionalStart().appendFraction(ChronoField.NANO_OF_SECOND, 0, 9, true).optionalEnd()
        .appendPattern("[XXX][X]")
        .toFormatter(Locale.US)

    /** A published timestamp like "2026-12-21 00:04:10.035-10", as epoch seconds. */
    fun epoch(ts: String): Double? = runCatching { OffsetDateTime.parse(ts, tsF).toInstant().toEpochMilli() / 1000.0 }.getOrNull()

    /** The day's readings in time order: ts like "2026-12-21 00:04:10.035-10". */
    fun fromCsv(csv: String): List<WindReading> {
        val rows = Csv.parse(csv)
        val col = Columns(rows.firstOrNull() ?: return emptyList())
        return rows.drop(1).mapNotNull { row ->
            val ts = col.text(row, "ts") ?: return@mapNotNull null
            val t = epoch(ts) ?: return@mapNotNull null
            WindReading(t, col.num(row, "wavg"), col.num(row, "wgust"), col.num(row, "wlull"), col.num(row, "wdir"))
        }.sortedBy { it.t }
    }

    /** The wind at t (epoch seconds), or null with no reading near enough. */
    fun at(t: Double, wind: List<WindReading>): WindReading? {
        if (wind.isEmpty() || !t.isFinite()) return null
        var lo = 0
        var hi = wind.size
        while (lo < hi) {
            val mid = (lo + hi) / 2
            if (wind[mid].t <= t) lo = mid + 1 else hi = mid
        }
        if (lo == 0 || lo == wind.size) {
            val a = wind[if (lo == 0) 0 else wind.size - 1]
            val away = abs(a.t - t)
            if (away > MAX_GAP) return null
            return a.copy(approx = away > HELD_EXACT)
        }
        val a = wind[lo - 1]
        val b = wind[lo]
        if (b.t - a.t > MAX_GAP) return null
        if (t == a.t) return a
        val f = (t - a.t) / (b.t - a.t)
        fun num(x: Double?, y: Double?) = if (x == null || y == null) null else x + (y - x) * f
        val dir = if (a.wdir == null || b.wdir == null) null else {
            val delta = (((b.wdir - a.wdir) % 360) + 540) % 360 - 180
            (a.wdir + delta * f + 360) % 360
        }
        return WindReading(t, num(a.wavg, b.wavg), num(a.wgust, b.wgust), num(a.wlull, b.wlull), dir, approx = true)
    }
}
