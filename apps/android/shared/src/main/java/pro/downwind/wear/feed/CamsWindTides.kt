package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.PI
import kotlin.math.acos
import kotlin.math.cos

// The conditions pages' cams, wind history and tides on the phone (dwp
// #109): the same files the site reads (cam_motion and cam_images per day,
// the wind stations' days, NOAA's highs and lows), and the site's rules
// for reading them (tides.js, wind-quality.json). Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/CamsWindTides.swift.

object ConditionsFiles {
    /** The CDN's root: cam_motion/, cam_images/ and the images (their keys). */
    const val ROOT = "https://d2qwe1xndvncw9.cloudfront.net/"
    /** wind-quality.json's folder, read where Node-RED reads it so there's one copy. */
    const val QUALITY_BASE = "https://raw.githubusercontent.com/dustin/dwp/main/web/lib/data/"
    const val QUALITY = "wind-quality.json"

    fun camMotion(site: String, day: String) = "cam_motion/site=$site/day=$day/data.csv"
    fun camImages(site: String, day: String) = "cam_images/site=$site/day=$day/data.csv"
}

/** A cam on a spot's page, as the site's pages list them (kihei.md, maliko.md). */
data class CamSite(
    val site: String,
    val name: String,
    /** Which image to show: "flow" (motion arrows) for the motion cams, a crop for the panorama. */
    val kinds: List<String>,
    /** Where dx < 0 and > 0 go; null for pictures only. */
    val left: String? = null,
    val right: String? = null,
    /** Known ranges of dx and what they mean for a run (Wailea only); empty elsewhere. */
    val bands: List<CamBand> = emptyList(),
    /** The cam's own live page, as the site's pages link it (kihei.md, maliko.md). */
    val url: String? = null,
) {
    companion object {
        private const val MAKENA = "toward Mākena"
        private const val KIHEI = "toward Kīhei"

        /** The cam a spot's Cams page opens on (Wailea for Kīhei: it shows the finish). */
        fun preferred(spot: Spot): String = when (spot) {
            Spot.KIHEI -> "wailea"
            Spot.MALIKO -> "kahului_harbor"
        }

        fun of(spot: Spot): List<CamSite> = when (spot) {
            Spot.KIHEI -> listOf(
                CamSite("ulua", "Ulua", listOf("flow", "frame"), MAKENA, KIHEI, url = "https://www.ozolio.com/explore/GQRS00000091"),
                CamSite("wailea", "Wailea", listOf("flow", "frame"), MAKENA, KIHEI, CamBand.WAILEA, "https://www.grandwailea.com/grand-wailea-maui-webcam"),
                CamSite("poolenalena", "Poʻolenalena", listOf("flow", "frame"), "offshore", "inshore", url = "https://makenasurf.org/makena-surf-beach-camera/"),
                CamSite("wailea_pano", "Hillside", listOf("kihei", "wailea", "makena"), url = "https://alertwest.live/cam-console/15812"),
            )
            Spot.MALIKO -> listOf(CamSite("kahului_harbor", "Kahului Harbor", listOf("flow", "frame"), "left", "right", url = "https://www.surfline.com/surf-report/kahului-harbor/5842041f4e65fad6a7708de6"))
        }
    }
}

/** A range of a cam's dx (px/s), from [lo] (exclusive) to [hi] (inclusive), and what it means for a run. */
data class CamBand(val lo: Double, val hi: Double, val label: String, val color: String, val opacity: Double) {
    fun contains(dx: Double) = dx > lo && dx <= hi

    companion object {
        /**
         * The run rating's Wailea cam thresholds (live/rating finish(): CARRY_DX, LIVE_DX, LEFT_DX, STRONG_DX, UP_DX).
         * Mirrors CamBand.wailea (Swift) and WAILEA_BANDS (web/hub/kihei.md).
         */
        val WAILEA = listOf(
            CamBand(Double.NEGATIVE_INFINITY, -6.0, "Carries strongly", "#15803d", 0.35),
            CamBand(-6.0, -2.0, "Carries", "#22c55e", 0.25),
            CamBand(-2.0, -1.5, "Carries if Wailea has wind", "#86efac", 0.3),
            CamBand(-1.5, -1.0, "Doubtful", "#facc15", 0.25),
            CamBand(-1.0, 0.0, "Dies", "#9ca3af", 0.12),
            CamBand(0.0, Double.POSITIVE_INFINITY, "Opposed (up the coast)", "#ef4444", 0.1),
        )
    }
}

/** One moment of a cam: its pictures (kind → URL) and, for a motion cam, the water's reading. */
data class CamShot(
    val t: Double,
    val images: Map<String, String> = emptyMap(),
    /** px/s, < 0 toward left; null when it wasn't measured. */
    val dx: Double? = null,
    val share: Double? = null,
    val whitecaps: Int? = null,
    /** Why it wasn't measured, if it wasn't. */
    val skipped: String? = null,
) {
    companion object {
        /** A day's cam_motion (may be empty, for pictures only) and cam_images, oldest first. */
        fun day(motion: String, images: String): List<CamShot> {
            val shots = sortedMapOf<Double, CamShot>()
            Csv.parse(motion).let { rows ->
                val head = rows.firstOrNull() ?: return@let
                val col = Columns(head)
                for (row in rows.drop(1)) {
                    val t = col.text(row, "ts")?.let { StationWind.epoch(it) } ?: continue
                    val dx = col.num(row, "dx")
                    val skipped = col.text(row, "skipped")
                    shots[t] = CamShot(t, emptyMap(), if (skipped == null) dx else null,
                        dx?.let { col.num(row, if (it < 0) "left" else "right") }, col.num(row, "whitecaps")?.toInt(), skipped)
                }
            }
            Csv.parse(images).let { rows ->
                val head = rows.firstOrNull() ?: return@let
                val col = Columns(head)
                for (row in rows.drop(1)) {
                    val t = col.text(row, "ts")?.let { StationWind.epoch(it) } ?: continue
                    val kind = col.text(row, "kind") ?: continue
                    val key = col.text(row, "key") ?: continue
                    val s = shots[t] ?: CamShot(t)
                    shots[t] = s.copy(images = s.images + (kind to ConditionsFiles.ROOT + key))
                }
            }
            return shots.values.toList()
        }
    }
}

/** wind-quality.json: each station's good-wind ranges (degrees, clockwise, inclusive) and floor (kn). */
data class WindQuality(val colors: Map<String, String>, val stations: Map<String, Station>) {
    data class Range(val from: Double, val to: Double, val cls: String)
    data class Station(val floor: Double?, val ranges: List<Range>)

    /** The class of a direction at a station: the first range holding it (wrapping through north), else "nogo". */
    fun cls(site: String, dir: Double): String? {
        val s = stations[site] ?: return null
        val d = ((dir % 360) + 360) % 360
        return s.ranges.firstOrNull { r -> if (r.from <= r.to) d >= r.from && d <= r.to else d >= r.from || d <= r.to }?.cls ?: "nogo"
    }

    companion object {
        fun fromJson(text: String): WindQuality? = runCatching {
            val o = FeedClient.json.parseToJsonElement(text).jsonObject
            val st = o["stations"] as? JsonObject ?: return null
            val classes = o["classes"] as? JsonObject
            WindQuality(
                colors = classes?.entries?.mapNotNull { (k, v) -> ((v as? JsonObject)?.get("color") as? JsonPrimitive)?.contentOrNull?.let { k to it } }?.toMap() ?: emptyMap(),
                stations = st.entries.mapNotNull { (k, v) ->
                    val s = v as? JsonObject ?: return@mapNotNull null
                    k to Station((s["floor"] as? JsonPrimitive)?.doubleOrNull, (s["ranges"] as? JsonArray)?.mapNotNull { re ->
                        val r = re as? JsonObject ?: return@mapNotNull null
                        val f = (r["from"] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                        val t = (r["to"] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                        val c = (r["class"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                        Range(f, t, c)
                    } ?: emptyList())
                }.toMap(),
            )
        }.getOrNull()
    }
}

/** The wind history page's stations and how far back it looks. */
object WindHistory {
    enum class Span(val label: String) { SIX_HOURS("6 h"), TODAY("Today"), THREE_DAYS("3 days") }

    /** A station's newest reading older than this (s) no longer shows as current. */
    const val STALE_AFTER = 15 * 60.0

    /** How old a reading is, for people: "8 min", "1 h 21 min", "3 h". */
    fun age(seconds: Double): String {
        val m = maxOf(0, Math.floor(seconds / 60).toInt())
        if (m < 60) return "$m min"
        return if (m % 60 == 0) "${m / 60} h" else "${m / 60} h ${m % 60} min"
    }

    /** Epoch s as an HST 24-hour clock, "09:26" (Hawaii has no DST). */
    fun clock(t: Double): String {
        val m = (Math.floorMod(Math.floor(t).toLong() - 10 * 3600, 86400L) / 60).toInt()
        return String.format(java.util.Locale.US, "%02d:%02d", m / 60, m % 60)
    }

    data class Window(val from: Double, val to: Double, val days: List<String>)

    /** (site, name) for a spot's page, top of the run first. */
    fun stations(spot: Spot): List<Pair<String, String>> = when (spot) {
        Spot.KIHEI -> listOf("kihei" to "Kīhei station", "wailea" to "Wailea")
        Spot.MALIKO -> listOf("hookipa" to "Hoʻokipa", "kanaha" to "Kanaha")
    }

    /** The window (epoch s) and the HST days it covers, oldest first. */
    fun window(span: Span, now: Double): Window {
        val today = Instant.ofEpochMilli((now * 1000).toLong()).atZone(FeedTime.hawaii).toLocalDate()
        val midnight = today.atStartOfDay(FeedTime.hawaii).toEpochSecond().toDouble()
        val from = when (span) {
            Span.SIX_HOURS -> now - 6 * 3600
            Span.TODAY -> midnight
            Span.THREE_DAYS -> today.minusDays(2).atStartOfDay(FeedTime.hawaii).toEpochSecond().toDouble()
        }
        val days = mutableListOf<String>()
        var d = from
        while (d <= now) {
            val k = StationWind.day(d)
            if (days.lastOrNull() != k) days.add(k)
            d += 3600
        }
        val last = StationWind.day(now)
        if (days.lastOrNull() != last) days.add(last)
        return Window(from, now, days)
    }

    /** One forecast hour on the wind page (epoch s). */
    data class ForecastPoint(val t: Double, val avg: Double, val dir: Double, val cls: WindClass?)

    /** An arrow slot: the station's reading up to now, the forecast after (cls is the forecast's; null for a reading, which the page classes). */
    data class Arrow(val t: Double, val dir: Double, val cls: WindClass?, val forecast: Boolean)

    /**
     * Where the window ends with the forecast shown: 6 h ahead for 6 h,
     * sunset (and a half hour) for Today, the end of the third day ahead for
     * 3 days. Never before now.
     */
    fun ahead(span: Span, now: Double, sunset: Double?): Double = when (span) {
        Span.SIX_HOURS -> now + 6 * 3600
        Span.TODAY -> maxOf(now, (sunset ?: now) + 1800)
        Span.THREE_DAYS -> Instant.ofEpochMilli((now * 1000).toLong()).atZone(FeedTime.hawaii).toLocalDate()
            .plusDays(4).atStartOfDay(FeedTime.hawaii).toEpochSecond().toDouble()
    }

    /** The forecast's hours (today's and the coming days', daylight only) after now and up to [to], oldest first. */
    fun forecastPoints(fc: Forecast?, now: Double, to: Double): List<ForecastPoint> {
        if (fc == null) return emptyList()
        return (fc.hours + (fc.days ?: emptyList()).flatMap { it.hours }).mapNotNull { h ->
            val t = FeedTime.instant(h.ts)?.epochSecond?.toDouble() ?: return@mapNotNull null
            if (t < now - 1800 || t > to) null else ForecastPoint(t, h.avg, h.dir.toDouble(), h.windClass)
        }.distinctBy { it.t }.sortedBy { it.t }
    }

    /** Runs of forecast hours with no night gap inside, each drawn as its own line. */
    fun segments(ps: List<ForecastPoint>): List<List<ForecastPoint>> {
        val out = mutableListOf<MutableList<ForecastPoint>>()
        for (p in ps) {
            val last = out.lastOrNull()?.lastOrNull()
            if (last != null && p.t - last.t <= 1.5 * 3600) out.last().add(p) else out.add(mutableListOf(p))
        }
        return out
    }

    /** One arrow slot every [every] hours across the window; null where there's neither reading nor forecast, so slots stay evenly spaced in time. */
    fun arrows(rs: List<WindReading>, fc: List<ForecastPoint>, from: Double, to: Double, now: Double, every: Int): List<Arrow?> {
        val out = mutableListOf<Arrow?>()
        var h = Math.ceil(from / 3600) * 3600
        while (h <= to) {
            out.add(
                if (h <= now) StationWind.at(h, rs)?.wdir?.let { Arrow(h, it, null, false) }
                else fc.firstOrNull { Math.abs(it.t - h) < 1800 }?.let { Arrow(h, it.dir, it.cls, true) }
            )
            h += every * 3600.0
        }
        return out
    }

    /** Time labels under a wind chart: every 3 hours ("09") up to a day and a half, else each day at midnight ("Mon"). */
    fun ticks(from: Double, to: Double): List<Pair<Double, String>> {
        val z = FeedTime.hawaii
        val start = Instant.ofEpochMilli((from * 1000).toLong()).atZone(z)
        val out = mutableListOf<Pair<Double, String>>()
        if (to - from <= 36 * 3600) {
            var t = start.toLocalDate().atStartOfDay(z)
            while (t.toEpochSecond() <= to) {
                val e = t.toEpochSecond().toDouble()
                if (e >= from) out.add(e to String.format(Locale.US, "%02d", t.hour))
                t = t.plusHours(3)
            }
        } else {
            var d = start.toLocalDate().plusDays(1)
            while (d.atStartOfDay(z).toEpochSecond() <= to) {
                out.add(d.atStartOfDay(z).toEpochSecond().toDouble() to d.dayOfWeek.getDisplayName(java.time.format.TextStyle.SHORT, Locale.US))
                d = d.plusDays(1)
            }
        }
        return out
    }

    /** One reading an hour (at each hour mark) for the direction arrows. */
    fun hourly(rs: List<WindReading>, from: Double, to: Double): List<WindReading> {
        val out = mutableListOf<WindReading>()
        var h = Math.ceil(from / 3600) * 3600
        while (h <= to) {
            StationWind.at(h, rs)?.takeIf { it.wdir != null }?.let { out.add(WindReading(h, it.wavg, it.wgust, it.wlull, it.wdir)) }
            h += 3600
        }
        return out
    }
}

/** A tides page spot and NOAA station, as tides.js has them (testcases/tide-curve.json checks they match). */
data class TideSpot(val name: String, val region: String, val station: String, val enough: Double? = null) {
    companion object {
        val stations = mapOf(
            "kahului" to ("1615680" to "Kahului Harbor"),
            "kihei" to ("TPT2797" to "Kīhei (Maʻalaea Bay)"),
            "lahaina" to ("TPT2799" to "Lahaina"),
        )

        val all = listOf(
            TideSpot("Kaipukaihina", "Kīhei", "kihei", 1.5),
            TideSpot("Maʻalaea", "Kīhei", "kihei"),
            TideSpot("Ukumehame", "West Side", "kihei", 1.2),
            TideSpot("Guardrails", "West Side", "lahaina", 1.0),
            TideSpot("Kaʻa", "North Shore", "kahului"),
        )

        private val ymd = DateTimeFormatter.ofPattern("yyyyMMdd", Locale.US).withZone(ZoneOffset.UTC)

        /** NOAA's highs and lows for a station over [from, to] (epoch s) plus a day either side, in GMT. */
        fun noaaUrl(station: String, from: Double, to: Double): String? {
            val id = stations[station]?.first ?: return null
            fun day(t: Double) = ymd.format(Instant.ofEpochSecond(t.toLong()))
            return "https://api.tidesandcurrents.noaa.gov/api/prod/datagetter?product=predictions&station=$id" +
                "&begin_date=${day(from - 86400)}&end_date=${day(to + 86400)}&datum=MLLW&units=english" +
                "&time_zone=gmt&interval=hilo&format=json&application=dwp"
        }
    }
}

/** A high or low: epoch seconds, ft above MLLW. */
data class TideTurn(val t: Double, val ft: Double, val high: Boolean) {
    companion object {
        private val gmt = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.US)

        /** NOAA's JSON ({"predictions": [{"t": "2026-12-22 03:12", "v": "1.234", "type": "H"}]}), times in GMT. */
        fun noaa(text: String): List<TideTurn> = runCatching {
            val ps = FeedClient.json.parseToJsonElement(text).jsonObject["predictions"] as? JsonArray ?: return emptyList()
            ps.mapNotNull { pe ->
                val p = pe as? JsonObject ?: return@mapNotNull null
                val ts = (p["t"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                val v = (p["v"] as? JsonPrimitive)?.contentOrNull?.toDoubleOrNull() ?: return@mapNotNull null
                val t = runCatching { LocalDateTime.parse(ts, gmt).toEpochSecond(ZoneOffset.UTC).toDouble() }.getOrNull() ?: return@mapNotNull null
                TideTurn(t, v, (p["type"] as? JsonPrimitive)?.contentOrNull == "H")
            }
        }.getOrDefault(emptyList())
    }
}

/** The tide between NOAA's turns, as web/lib/components/tides.js reads it. */
object TideCurve {
    /** Height at t on NOAA's half-cosine between the turns either side; null outside them. */
    fun height(turns: List<TideTurn>, t: Double): Double? {
        val i = turns.indexOfFirst { it.t > t }
        if (i <= 0) return null
        val a = turns[i - 1]
        val b = turns[i]
        val f = (t - a.t) / (b.t - a.t)
        return a.ft + (b.ft - a.ft) * (1 - cos(PI * f)) / 2
    }

    /** When the curve crosses level, and whether it's rising then. */
    fun crossings(turns: List<TideTurn>, level: Double): List<Pair<Double, Boolean>> = turns.zipWithNext().mapNotNull { (a, b) ->
        if ((level - a.ft) * (level - b.ft) >= 0) return@mapNotNull null
        val f = acos(1 - 2 * (level - a.ft) / (b.ft - a.ft)) / PI
        (a.t + f * (b.t - a.t)) to (b.ft > a.ft)
    }

    /** Spans at or above level, clipped to [from, to]. */
    fun enoughSpans(turns: List<TideTurn>, level: Double, from: Double, to: Double): List<Pair<Double, Double>> {
        val spans = mutableListOf<Pair<Double, Double>>()
        var start: Double? = if ((height(turns, from) ?: Double.NEGATIVE_INFINITY) >= level) from else null
        for ((t, rising) in crossings(turns, level)) {
            if (rising) start = t
            else start?.let { spans.add(it to t); start = null }
        }
        start?.let { spans.add(it to to) }
        return spans.filter { it.second > from && it.first < to }.map { maxOf(it.first, from) to minOf(it.second, to) }
    }
}
