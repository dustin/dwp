package pro.downwind.wear.feed

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

// Who's out: the riders live now (dwp-api GET /public/live, the follow page's
// data), how far and which way from here, and where along the coast
// ("passing Ka'a"), from the beaches in db/beaches.kml (the same
// beaches.json the Apple Watch package ships). Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/WhosOut.swift.

/** GET /public/live: {now, riders: [{rider, session, spot, started, last, ended, points: [[t, lat, lon, spd, hr], ...]}]}. */
@Serializable
data class LiveFeed(
    val now: Double,
    val riders: List<Session> = emptyList(),
    /** Escorts live now (#68, Escorts.kt); null from an older dwp-api. */
    val escorts: List<Escort>? = null,
) {
    @Serializable
    data class Session(
        val rider: String,
        val session: String,
        val spot: String? = null,
        val started: Double? = null,
        val last: Double? = null,
        val ended: Double? = null,
        val points: List<List<Double?>> = emptyList(),
        /** null for a real run, else a run played again (dwp-live-replay). */
        val replay: Replay? = null,
        /** "live", "ended" or "quiet" (no point for 15 min): finished runs stay listed for an hour (#59). */
        val state: String? = null,
        val foil: String? = null,
        val board: String? = null,
        /** Their map emoji (MapEmoji), shown inside their dot on the live map. */
        val emoji: String? = null,
        val destination: Destination? = null,
        val eta: Eta? = null,
        /** The rider's latest quick message from the run, or null. */
        val message: LiveMessage? = null,
        /** Where they are against the route they picked, while live (#170). */
        val route: Route? = null,
    ) {
        val finished: Boolean get() = (state ?: if (ended != null) "ended" else "live") != "live"
    }

    /** A rider's guidance on the route they picked (#170): on, near an edge or off; which side; meters from the edge. */
    @Serializable
    data class Route(
        val id: String,
        val name: String,
        val state: String,
        val side: String? = null,
        @SerialName("edge_m") val edgeM: Double = 0.0,
    ) {
        /** The live map's flag for a rider off it: "Off course 230 m left · Pailolo Channel". */
        val offWords: String?
            get() {
                if (state != "off") return null
                val far = Units.current.distanceRough(edgeM)
                return "Off course $far" + (side?.let { " $it" } ?: "") + " · $name"
            }
    }

    /** Straight-line km to the destination, how fast they've been closing on it (km/h), minutes to go when they are (#62). */
    @Serializable
    data class Eta(val km: Double, val kmh: Double? = null, val minutes: Int? = null) {
        companion object {
            /** "→ Kanahā · 3.2 km · 25 min", or "· not getting closer". */
            fun text(d: Destination?, e: Eta?): String? {
                d ?: return null
                val bits = mutableListOf("→ ${d.name}")
                if (e != null) {
                    bits += Units.current.distanceKm(e.km, 1)
                    bits += e.minutes?.let { if (it < 60) "$it min" else "${it / 60} h ${it % 60} min" } ?: "not getting closer"
                }
                return bits.joinToString(" · ")
            }
        }
    }

    /** `of`: the session or "gpx:<file>" played again; `started`: when that run started. */
    @Serializable
    data class Replay(val of: String? = null, val started: Double? = null)
}

/** One rider's latest known point and a little before it (for direction). */
@Serializable
data class OutRider(
    val rider: String,
    val session: String,
    val started: Double? = null,
    val ended: Double? = null,
    /** The last minute or so of points, oldest first. */
    val recent: List<Pt> = emptyList(),
    /** A replay of a run that started then (epoch seconds; 0 if unknown); null for a real run. */
    val replayOf: Double? = null,
    /** "live", "ended" or "quiet" (#59). */
    val state: String? = null,
    val foil: String? = null,
    val destination: Destination? = null,
    val eta: LiveFeed.Eta? = null,
) {
    /** Ended or gone quiet: shown where they finished for an hour. */
    val finished: Boolean get() = (state ?: if (ended != null) "ended" else "live") != "live"

    @Serializable
    data class Pt(val t: Double, val lat: Double, val lon: Double, val spd: Double? = null, val hr: Int? = null)

    val latest: Pt? get() = recent.lastOrNull()

    /** What's shown as where they're going (#136, and what it is): this device's own guess for this session, with an ETA from their recent points, else their own destination and the feed's ETA. */
    data class Shown(val destination: Destination?, val eta: LiveFeed.Eta?, val picked: Boolean)

    fun shown(picks: Map<String, DestinationOverride>, now: Double): Shown {
        val o = DestinationOverrides.of(picks, rider, session, now) ?: return Shown(destination, eta, false)
        return Shown(o.to, if (finished) null else DestinationOverrides.eta(recent, o.to), true)
    }

    /** Course over ground (degrees) from the last ~10 s, if they've moved. */
    val course: Double?
        get() {
            val b = recent.lastOrNull() ?: return null
            val a = recent.lastOrNull { b.t - it.t >= 8 } ?: recent.first()
            if (a == b) return null
            return if (Geo.meters(a.lat, a.lon, b.lat, b.lon) > 15) Geo.bearing(a.lat, a.lon, b.lat, b.lon) else null
        }

    /** m/s: the GPS's, else from positions over the last ~3 s. */
    val speed: Double?
        get() {
            val b = recent.lastOrNull() ?: return null
            b.spd?.let { return it }
            val a = recent.lastOrNull { b.t - it.t >= 3 } ?: return null
            return if (b.t > a.t) Geo.meters(a.lat, a.lon, b.lat, b.lon) / (b.t - a.t) else null
        }
}

/**
 * Everyone out, kept up to date from polls: the first poll asks for
 * everything (after=0), later ones only for points after the newest seen.
 */
@Serializable
data class OutBoard(
    val riders: List<OutRider> = emptyList(),
    /** The newest point seen: the next poll's `after`. */
    val after: Double = 0.0,
    /** Server time of the last poll. */
    val asOf: Double? = null,
    /** Escorts out (#68), each at its latest point. */
    val escorts: List<OutEscort> = emptyList(),
) {
    companion object {
        const val KEEP = 90.0 // seconds of points kept per rider
    }

    /** Merge a poll. Riders missing from it are no longer out. */
    fun take(feed: LiveFeed): OutBoard {
        var after = this.after
        val next = feed.riders.mapNotNull { s ->
            val r0 = riders.firstOrNull { it.rider == s.rider && it.session == s.session }
                ?: OutRider(s.rider, s.session, s.started, s.ended)
            val pts = r0.recent.toMutableList()
            for (p in s.points) {
                if (p.size < 3) continue
                val t = p[0] ?: continue
                val lat = p[1] ?: continue
                val lon = p[2] ?: continue
                if (t <= (pts.lastOrNull()?.t ?: 0.0)) continue
                pts += OutRider.Pt(t, lat, lon, p.getOrNull(3), p.getOrNull(4)?.toInt())
            }
            val last = pts.lastOrNull()
            if (last != null) pts.removeAll { last.t - it.t > KEEP }
            val r = r0.copy(
                ended = s.ended, started = s.started ?: r0.started, recent = pts,
                replayOf = s.replay?.let { it.started ?: 0.0 },
                state = s.state ?: if (s.ended != null) "ended" else "live",
                foil = s.foil, destination = s.destination, eta = s.eta,
            )
            after = maxOf(after, r.latest?.t ?: 0.0)
            if (r.latest != null) r else null
        }
        val es = feed.escorts?.mapNotNull { e ->
            val at = e.latest ?: escorts.firstOrNull { it.escort.session == e.session }?.at
            at?.let { OutEscort(e.trimmed, it) }
        } ?: escorts
        es.forEach { after = maxOf(after, it.at.t) }
        return OutBoard(next, after, feed.now, es)
    }

    /**
     * Rows for the list: everyone but `me` (rider name), live ones nearest
     * first, then the ones that ended, then replays (nobody's out there).
     */
    fun rows(
        here: Pair<Double, Double>?, now: Double, me: String?, beaches: List<Beach>,
        /** This device's own destination guesses (#136): a rider with one shows it and its ETA. */
        picks: Map<String, DestinationOverride> = emptyMap(),
    ): List<OutRow> =
        riders.filter { it.rider != me }.mapNotNull { r ->
            val p = r.latest ?: return@mapNotNull null
            val shown = r.shown(picks, now)
            val moving = !r.finished && (r.speed ?: 0.0) >= 1
            val place = if (r.finished) Beach.finished(p.lat, p.lon, r.state == "quiet", beaches) to null
            else Beach.describe(p.lat, p.lon, if (moving) r.course else null, moving, beaches)
            OutRow(
                rider = r.rider,
                session = r.session,
                meters = here?.let { Geo.meters(it.first, it.second, p.lat, p.lon) },
                bearing = here?.let { Geo.bearing(it.first, it.second, p.lat, p.lon) },
                place = place.first, toward = place.second, speed = r.speed, hr = p.hr,
                age = maxOf(0.0, now - p.t), ended = r.finished,
                minutesOut = r.started?.let { ((p.t - it) / 60).toInt() },
                replayOf = r.replayOf,
                foil = r.foil,
                heading = if (r.finished) null else LiveFeed.Eta.text(shown.destination, shown.eta),
                picked = shown.picked,
                ridersDestination = r.destination,
            )
        }.sortedWith(compareBy<OutRow> { it.replayOf != null }.thenBy { it.ended }.thenBy { it.meters ?: Double.POSITIVE_INFINITY }.thenBy { it.rider })
}

/** A rider as the watch shows them from here. */
data class OutRow(
    val rider: String,
    /** With the rider, unique: a rider can show twice (a replay beside a real run). */
    val session: String = "",
    val meters: Double?,
    /** From here to them, degrees from north. */
    val bearing: Double?,
    val place: String,
    val toward: String?,
    val speed: Double?,
    val hr: Int?,
    val age: Double,
    val ended: Boolean,
    val minutesOut: Int?,
    /** A replay of a run that started then (epoch seconds; 0 if unknown); null for a real run. */
    val replayOf: Double? = null,
    /** Their foil, when known (#60). */
    val foil: String? = null,
    /** "→ Kanahā · 3.2 km · 25 min" with a destination (#62). */
    val heading: String? = null,
    /** [heading] is this device's own guess (#136), not the rider's. */
    val picked: Boolean = false,
    /** The destination the rider set themselves (shown beside a guess). */
    val ridersDestination: Destination? = null,
) {
    /** Unique per row (list keys must be). */
    val id: String get() = "$rider/$session"

    /** Dimmed in the list: ended, or a replay. */
    val faded: Boolean get() = ended || replayOf != null

    /** "Replay of 2026-12-02 14:05" (the original run's start, local time), or null for a real run. */
    fun replay(zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): String? {
        val t = replayOf ?: return null
        if (t <= 0) return "Replay"
        return "Replay of " + java.time.format.DateTimeFormatter.ofPattern(Units.current.dateTimePattern, java.util.Locale.US)
            .format(java.time.Instant.ofEpochSecond(t.toLong()).atZone(zone))
    }

    private fun replayed(s: String) = replay()?.let { "$it · $s" } ?: s

    /** "passing Ka'a, toward Kanaha", or "Landed at Kanaha"; replays say so first. */
    val placeLine: String
        get() = replayed(listOfNotNull(place, toward?.takeIf { !ended }?.let { "toward $it" }).joinToString(", "))

    /** "passing Ka'a · 24 km/h", or "Landed at Kanaha · 6 min ago". */
    val line: String
        get() {
            if (ended) return replayed("$place · ${OutText.age(age)} ago")
            val parts = listOfNotNull(replay(), place).toMutableList()
            speed?.let { parts += Units.current.speedWhole(it * 3.6) }
            if (age > 60) parts += "${OutText.age(age)} ago"
            return parts.joinToString(" · ")
        }

    /** "24 km/h · HR 150 · 9 min out" */
    val facts: String
        get() {
            val out = mutableListOf<String>()
            if (speed != null && !ended) out += Units.current.speedWhole(speed * 3.6)
            hr?.let { out += "HR $it" }
            minutesOut?.let { out += "$it min out" }
            foil?.let { out += it }
            return out.joinToString(" · ")
        }
}

object OutText {
    fun age(s: Double): String {
        val t = s.toInt()
        return if (t < 60) "${t}s" else if (t < 3600) "${t / 60} min" else "${t / 3600} h"
    }
}

// Beaches as place names

@Serializable
data class Beach(val name: String, val region: String? = null, val lat: Double, val lon: Double) {
    companion object {
        fun decode(text: String): List<Beach> =
            runCatching { recJson.decodeFromString(kotlinx.serialization.builtins.ListSerializer(serializer()), text) }
                .getOrDefault(emptyList())

        /** "1.2 km SW of Ka'a": how far, and which way from the beach. */
        fun offset(b: Beach, d: Double, lat: Double, lon: Double): String {
            val (n, u) = Geo.distance(d)
            return "$n $u ${Geo.compass(Geo.bearing(b.lat, b.lon, lat, lon))} of ${b.name}"
        }

        /**
         * Where a finished run ended (#59): "Landed at Kanaha" (ended within
         * 500 m of a beach), "Ended 1.2 km N of Kanaha"; gone quiet: "Last
         * seen at Ka'a" (within 250 m), "Last seen 2.3 km NE of Ka'a".
         */
        fun finished(lat: Double, lon: Double, quiet: Boolean, beaches: List<Beach>): String {
            val (b, d) = beaches.map { it to Geo.meters(lat, lon, it.lat, it.lon) }.minByOrNull { it.second }
                ?: return if (quiet) "Last seen" else "Ended"
            if (quiet) return if (d < 250) "Last seen at ${b.name}" else "Last seen ${offset(b, d, lat, lon)}"
            return if (d < 500) "Landed at ${b.name}" else "Ended ${offset(b, d, lat, lon)}"
        }

        /** Where a rider could be headed (#62): the beaches in the region of the one nearest `here`, nearest first; with no position, all by name. */
        fun destinations(here: Pair<Double, Double>?, beaches: List<Beach>, routes: Routes? = Routes.last): List<Beach> {
            here ?: return beaches.sortedBy { it.name }
            val d = { b: Beach -> Geo.meters(here.first, here.second, b.lat, b.lon) }
            val near = beaches.minByOrNull(d) ?: return emptyList()
            // First the finish of any route that starts near here (#160: Pailolo, Kapalua to Kaunakakai, another island).
            val finishes = (routes?.routes ?: emptyList())
                .filter { RouteGuide.picksUp(it, here.first, here.second, null) }
                .mapNotNull { r ->
                    beaches.minByOrNull { Geo.meters(r.finish.lat, r.finish.lon, it.lat, it.lon) }
                        ?.takeIf { Geo.meters(r.finish.lat, r.finish.lon, it.lat, it.lon) <= 2000 }
                }
                .distinctBy { it.name }
            val names = finishes.map { it.name }.toSet()
            val across = CROSSINGS[near.region].orEmpty()
            return finishes + beaches.filter { it.region == near.region && it.name !in names }.sortedBy(d) +
                beaches.filter { it.region in across && it.name !in names }.sortedBy(d)
        }

        /** Regions a run commonly crosses a channel to (Dustin 2026-12-23: West Maui to Kaunakakai, the Pailolo): offered after the region's own beaches. */
        val CROSSINGS: Map<String?, List<String>> = mapOf("West Maui" to listOf("Molokai"))

        /** Routes to offer as destinations (#160): those that start near here (by distance only); all with no position. */
        fun routeChoices(here: Pair<Double, Double>?, routes: Routes? = Routes.last): List<Routes.Route> {
            val all = routes?.routes ?: emptyList()
            here ?: return all.sortedBy { it.name }
            return all.filter { RouteGuide.picksUp(it, here.first, here.second, null) }
        }

        /** The way a rider is going: from where they were a minute before the last fix to it, once they've moved 50 m. */
        fun course(fixes: List<Fix>): Double? {
            val b = fixes.lastOrNull() ?: return null
            val a = fixes.lastOrNull { b.t - it.t >= 60 } ?: fixes.first()
            if (Geo.meters(a.lat, a.lon, b.lat, b.lon) < 50) return null
            return Geo.bearing(a.lat, a.lon, b.lat, b.lon)
        }

        /** Which way is downwind: the way they're going, else away from the wind. */
        fun toward(course: Double?, windFrom: Int?): Double? = course ?: windFrom?.let { ((it + 180) % 360).toDouble() }

        /** The destination to pick first (#62): the nearest beach ahead going `toward` (within 50°, over 500 m off) in the region of the nearest. */
        fun downwind(here: Pair<Double, Double>?, toward: Double?, beaches: List<Beach>): Beach? {
            here ?: return null
            toward ?: return null
            val d = { b: Beach -> Geo.meters(here.first, here.second, b.lat, b.lon) }
            val near = beaches.minByOrNull(d) ?: return null
            return beaches.filter { b ->
                if (b.region != near.region || d(b) <= 500) return@filter false
                abs(((Geo.bearing(here.first, here.second, b.lat, b.lon) - toward + 540) % 360) - 180) <= 50
            }.minByOrNull(d)
        }

        /** The beach a run starts from (#62): the nearest to its first fix, within 2 km. */
        fun startOf(f: Fix?, beaches: List<Beach>): String? {
            f ?: return null
            val d = { b: Beach -> Geo.meters(f.lat, f.lon, b.lat, b.lon) }
            return beaches.minByOrNull(d)?.takeIf { d(it) <= 2000 }?.name
        }

        /**
         * "passing Ka'a" (moving, within 250 m), "at Ka'a" (stopped there),
         * else the distance and direction from the nearest beach, "1.2 km SW
         * of Ka'a" (#61); and, when moving, the next beach ahead in the same
         * region ("toward Kanaha").
         */
        fun describe(lat: Double, lon: Double, course: Double?, moving: Boolean, beaches: List<Beach>): Pair<String, String?> {
            val dist = beaches.map { it to Geo.meters(lat, lon, it.lat, it.lon) }
            val (near, d) = dist.minByOrNull { it.second } ?: return "" to null
            val here = if (d < 250) (if (moving) "passing ${near.name}" else "at ${near.name}") else offset(near, d, lat, lon)
            val toward = course?.let { c ->
                dist.filter { (b, m) ->
                    if (b.region != near.region || (b == near && d < 500) || m <= 500) return@filter false
                    val off = abs(((Geo.bearing(lat, lon, b.lat, b.lon) - c + 540) % 360) - 180)
                    off <= 40
                }.minByOrNull { it.second }?.first?.name
            }
            return here to toward
        }
    }
}

object Geo {
    fun meters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double = RunStats.meters(lat1, lon1, lat2, lon2)

    /** Initial bearing from 1 to 2, degrees from north, 0..<360. */
    fun bearing(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = PI / 180
        val y = sin((lon2 - lon1) * r) * cos(lat2 * r)
        val x = cos(lat1 * r) * sin(lat2 * r) - sin(lat1 * r) * cos(lat2 * r) * cos((lon2 - lon1) * r)
        return (atan2(y, x) / r + 360) % 360
    }

    /** "NNE" for 22.5°. */
    fun compass(deg: Double): String {
        if (!deg.isFinite()) return ""
        val names = listOf("N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW")
        return names[(((deg / 22.5).roundToInt() % 16) + 16) % 16]
    }

    /** 1.8 km, or 640 m under a kilometer. */
    fun distance(m: Double): Pair<String, String> =
        if (m < 1000) "${(m / 10).roundToInt() * 10}" to "m"
        else String.format(Locale.US, if (m < 10_000) "%.1f" else "%.0f", m / 1000) to "km"
}

/**
 * A quick message sent from a live run (api/src/API/Live.hs), a rider's latest in GET /public/live. t is epoch seconds.
 * Its look (emoji, color, ack; unified messages, Dustin 2026-12-29) rides along; none is a message from before
 * messages had one. Mirrors LiveMessage in Recording.swift.
 */
@Serializable
data class LiveMessage(
    val id: String = "",
    val t: Double,
    val text: String,
    val urgent: Boolean = false,
    /** Left out of a batch when null, like the rest of its look. */
    @OptIn(ExperimentalSerializationApi::class) @EncodeDefault(EncodeDefault.Mode.NEVER)
    val emoji: String? = null,
    @OptIn(ExperimentalSerializationApi::class) @EncodeDefault(EncodeDefault.Mode.NEVER)
    val color: String? = null,
    @OptIn(ExperimentalSerializationApi::class) @EncodeDefault(EncodeDefault.Mode.NEVER)
    val ack: Boolean? = null,
) {
    /** Its emoji, else the neutral 💬 (🆘 for a call for help). */
    val symbol: String get() = emoji ?: if (urgent) "🆘" else "💬"
    /** Its color, else the neutral gray (red for a call for help). */
    val tint: HintColor get() = color?.let { HintColor.of(it) } ?: if (urgent) HintColor.RED else HintColor.GRAY
}
