package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Duration
import java.time.Instant
import kotlin.math.PI
import kotlin.math.cos

// The live/watch/*.json files that dwp's live-wind writes (live/watch_feed.py),
// the same ones the Apple Watch reads (apps/apple/DwpFeed/Sources/DwpFeed/Models.swift).
// Times are HST ISO 8601 strings with their offset, speeds kn, directions
// degrees the wind comes from, ratings out of 10.

/** A watch spot: a file of its own under live/watch/. */
@Serializable
enum class Spot(val file: String, val label: String, val short: String) {
    @SerialName("kihei") KIHEI("kihei", "Kīhei", "KĪH"),
    @SerialName("maliko") MALIKO("maliko", "Maliko", "MAL"),
}

/** The good-wind class from web/lib/data/wind-quality.json. */
@Serializable
enum class WindClass(val label: String, val argb: Int) {
    @SerialName("magic") MAGIC("magic", 0xFF14B8A6.toInt()),
    @SerialName("good") GOOD("good", 0xFF3CA951.toInt()),
    @SerialName("hard") HARD("harder", 0xFFEFB118.toInt()),
    @SerialName("light") LIGHT("too light", 0xFF999999.toInt()),
    @SerialName("nogo") NOGO("no go", 0xFFE8453C.toInt());

    val rideable: Boolean get() = this == MAGIC || this == GOOD || this == HARD
}

/** Grey for a reading with no class. */
const val NO_CLASS_ARGB: Int = 0xFFAAAAAA.toInt()

fun WindClass?.argbOrGrey(): Int = this?.argb ?: NO_CLASS_ARGB

@Serializable
data class SpotFeed(
    val spot: Spot,
    val label: String,
    val updated: String,
    val stations: List<Station>,
    val rating: Rating? = null,
    val forecast: Forecast? = null,
    val tide: TideInfo? = null,
    val buoys: List<Buoy>? = null,
    /** Kīhei: the Wailea cam's water motion and vision read. */
    val water: Water? = null,
    /** Who's going, went and how it was, for today's runs (Runs.kt). */
    val counts: Counts? = null,
    /** NWS surf alerts in force for this spot (none in older feeds). */
    val alerts: List<SurfAlert>? = null,
    /** Maliko: the wave model's swell forecast off Pauwela (none in older feeds). */
    val swell: SwellForecast? = null,
    /** Maliko: the other stations' own forecasts by site (Kanaha; none in older feeds). */
    val stationForecasts: Map<String, Forecast>? = null,
) {
    /** The station that leads the page (Kīhei; Hoʻokipa), when it's reporting. */
    val lead: Station? get() = stations.firstOrNull()

    /** Alerts not yet over at `now`. */
    fun alerts(now: Instant): List<SurfAlert> =
        (alerts ?: emptyList()).filter { a -> a.ends?.let { FeedTime.instant(it) }?.isAfter(now) ?: true }
}

/** A National Weather Service surf alert (High Surf Advisory / Warning). */
@Serializable
data class SurfAlert(
    val event: String,
    val warning: Boolean? = null,
    val headline: String? = null,
    val what: String? = null,
    /** The full NWS text, paragraphs split by blank lines (null in older feeds). */
    val description: String? = null,
    val shores: List<String>? = null,
    /** When NWS issued it, HST ISO (null in older feeds). */
    val sent: String? = null,
    /** HST ISO, or null when open-ended. */
    val ends: String? = null,
    val url: String? = null,
) {
    /** "Issued 12-23 03:04 · NWS Honolulu", for the details popup. */
    fun issued(): String {
        val s = sent ?: return "NWS Honolulu"
        val d = FeedTime.instant(s) ?: return "NWS Honolulu"
        return "Issued " + RunClock.day(d).drop(5) + " " + FeedTime.clock(s) + " · NWS Honolulu"
    }

    /** The full text when the feed has it, else the WHAT paragraph. */
    fun details(): String? = description ?: what

    /**
     * "⚠ High Surf Advisory · north facing shores · until 18:00" (the date
     * too when it ends another day: "until 12-04 06:00").
     */
    /** Shores too: NWS often issues one advisory per shore set with the same end. */
    fun key(): String = listOf(event, shores.orEmpty().joinToString(","), ends.orEmpty(), headline.orEmpty()).joinToString("|")

    fun line(now: Instant): String {
        val parts = mutableListOf("⚠ $event")
        shores?.takeIf { it.isNotEmpty() }?.let { parts += it.joinToString(", ") }
        val e = ends
        val d = e?.let { FeedTime.instant(it) }
        if (e != null && d != null) {
            val day = RunClock.day(d)
            parts += "until " + (if (day == RunClock.day(now)) "" else day.drop(5) + " ") + FeedTime.clock(e)
        }
        return parts.joinToString(" · ")
    }
}

@Serializable
data class Station(
    val site: String,
    val label: String,
    val stamp: String,
    val age: Int = 0,
    val avg: Double,
    val gust: Double? = null,
    val lull: Double? = null,
    val dir: Int? = null,
    @SerialName("class") val windClass: WindClass? = null,
    /** 10-minute averages over the last hour, oldest first; null where there was no reading. */
    val trend: List<Double?> = emptyList(),
)

@Serializable
data class Rating(
    val stamp: String,
    val score: Int,
    val best: Boolean,
    val dark: Boolean,
    val rec: String,
)

@Serializable
data class Forecast(
    val sunrise: String,
    val sunset: String,
    val offset: Double = 0.0,
    val typicalError: Double,
    val hours: List<ForecastHour> = emptyList(),
    val window: RideWindow? = null,
    val afternoons: List<Afternoon> = emptyList(),
    /** The next few days, each with its daylight hours. */
    val days: List<ForecastDay>? = null,
)

@Serializable
data class ForecastDay(
    val day: String,
    val sunrise: String,
    val sunset: String,
    val hours: List<ForecastHour> = emptyList(),
    val window: RideWindow? = null,
    val afternoon: Afternoon? = null,
)

@Serializable
data class ForecastHour(
    val ts: String,
    val avg: Double,
    val dir: Int,
    @SerialName("class") val windClass: WindClass? = null,
)

@Serializable
data class RideWindow(
    val from: String,
    val to: String,
    val peak: Double,
    val peakAt: String,
)

@Serializable
data class Afternoon(
    val day: String,
    val avg: Double,
    val dir: Int,
    @SerialName("class") val windClass: WindClass? = null,
)

/** A high or low tide. */
@Serializable
data class Tide(
    val ts: String,
    /** "H" or "L". */
    val type: String,
    val ft: Double,
) {
    val high: Boolean get() = type == "H"
}

/** A spot's tide: NOAA predictions for its station, ft above MLLW. */
@Serializable
data class TideInfo(
    val spot: String,
    val station: String,
    /** The height and direction when the file was written. */
    val ft: Double,
    val rising: Boolean,
    /** The last turn before the file was written, and the next ones. */
    val prev: Tide? = null,
    val next: List<Tide> = emptyList(),
    /** The height the spot needs (Kaipukaihina), whether it has it, and when that changes. */
    val enough: Double? = null,
    val enoughNow: Boolean? = null,
    val enoughChange: String? = null,
) {
    data class Height(val ft: Double, val rising: Boolean)

    /**
     * The height at a moment, on a half-cosine between the turns either side
     * (as web/lib/components/tides.js does), and whether it's rising.
     */
    fun height(at: Instant): Height? {
        val turns = (listOfNotNull(prev) + next).mapNotNull { t -> FeedTime.instant(t.ts)?.let { it to t.ft } }
        for ((a, b) in turns.zipWithNext()) {
            if (a.first <= at && at <= b.first) {
                val span = Duration.between(a.first, b.first).toMillis().toDouble()
                val f = if (span == 0.0) 0.0 else Duration.between(a.first, at).toMillis() / span
                return Height(a.second + (b.second - a.second) * (1 - cos(PI * f)) / 2, b.second > a.second)
            }
        }
        return null
    }

    /** The turns still to come. */
    fun upcoming(after: Instant): List<Tide> = next.filter { (FeedTime.instant(it.ts) ?: Instant.MIN) > after }
}

/**
 * A cam's water: motion (px/s; dx < 0 toward Mākena, with a north run,
 * > 0 toward Kīhei, against it) and the latest vision read.
 */
@Serializable
data class Water(
    val site: String,
    val motion: Motion? = null,
    val read: Read? = null,
) {
    @Serializable
    data class Motion(
        val stamp: String,
        val skipped: String? = null,
        /** When the cam went down (its stream broke); the reading is then the last one measured before that. */
        val down: String? = null,
        val dx: Double? = null,
        val toward: String? = null,
        /** Percent of the moving water going that way. */
        val share: Int? = null,
        /** Fast enough toward Mākena that the finish usually carries (≤ −2 px/s). */
        val carries: Boolean? = null,
        /** Moving up the coast, against the run. */
        val opposed: Boolean? = null,
        val whitecaps: Int? = null,
    )

    @Serializable
    data class Read(
        val stamp: String,
        val sea: String? = null,
        val shorebreak: String? = null,
        val daylight: Boolean = false,
        val description: String? = null,
    )
}

/**
 * A buoy's latest report (feet, seconds, degrees it comes from): its dominant
 * swell, the reading's kJ and how that changed over 6 hours, and its top
 * swells; offline when it hasn't reported for 3 hours. buoys.json entries
 * also say where it is, the last 24 h of kJ and the latest spectrum.
 */
@Serializable
data class Buoy(
    val site: String,
    val label: String,
    val offline: Boolean,
    val stamp: String? = null,
    val heightFt: Double? = null,
    val period: Double? = null,
    val dir: Int? = null,
    /** Surfline-style kJ of the whole reading. */
    val kj: Int? = null,
    /** kJ about 6 h before the report. */
    val kjThen: Int? = null,
    /** "up", "down" or "steady" (a String, so a new word can't break the feed). */
    val trend: String? = null,
    val swells: List<Swell>? = null,
    val where: String? = null,
    val lat: Double? = null,
    val lon: Double? = null,
    val kjHistory: List<KJPoint>? = null,
    val spectrum: Spectrum? = null,
    /** The wave model's forecast at the buoy (none in older feeds, or when the model didn't answer). */
    val forecast: SwellForecast? = null,
) {
    val swellTrend: SwellTrend? get() = SwellTrend.entries.firstOrNull { it.key == trend }

    /** Over 3 hours since its last report, whatever the file said then. */
    fun isOffline(now: Instant): Boolean {
        val t = FeedTime.instant(stamp) ?: return true
        return offline || Duration.between(t, now) > Duration.ofHours(3)
    }

    /** The swells past the first (the first is the whole sea, as the dominant line shows it). */
    val otherSwells: List<Swell> get() = swells.orEmpty().drop(1)
}

/** Is the swell getting bigger: kJ now against 6 hours ago (within 15% is steady). */
enum class SwellTrend(val key: String, val arrow: String, val word: String) {
    UP("up", "↑", "building"),
    DOWN("down", "↓", "dropping"),
    STEADY("steady", "→", "steady"),
}

@Serializable
data class KJPoint(val stamp: String, val kj: Int)

/**
 * One spectrum reading: energy (m²/Hz) by frequency and the direction it
 * comes from, 0.04-0.35 Hz, lowest frequency (longest period) first.
 * bins are [frequency Hz, energy m²/Hz, direction degrees from].
 */
@Serializable
data class Spectrum(val stamp: String, val bins: List<List<Double>>) {
    data class Bin(val freq: Double, val energy: Double, val dir: Int)

    val parsed: List<Bin> get() = bins.filter { it.size >= 3 }.map { Bin(it[0], it[1], it[2].toInt()) }

    companion object {
        const val FREQ_LO = 0.04
        const val FREQ_HI = 0.35
    }
}

/** live/watch/buoys.json: every live buoy, the North Shore's first. */
@Serializable
data class BuoysFeed(val updated: String, val buoys: List<Buoy>) {
    fun buoy(site: String): Buoy? = buoys.firstOrNull { it.site == site }
}

@Serializable
data class Swell(
    val heightFt: Double,
    val period: Double,
    val dir: Int,
    /** This swell's share of the reading's kJ. */
    val kj: Int? = null,
)

/**
 * Today's pick, as the hub's Today's pick card makes it: the spot with the
 * most rideable hours left today, weighted by class. spot is null when
 * nothing's rideable (dark says whether the day is over).
 */
@Serializable
data class Pick(
    val stamp: String,
    val dark: Boolean = false,
    val spot: Spot? = null,
    val label: String? = null,
    val window: RideWindow? = null,
    val peakDir: Int? = null,
    val peakClass: WindClass? = null,
    /** The other spots, each with its own window (null when not rideable). */
    val others: List<PickOption> = emptyList(),
    /** Surf alerts on this spot's shores it was picked despite (none in older feeds). */
    val surf: List<String>? = null,
) {
    /** Whether it's for the Hawaii day `now` is in. */
    fun isToday(now: Instant): Boolean {
        val t = FeedTime.instant(stamp) ?: return false
        return t.atZone(FeedTime.hawaii).toLocalDate() == now.atZone(FeedTime.hawaii).toLocalDate()
    }
}

@Serializable
data class PickOption(
    val spot: Spot,
    val label: String,
    val window: RideWindow? = null,
    val peakDir: Int? = null,
    val peakClass: WindClass? = null,
    /** Surf alerts on its shores: often why it was passed over. */
    val surf: List<String>? = null,
)

/** summary.json: the parts the watch uses. */
@Serializable
data class Summary(
    val updated: String,
    /** The spot the live run rating calls the best bet, if either (check the rating's age). */
    val best: String? = null,
    /** Today's pick from the forecast. */
    val pick: Pick? = null,
) {
    /** Today's pick, when it's for today. */
    fun pickFor(now: Instant): Pick? = pick?.takeIf { it.isToday(now) }
}
