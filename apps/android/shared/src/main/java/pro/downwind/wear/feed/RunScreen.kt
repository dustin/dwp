package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import kotlin.math.roundToInt

// The run screen works like watch faces and complications: each page is a
// layout with slots, and each slot shows a field from the catalog. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/RunScreen.swift (the iPhone edits it for the
// Apple Watch; the Android phone edits it for Wear OS).

@Serializable
enum class Field(val label: String, val short: String) {
    @SerialName("duration") DURATION("Duration", "TIME"),
    @SerialName("clock") CLOCK("Time", "CLOCK"),
    @SerialName("heartRate") HEART_RATE("Heart rate", "HR"),
    @SerialName("speed") SPEED("Speed", "SPEED"),
    @SerialName("maxSpeed5") MAX_SPEED5("Max speed, 5 min", "MAX 5′"),
    @SerialName("bestSpeed") BEST_SPEED("Top speed", "TOP"),
    @SerialName("distance") DISTANCE("Distance", "DIST"),
    /** The wind station where the run starts, and the one where it ends (WindEnds). "wind" was Wind now. */
    @SerialName("wind") WIND_TOP("Wind top", "WIND TOP"),
    @SerialName("windEnd") WIND_END("Wind end", "WIND END"),
    /** Minutes to the destination at the speed they're closing on it, worked out on the device (Eta). */
    @SerialName("eta") ETA("Arrival", "ETA"),
    @SerialName("live") LIVE("Live", "LIVE"),
    @SerialName("gps") GPS("GPS", "GPS"),
    /** The nearest other rider out: arrow, distance, name, age (Nearby). */
    @SerialName("near") NEAR("Nearest rider", "NEAR"),
    /** One rider picked for the slot (Slot.rider), within reach of Nearby: arrow, distance, age, in their color. */
    @SerialName("rider") RIDER("A rider", "RIDER"),
    /**
     * The run's share of distance on foil and its paddle ups (both as db/run-stats.sql counts them,
     * FoilIslands), its average pace and average speed (distance over time, #102).
     */
    @SerialName("onFoil") ON_FOIL("On foil", "ON FOIL"),
    @SerialName("paddleUps") PADDLE_UPS("Paddle ups", "PADDLE UPS"),
    @SerialName("pace") PACE("Pace", "PACE"),
    @SerialName("avgSpeed") AVG_SPEED("Avg speed", "AVG SPEED"),
    /** The nearest coast of any island and the nearest beach, from the device's own last fix (Whereabouts, #119). */
    @SerialName("land") LAND("Land", "LAND"),
    @SerialName("beach") BEACH("Beach", "BEACH"),
    /** Where the run is on the route it picked up (#163, RouteTracker): a band between its edges, the way back when near or off. */
    @SerialName("route") ROUTE("Route", "ROUTE"),
    /** The last pin dropped this run (the stem button, #216), as A rider shows a rider: arrow, distance, how long ago. */
    @SerialName("pin") PIN("Last pin", "PIN");

    val isSpeed: Boolean get() = this == SPEED || this == MAX_SPEED5 || this == BEST_SPEED || this == AVG_SPEED
    /** Takes a distance unit (pace is per one of it). */
    val isDistance: Boolean get() = this == DISTANCE || this == PACE

    /** Whether it means anything for a run of this kind: On foil only with a foil, Paddle ups only on a foil downwind. */
    fun fits(foil: Boolean, downwind: Boolean): Boolean = when (this) {
        ON_FOIL -> foil
        PADDLE_UPS -> foil && downwind
        else -> true
    }

    /** What a slot shows in its place when it doesn't fit, so Default works for every activity with no blank slots. */
    val standIn: Field get() = when (this) {
        ON_FOIL -> AVG_SPEED
        PADDLE_UPS -> DISTANCE
        else -> this
    }
    /** Needs riders nearby (Nearby) while on screen. */
    val nearby: Boolean get() = this == NEAR || this == RIDER
    /** Where the rider is relative to the shore (Land, Beach): their arrows want the compass. */
    val place: Boolean get() = this == LAND || this == BEACH
}

@Serializable
enum class SpeedUnit(val label: String, private val perMs: Double) {
    @SerialName("kmh") KMH("km/h", 3.6),
    @SerialName("knots") KNOTS("kn", 3600 / 1852.0),
    @SerialName("mph") MPH("mph", 3600 / 1609.344),
    @SerialName("ms") MS("m/s", 1.0);

    fun fromMs(v: Double): Double = v * perMs
}

@Serializable
enum class DistanceUnit(val label: String, val meters: Double) {
    @SerialName("km") KM("km", 1000.0),
    @SerialName("nm") NM("nm", 1852.0),
    @SerialName("mi") MI("mi", 1609.344);

    fun fromM(m: Double): Double = m / meters
}

@Serializable
data class Slot(
    /** A field this app doesn't know (a newer phone's) decodes as the duration (recJson coerces it). */
    val field: Field = Field.DURATION,
    val speed: SpeedUnit? = null,
    val distance: DistanceUnit? = null,
    /** Field.RIDER: who (as the live feed names them). */
    val rider: String? = null,
)

@Serializable
enum class PageLayout(val slots: Int) {
    /**
     * One big number; two stacked; one big over two; a 2×2 grid; the radar of riders nearby (no slots);
     * one big over a pair over two small (hero: five numbers, no boxes).
     */
    @SerialName("one") ONE(1),
    @SerialName("two") TWO(2),
    @SerialName("three") THREE(3),
    @SerialName("four") FOUR(4),
    @SerialName("radar") RADAR(0),
    @SerialName("hero") HERO(5),
}

@Serializable
data class RunPage(val layout: PageLayout, val slots: List<Slot>) {
    /** Exactly as many slots as the layout has (new ones show duration). */
    /** The page for a run of this kind: each slot whose field doesn't fit shows its stand-in. */
    fun fitted(foil: Boolean, downwind: Boolean): RunPage =
        copy(slots = slots.map { if (it.field.fits(foil, downwind)) it else it.copy(field = it.field.standIn) })

    fun fit(): RunPage = copy(slots = slots.take(layout.slots) + List(maxOf(0, layout.slots - slots.size)) { Slot(Field.DURATION) })

    companion object {
        fun of(layout: PageLayout, vararg fields: Field) = RunPage(layout, fields.map { Slot(it) }).fit()
    }
}

@Serializable
data class RunScreen(
    /** The Default pages: every activity uses them until it has its own. */
    val pages: List<RunPage>,
    /** An activity's own pages (#102), by activity slug. Units, haptics and the rest stay shared. */
    val byActivity: Map<String, List<RunPage>> = emptyMap(),
    val maxHaptic: Boolean = false,
    /** km/h, bpm and the like beside the numbers; off makes the numbers bigger. Older setups decode with it on. */
    val showUnits: Boolean = true,
    /** Ask whether to stop once ashore at a beach after being out (#141, LandAsk). */
    val askOnLand: Boolean = true,
    /** Guide along a route the run picks up (#163, RouteTracker): screens, buzzes, and on the phone, speech. */
    val guideRoute: Boolean = true,
    /** The phone says the route cues aloud (to earbuds, or its speaker). */
    val routeSpoken: Boolean = true,
    /** Escorts whose hints show (#164, HintTracker), by who shares them (Escort.name); anyone else's are passed over. */
    val trustedEscorts: List<String> = emptyList(),
    /** Trust every escort shared by someone in the rider's crews, on top of [trustedEscorts] (Dustin 2026-12-24). Off until turned on. */
    val trustCrews: Boolean = false,
) {
    /** The pages a run of this activity shows: its own, else Default, with fields that don't fit swapped for stand-ins. */
    fun pagesFor(activity: Activity, downwind: Boolean): List<RunPage> {
        val foil = "foil" in activity.kinds
        return (byActivity[activity.slug]?.takeIf { it.isNotEmpty() } ?: pages).map { it.fitted(foil, downwind) }
    }

    /** The pages for a recording's header (null activity: a SUP foil; null downwind: a downwind). */
    fun pagesFor(slug: String?, downwind: Boolean?, list: List<Activity>): List<RunPage> =
        pagesFor(Activity.find(slug, list), downwind ?: true)

    companion object {
        /**
         * The fields the editor offers on pages for this activity (null: Default, which offers everything and
         * stands in where needed). Paddle ups need Downwind, picked at the start: offered on foil activities.
         */
        fun fields(activity: Activity?): List<Field> =
            if (activity == null) Field.entries else Field.entries.filter { it.fits("foil" in activity.kinds, true) }

        val standard = RunScreen(
            listOf(
                // Dustin's own pages (2026-12-05): time first with four more under it, then the radar.
                RunPage.of(PageLayout.HERO, Field.DURATION, Field.SPEED, Field.MAX_SPEED5, Field.HEART_RATE, Field.DISTANCE),
                RunPage.of(PageLayout.RADAR),
            ),
        )
    }
}

/** Everything a field can show, read at one moment. Times are epoch seconds. */
data class RunNow(
    val now: Double,
    val started: Double,
    val heartRate: Double? = null,
    val heartRateAt: Double? = null,
    val speed: Double? = null,     // m/s
    val max5: Double? = null,
    val best: Double? = null,
    val meters: Double = 0.0,
    /** The wind at the run's top and end stations (WindEnds.of). */
    val windTop: WindAt? = null,
    val windEnd: WindAt? = null,
    /** To the destination (Eta.of); null with no destination. */
    val eta: Eta? = null,
    val sharing: Boolean = true,
    val liveSentAt: Double? = null,
    val lastFixAt: Double? = null,
    val accuracy: Double? = null,
    val zone: ZoneId = ZoneId.systemDefault(),
    /** Other riders out, nearest first, and which way the watch faces (degrees from true north). */
    val nearby: List<OutRow> = emptyList(),
    /** Escorts nearby (#68), nearest first: on the radar, not in the Near field. */
    val escorts: List<EscortRow> = emptyList(),
    val heading: Double? = null,
    /** When riders nearby last came in (epoch seconds), and whether the last try failed. */
    val nearbyAt: Double? = null,
    val nearbyFailing: Boolean = false,
    /** Meters on foil and paddle ups so far (FoilIslands); null when not counted. */
    val onFoilMeters: Double? = null,
    val paddleUps: Int? = null,
    /** The nearest coast and beach from the last fix (Land, Beach); null before a fix. */
    val whereabouts: Whereabouts? = null,
    /** The route the run is on (Route field); null when none. */
    val route: RouteNow? = null,
    /** A trusted escort's hint showing (#164): in the Route field as an arrow. */
    val hint: HintNow? = null,
    /** Pins dropped this run, placed on the track (DroppedPin.placed): the radar, and the last in Last pin (#216). */
    val pins: List<DroppedPin> = emptyList(),
) {
    /** The run's average speed (m/s): distance over time, null before there's any of either. */
    val average: Double? get() = (now - started).takeIf { it >= 1 && meters > 0 }?.let { meters / it }
}

/** A field ready to draw: the number, its unit, and whether it's stale or a warning. */
data class FieldShown(
    val value: String,
    val unit: String = "",
    val dim: Boolean = false,
    val warn: Boolean = false,
    /** Degrees to turn an arrow drawn before the value (0: straight up). */
    val arrow: Double? = null,
    /** A small line under the value ("Walter · 12s"). */
    val note: String? = null,
    /** Said in place of the field's own short label ("WAILEA"). */
    val label: String? = null,
    /** Who the value is about (the Near field), for their color. */
    val rider: String? = null,
    /** Across a route's corridor (the Route field): left edge -1, right edge 1, drawn as a band in place of the note. */
    val band: Double? = null,
)

/** A wind station as a run field shows it. [age] in seconds. */
data class WindAt(val label: String, val avg: Double?, val dir: Int?, val age: Double?)

fun Slot.shown(n: RunNow): FieldShown {
    val su = speed ?: SpeedUnit.KMH
    val du = distance ?: DistanceUnit.KM
    fun spd(v: Double?): FieldShown =
        if (v == null) FieldShown("--", su.label, dim = true) else FieldShown(String.format(Locale.US, "%.1f", su.fromMs(v)), su.label)
    return when (field) {
        Field.DURATION -> FieldShown(RunText.clock(n.now - n.started))
        Field.CLOCK -> Instant.ofEpochSecond(n.now.toLong()).atZone(n.zone).let {
            FieldShown(String.format(Locale.US, "%02d:%02d", it.hour, it.minute))
        }
        Field.HEART_RATE -> {
            val hr = n.heartRate
            val at = n.heartRateAt
            if (hr == null || at == null) FieldShown("--", "bpm", dim = true)
            else FieldShown("${hr.roundToInt()}", "bpm", dim = n.now - at > 15)
        }
        Field.SPEED -> spd(n.speed)
        Field.MAX_SPEED5 -> spd(n.max5)
        Field.BEST_SPEED -> spd(n.best)
        Field.DISTANCE -> FieldShown(
            String.format(Locale.US, if (du == DistanceUnit.KM && n.meters < 10_000) "%.2f" else "%.1f", du.fromM(n.meters)),
            du.label,
        )
        Field.ON_FOIL -> {
            val f = n.onFoilMeters
            if (f == null || n.meters < 50) FieldShown("--", "%", dim = true)
            else FieldShown("${(100 * minOf(f, n.meters) / n.meters).roundToInt()}", "%")
        }
        Field.PADDLE_UPS -> n.paddleUps?.let { FieldShown("$it") } ?: FieldShown("--", dim = true)
        Field.AVG_SPEED -> spd(n.average)
        Field.PACE -> {
            // Slower than an hour a unit is standing about, not a pace.
            val v = n.average
            if (v == null || v <= 0 || du.meters / v >= 3600) FieldShown("--", "/${du.label}", dim = true)
            else FieldShown(RunText.clock(du.meters / v), "/${du.label}")
        }
        Field.WIND_TOP -> wind(n.windTop)
        Field.WIND_END -> wind(n.windEnd)
        Field.ETA -> {
            val e = n.eta
            if (e == null) FieldShown("--", dim = true, note = "No destination")
            else {
                val note = "${Geo.distance(e.meters).let { (v, u) -> "$v $u" }} · ${e.name}"
                val m = e.minutes
                when {
                    m == null -> FieldShown("--", "min", dim = true, note = note)
                    m >= 60 -> FieldShown(String.format(Locale.US, "%d:%02d", m / 60, m % 60), "h", note = note)
                    else -> FieldShown("$m", "min", note = note)
                }
            }
        }
        Field.LIVE -> {
            val at = n.liveSentAt
            when {
                !n.sharing -> FieldShown("Off")
                at == null -> FieldShown("…", "not yet", dim = true)
                else -> {
                    val age = n.now - at
                    FieldShown(RunText.age(age), "ago", dim = age > 30, warn = age > 120)
                }
            }
        }
        Field.GPS -> {
            val at = n.lastFixAt
            if (at == null) FieldShown("No fix", warn = true)
            else {
                val age = n.now - at
                if (age > 5) FieldShown("Lost", RunText.age(age), warn = true)
                else {
                    val acc = n.accuracy ?: 0.0
                    FieldShown("±${acc.roundToInt()}", "m", warn = acc > RunStats.GOOD_ACCURACY)
                }
            }
        }
        Field.NEAR -> {
            val r = Radar.riders(n.nearby).firstOrNull()
            val m = r?.meters
            if (r == null || m == null) FieldShown("--", dim = true, note = if (n.nearbyAt == null) "Looking…" else "Nobody near")
            else {
                val (v, u) = Geo.distance(m)
                FieldShown(v, u, dim = r.age > Radar.DIM_AFTER, arrow = r.bearing?.let { Radar.turn(it, n.heading) },
                    note = "${r.rider} · ${RunText.age(r.age)}", rider = r.rider)
            }
        }
        Field.LAND -> {
            val w = n.whereabouts
            val at = n.lastFixAt
            val l = w?.land
            val b = l?.bearing
            when {
                w == null || at == null -> FieldShown("--", dim = true, note = "No GPS fix")
                l == null -> FieldShown("--", dim = true, note = "Loading…")
                b == null -> FieldShown("0", "m", dim = n.now - at > 30, note = "On land")
                else -> {
                    val (v, u) = Geo.distance(l.meters)
                    FieldShown(v, u, dim = n.now - at > 30, arrow = Radar.turn(b, n.heading), note = RunText.degrees(b))
                }
            }
        }
        Field.BEACH -> {
            val w = n.whereabouts
            val at = n.lastFixAt
            val name = w?.beach
            val m = w?.beachMeters
            val b = w?.beachBearing
            when {
                w == null || at == null -> FieldShown("--", dim = true, note = "No GPS fix")
                name == null || m == null || b == null -> FieldShown("--", dim = true, note = "No beaches")
                else -> {
                    val (v, u) = Geo.distance(m)
                    FieldShown(v, u, dim = n.now - at > 30, arrow = Radar.turn(b, n.heading), note = RunText.degrees(b),
                        label = name.uppercase())
                }
            }
        }
        Field.ROUTE -> {
            val r = n.route
            val g = r?.guidance
            val h = n.hint
            val hm = h?.meters
            val hb = h?.bearing
            when {
                h != null && h.hint.arrow && hm != null && hb != null -> {
                    val (v, u) = Geo.distance(hm)
                    FieldShown(v, u, arrow = Radar.turn(hb, r?.course ?: n.heading), note = "${h.hint.symbol} ${h.from}",
                        label = if (h.hint.isHazard) "HAZARD" else "ESCORT")
                }
                r == null -> FieldShown("--", dim = true, note = "No route")
                g == null -> FieldShown("--", dim = true, note = r.name)
                else -> {
                    val (v, u) = Geo.distance(g.edgeMeters)
                    FieldShown(v, u, warn = g.state != Guidance.State.ON,
                        arrow = if (g.state == Guidance.State.ON) null else r.turn(n.heading),
                        note = r.words, label = if (g.state == Guidance.State.OFF) "OFF ROUTE" else "ROUTE", band = g.pos)
                }
            }
        }
        Field.PIN -> {
            val p = n.pins.lastOrNull()
            val m = p?.meters
            val at = n.lastFixAt
            when {
                p == null -> FieldShown("--", dim = true, note = "No pins yet")
                m == null || at == null -> FieldShown("--", dim = true, note = "Pin ${p.n} · ${RunText.age(n.now - p.t)}")
                else -> {
                    val (v, u) = Geo.distance(m)
                    FieldShown(v, u, dim = n.now - at > 30, arrow = if (m < 5) null else p.bearing?.let { Radar.turn(it, n.heading) },
                        note = "Pin ${p.n} · ${RunText.age(n.now - p.t)}")
                }
            }
        }
        Field.RIDER -> {
            val who = rider?.lowercase().orEmpty()
            val r = Radar.riders(n.nearby).firstOrNull { it.rider.lowercase() == who }
            val m = r?.meters
            when {
                who.isEmpty() -> FieldShown("--", dim = true, note = "Pick a rider")
                r == null || m == null ->
                    FieldShown("--", dim = true, note = if (n.nearbyAt == null) "Looking…" else "Not near", label = who.uppercase(), rider = who)
                else -> {
                    val (v, u) = Geo.distance(m)
                    FieldShown(v, u, dim = r.age > Radar.DIM_AFTER, arrow = r.bearing?.let { Radar.turn(it, n.heading) },
                        note = RunText.age(r.age), label = who.uppercase(), rider = who)
                }
            }
        }
    }
}

/**
 * The station's average, labeled with its site, and an arrow the way the wind
 * blows (north up), so 345° points down and a little right. Over 15 minutes
 * old is dim; over an hour is a dash.
 */
private fun wind(w: WindAt?): FieldShown {
    val label = w?.label?.uppercase(Locale.US)
    val avg = w?.avg
    val age = w?.age ?: 0.0
    if (avg == null || age >= 3600) return FieldShown("--", "kn", dim = true, label = label)
    return FieldShown("${avg.roundToInt()}", "kn", dim = age > 900, arrow = w.dir?.let { ((it + 180) % 360).toDouble() }, label = label)
}

object RunText {
    /** "035°": a bearing as three digits, 360 shown as 000. */
    fun degrees(b: Double): String = String.format(Locale.US, "%03d°", b.roundToInt() % 360)

    /** 1:02:03, or 12:03 under an hour. */
    fun clock(s: Double): String {
        val t = maxOf(0, s.toInt())
        return if (t >= 3600) String.format(Locale.US, "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
        else String.format(Locale.US, "%d:%02d", t / 60, t % 60)
    }

    fun age(s: Double): String {
        val t = maxOf(0, s.toInt())
        return if (t < 60) "${t}s" else if (t < 3600) "${t / 60}m" else "${t / 3600}h"
    }
}
