package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import java.time.Instant
import kotlin.math.roundToInt

// A swell forecast: the north shore's in live/watch/maliko.json, and each
// buoy's in live/watch/buoys.json (watch_feed.py swell_forecast, from
// live/swell-forecast: the PacIOOS wave models). Heights are open-water significant height in ft, periods s,
// directions degrees the swell comes from, times HST ISO. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/SwellForecast.swift.

@Serializable
data class SwellForecast(
    val updated: String,
    /** At or above this many ft is "big" (the heads-up's threshold); none away from the north shore. */
    val big: Double? = null,
    /** Where the model's point is: "off Pauwela", "at the buoy" (none in older feeds). */
    val where: String? = null,
    /** "PacIOOS WaveWatch III global" (none in older feeds). */
    val model: String? = null,
    /** Set while a big swell is on the way or here. */
    val headsUp: SwellHeadsUp? = null,
    /** Each Hawaiʻi day's biggest daylight hour. */
    val days: List<SwellDay> = emptyList(),
    /** Every 3 hours, for a chart. */
    val hours: List<SwellHour> = emptyList(),
) {
    /** The heads-up, unless it's over by `now`. */
    fun headsUp(now: Instant): SwellHeadsUp? =
        headsUp?.takeIf { h -> FeedTime.instant(h.to)?.isAfter(now) == true }
}

@Serializable
data class SwellHeadsUp(
    /** "Big NNW swell now, through at least Tue 08:00 (the forecast's end). New 23 s pulse ..." */
    val text: String,
    /** "Big NNW swell · Mon 15 ft @ 18 s" */
    val short: String,
    val from: String,
    val to: String,
    val through: Boolean? = null,
    val peak: SwellHour,
    /** Long-period forerunners of a new swell arriving. */
    val pulses: List<SwellHour>? = null,
)

@Serializable
data class SwellHour(val t: String, val hs: Double, val tp: Double, val dp: Double) {
    /** "15 ft @ 18 s" */
    val line: String get() = "${Units.current.heightWhole(hs)} @ ${tp.roundToInt()} s"
}

@Serializable
data class SwellDay(val day: String, val hs: Double, val tp: Double, val dp: Double)
