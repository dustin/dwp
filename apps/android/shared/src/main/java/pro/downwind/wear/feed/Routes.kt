package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Routes (dwp #160): corridors between a left and a right edge (as seen going start to finish) that the apps
 * guide riders to stay inside (#163). Publish makes runs/routes.json (db/route_geom.py routes_json, which has
 * the same guide and picks_up for tests: testcases/route-guide.json). Fetched like the site's other files, so
 * the last copy works offline. Keep in step with the Apple Routes.swift.
 */
@Serializable
data class Routes(val v: Int = 1, val routes: List<Route>) {
    @Serializable
    data class Spot(val lat: Double, val lon: Double, val r: Double, val name: String? = null)

    @Serializable
    data class Route(
        val route: String,
        val name: String,
        val start: Spot,
        val finish: Spot,
        @SerialName("warn_m") val warnM: Double = 100.0,
        @SerialName("pickup_m") val pickupM: Double = 2000.0,
        /** [lat, lon] from start to finish. */
        val center: List<List<Double>>,
        val left: List<List<Double>>,
        val right: List<List<Double>>,
    )

    companion object {
        const val PATH = "routes.json"
        private const val DAY_MS = 86_400_000L

        fun decode(text: String): Routes? = runCatching { runJson.decodeFromString(serializer(), text) }.getOrNull()

        /** The last copy read or fetched, kept in memory for the start screen's destinations; null before any. */
        @Volatile var last: Routes? = null
            private set

        private fun kept(r: Routes?): Routes? = r?.also { last = it }

        fun cached(files: SiteFiles): Routes? = kept(files.cached(PATH)?.let { decode(it.text) })

        /** The cached copy, refreshed from the CDN when it's over a day old. */
        suspend fun load(files: SiteFiles, maxAgeMs: Long = DAY_MS): Routes? {
            val old = files.cached(PATH)
            if (old != null && System.currentTimeMillis() - old.fetched < maxAgeMs) decode(old.text)?.let { return kept(it) }
            files.refresh(PATH)?.let { c -> decode(c.text)?.let { return kept(it) } }
            return kept(old?.let { decode(it.text) })
        }
    }
}

/** Where a fix is on a route (RouteGuide.guide). */
data class Guidance(
    val state: State,
    /** The edge nearest, or the one crossed when off. */
    val side: Side,
    /** Meters to that edge; past it when off. */
    val edgeMeters: Double,
    /** Across the corridor: left edge -1, right edge 1, beyond them when off. */
    val pos: Double,
    /** 0..1 along the centerline. */
    val along: Double,
    /** Bearing (degrees true) toward the corridor's middle, a little ahead. */
    val back: Double,
) {
    enum class State(val id: String) { ON("on"), NEAR("near"), OFF("off") }
    enum class Side(val id: String) { LEFT("left"), RIGHT("right") }
}

object RouteGuide {
    private const val M_PER_DEG = 111195.0
    /** Heading this near the finish's bearing picks a route up. */
    const val HEADING_DEG = 60.0
    const val DEFAULT_WARN = 100.0
    const val DEFAULT_PICKUP = 2000.0

    private class Frame(val lat0: Double, val lon0: Double) {
        val k = cos(Math.toRadians(lat0))
        fun xy(lat: Double, lon: Double) = doubleArrayOf((lon - lon0) * M_PER_DEG * k, (lat - lat0) * M_PER_DEG)
    }

    fun distance(aLat: Double, aLon: Double, bLat: Double, bLon: Double): Double {
        val k = cos(Math.toRadians((aLat + bLat) / 2))
        val dy = (aLat - bLat) * M_PER_DEG
        val dx = (aLon - bLon) * M_PER_DEG * k
        return sqrt(dx * dx + dy * dy)
    }

    private data class Proj(val s: Double, val d: Double, val i: Int)

    /** (s along, d to the left, segment) of the origin on line, s running on past the ends: as route_geom.project. */
    private fun project(line: List<DoubleArray>): Proj {
        var best: Proj? = null
        var bestGap = Double.MAX_VALUE
        var cum = 0.0
        val n = line.size
        for (i in 0 until n - 1) {
            val a = line[i]
            val b = line[i + 1]
            val dx = b[0] - a[0]
            val dy = b[1] - a[1]
            val l = sqrt(dx * dx + dy * dy)
            if (l == 0.0) continue
            var t = (-a[0] * dx + -a[1] * dy) / (l * l)
            if (i > 0) t = max(t, 0.0)
            if (i < n - 2) t = min(t, 1.0)
            val qx = a[0] + t * dx
            val qy = a[1] + t * dy
            val gap = sqrt(qx * qx + qy * qy)
            val side = (dx * -a[1] - dy * -a[0]) / l
            if (gap < bestGap) {
                bestGap = gap
                best = Proj(cum + t * l, side, i)
            }
            cum += l
        }
        return best ?: Proj(0.0, 0.0, 0)
    }

    /** What to tell a rider at (lat, lon) on route: as route_geom.guide. */
    fun guide(route: Routes.Route, lat: Double, lon: Double, warn: Double? = null): Guidance? {
        if (route.center.size < 2 || route.left.size < 2 || route.right.size < 2) return null
        val w = warn ?: route.warnM
        val f = Frame(lat, lon)
        fun pts(l: List<List<Double>>) = l.map { f.xy(it[0], it[1]) }
        val center = pts(route.center)
        val (s, d, i) = project(center)
        var total = 0.0
        for (j in 0 until center.size - 1) {
            val a = center[j]
            val b = center[j + 1]
            total += sqrt((b[0] - a[0]) * (b[0] - a[0]) + (b[1] - a[1]) * (b[1] - a[1]))
        }
        val dl = project(pts(route.left)).d   // > 0: outside, left
        val dr = project(pts(route.right)).d  // < 0: outside, right
        val wl = d - dl
        val wr = d - dr
        val mid = (wl + wr) / 2
        val half = max(1.0, (wl - wr) / 2)
        val pos = -(d - mid) / half
        var state = Guidance.State.OFF
        var side = Guidance.Side.LEFT
        var edge = dl
        if (dl > 0) {
            // past the left edge: as set
        } else if (dr < 0) {
            side = Guidance.Side.RIGHT
            edge = -dr
        } else {
            if (-dl <= dr) {
                edge = -dl
            } else {
                side = Guidance.Side.RIGHT
                edge = dr
            }
            state = if (edge <= w) Guidance.State.NEAR else Guidance.State.ON
        }
        val a = center[min(i, center.size - 2)]
        val b = center[min(i + 1, center.size - 1)]
        var tx = b[0] - a[0]
        var ty = b[1] - a[1]
        val tl = max(sqrt(tx * tx + ty * ty), 1e-9)
        tx /= tl
        ty /= tl
        val nx = -ty
        val ny = tx
        val ahead = max(50.0, abs(d - mid))
        val gx = tx * ahead + nx * (mid - d)
        val gy = ty * ahead + ny * (mid - d)
        var back = Math.toDegrees(atan2(gx, gy))
        if (back < 0) back += 360
        return Guidance(state, side, edge, pos, if (total > 0) (s / total).coerceIn(0.0, 1.0) else 0.0, back)
    }

    /** Whether a run at (lat, lon) going course (degrees true; null when not moving) takes route up: as route_geom.picks_up. */
    fun picksUp(route: Routes.Route, lat: Double, lon: Double, course: Double?): Boolean {
        val reach = route.pickupM + route.start.r
        if (distance(lat, lon, route.start.lat, route.start.lon) > reach) return false
        if (course == null) return true
        val xy = Frame(lat, lon).xy(route.finish.lat, route.finish.lon)
        var to = Math.toDegrees(atan2(xy[0], xy[1]))
        if (to < 0) to += 360
        var diff = (course - to + 180) % 360
        if (diff < 0) diff += 360
        return abs(diff - 180) <= HEADING_DEG
    }
}

/**
 * Follows a run along whichever route it picks up (#163) and says when to tell the rider something. The
 * recorder feeds it every fix; it never stops anything. As the Apple RouteTracker.
 */
class RouteTracker {
    /** The last course over ground: the fix's own, else from the fix before (#163). */
    var course: Double? = null
        private set
    sealed interface Cue {
        /** Picked up a route (one tap). */
        data class Picked(val name: String) : Cue
        /** Came within warn of an edge. */
        data class Warn(val side: Guidance.Side) : Cue
        /** Went past an edge, and again every REPEAT_OFF while still off. */
        data class Off(val side: Guidance.Side) : Cue
        /** Off, but closing on the course well enough to be back in about this many seconds: keep going (Dustin 2026-12-23). Again every REPEAT_RETURNING while it holds. */
        data class Returning(val seconds: Double) : Cue
        /** Back between the edges, clear of the warning. */
        data object Back : Cue
        /** Reached the finish. */
        data class Finished(val name: String) : Cue
    }

    companion object {
        /** Fixes rougher than this say nothing. */
        const val MAX_ACCURACY = 25.0
        /** Off course: cue again this often. */
        const val REPEAT_OFF = 10.0
        /** No two cues closer than this (Dustin: "It should not alert more than once every ten seconds"). A cue held back is said once the gap is up, as fits the state then. */
        const val QUIET = 10.0
        /** Back to On only this far clear of the warning distance. */
        const val CLEAR = 20.0
        /** Beyond this from the corridor the run has left the route: it's dropped. */
        const val LEAVE = 5000.0
        /** Slower than this (m/s) the course says nothing about where they're going. */
        const val MOVING = 1.5
        /** Off course and closing on it at least this fast (m/s), and this share of their speed (about 15° toward it), counts as progress; shallower: turn. */
        const val CLOSING_MIN = 0.3
        const val CLOSING_SHARE = 0.25
        /** Making progress, but more than this many seconds out: turn. */
        const val RETURNING_MAX = 600.0
        /** Making progress: say so again this often. */
        const val REPEAT_RETURNING = 60.0
        /** How fast it closes is measured over this many seconds (at least CLOSING_SPAN of them). */
        const val CLOSING_OVER = 10.0
        const val CLOSING_SPAN = 4.0
        /** Once making progress, it holds until closing drops below this share of the bar, so a wobble doesn't flip Keep going and Turn. */
        const val CLOSING_HOLD = 0.5
    }

    var route: Routes.Route? = null
        private set
    var guidance: Guidance? = null
        private set
    /** When the run last came back on route: the screen shows Back on course for a few seconds after. */
    var backAt: Double? = null
        private set
    private var offCueAt: Double? = null
    /** Off course: the distance past the edge crossed over the last CLOSING_OVER seconds, for how fast the run closes on it (a window, not fix to fix: fixes come unevenly). */
    private val pastLog = ArrayDeque<Triple<Double, Double, Guidance.Side>>()
    private var returning = false
    /** Off course but making progress: about how many seconds until back on. */
    var backIn: Double? = null
        private set
    /** The last fix taken, for a speed and course when a fix has none (simulated locations; some devices now and then). */
    private var prev: Triple<Double, Double, Double>? = null
    private val done = mutableSetOf<String>()

    /** Follow this route from now on (picked by hand). */
    fun pick(r: Routes.Route) {
        route = r
        guidance = null
        offCueAt = null
        done.remove(r.route)
    }

    fun drop() {
        route?.let { done.add(it.route) }
        route = null
        guidance = null
        offCueAt = null
    }

    var quiet = QUIET
    private var said: Pair<Double, Cue>? = null
    private var owed = false

    /** Takes a fix; what to tell the rider, if anything. */
    fun take(t: Double, lat: Double, lon: Double, accuracy: Double?, speed0: Double?, course0: Double?, routes: Routes?): Cue? {
        val cue = decide(t, lat, lon, accuracy, speed0, course0, routes)
        if (cue is Cue.Picked || cue is Cue.Finished) {
            said = t to cue
            owed = false
            return cue
        }
        val s = said
        if (s != null && t - s.first < quiet) {
            if (cue != null) owed = true
            return null
        }
        val out = cue ?: if (owed) stateCue()?.takeIf { it != s?.second } else null
        owed = false
        if (out != null) said = t to out
        return out
    }

    /** The cue that fits where the rider is now, for one held back. */
    private fun stateCue(): Cue? {
        if (route == null) return null
        val g = guidance ?: return null
        return when (g.state) {
            Guidance.State.NEAR -> when (said?.second) {
                is Cue.Off, is Cue.Returning -> null // coming back in
                else -> Cue.Warn(g.side)
            }
            Guidance.State.ON -> Cue.Back
            Guidance.State.OFF -> backIn?.let { Cue.Returning(it) } ?: Cue.Off(g.side)
        }
    }

    private fun decide(t: Double, lat: Double, lon: Double, accuracy: Double?, speed0: Double?, course0: Double?, routes: Routes?): Cue? {
        if (accuracy != null && accuracy > MAX_ACCURACY) return null
        var speed = speed0
        var course = course0
        val p = prev
        if (p != null && t > p.first && t - p.first <= 30 && (speed == null || course == null)) {
            val m = RouteGuide.distance(p.second, p.third, lat, lon)
            if (speed == null) speed = m / (t - p.first)
            if (course == null && m >= 5) course = Geo.bearing(p.second, p.third, lat, lon)
        }
        prev = Triple(t, lat, lon)
        if (course != null) this.course = course
        val r = route
        if (r == null) {
            if (routes == null || speed == null || speed < MOVING || course == null) return null
            val found = routes.routes.firstOrNull { it.route !in done && RouteGuide.picksUp(it, lat, lon, course) }
                ?: return null
            pick(found)
            guidance = RouteGuide.guide(found, lat, lon)
            return Cue.Picked(found.name)
        }
        if (RouteGuide.distance(lat, lon, r.finish.lat, r.finish.lon) <= r.finish.r) {
            drop()
            return Cue.Finished(r.name)
        }
        var g = RouteGuide.guide(r, lat, lon) ?: return null
        if (g.state == Guidance.State.OFF && g.edgeMeters > LEAVE) {
            drop()
            return null
        }
        val was = guidance?.state
        if (g.state == Guidance.State.ON && (was == Guidance.State.NEAR || was == Guidance.State.OFF) &&
            g.edgeMeters < r.warnM + CLEAR
        ) {
            g = g.copy(state = Guidance.State.NEAR)
        }
        guidance = g
        track(g, t, speed)
        val eta = backIn
        return when {
            g.state == Guidance.State.OFF && eta != null -> {
                if (!returning || t - (offCueAt ?: 0.0) >= REPEAT_RETURNING) {
                    offCueAt = t
                    returning = true
                    Cue.Returning(eta)
                } else {
                    null
                }
            }
            g.state == Guidance.State.OFF -> {
                if (was != Guidance.State.OFF || returning || t - (offCueAt ?: 0.0) >= REPEAT_OFF) {
                    offCueAt = t
                    returning = false
                    Cue.Off(g.side)
                } else {
                    null
                }
            }
            g.state == Guidance.State.NEAR && (was == Guidance.State.ON || was == null) -> Cue.Warn(g.side)
            g.state == Guidance.State.NEAR && was == Guidance.State.OFF -> {
                offCueAt = null // coming back in: already headed the right way, so no warning
                null
            }
            g.state == Guidance.State.ON && (was == Guidance.State.NEAR || was == Guidance.State.OFF) -> {
                backAt = t
                Cue.Back
            }
            else -> null
        }
    }

    /** Off course: how fast the run closes on the edge, and whether that's progress enough to keep going (backIn) rather than turn. */
    private fun track(g: Guidance, t: Double, speed: Double?) {
        if (g.state != Guidance.State.OFF) {
            pastLog.clear()
            backIn = null
            returning = false
            return
        }
        pastLog.lastOrNull()?.let { if (it.third != g.side || t <= it.first || t - it.first > 30) pastLog.clear() }
        pastLog.addLast(Triple(t, g.edgeMeters, g.side))
        while (t - pastLog.first().first > CLOSING_OVER) pastLog.removeFirst()
        val first = pastLog.first()
        if (t - first.first < CLOSING_SPAN) {
            if (!returning) backIn = null
            return
        }
        val c = (first.second - g.edgeMeters) / (t - first.first)
        val bar = maxOf(CLOSING_MIN, CLOSING_SHARE * (speed ?: 0.0)) * (if (returning) CLOSING_HOLD else 1.0)
        val limit = RETURNING_MAX * (if (returning) 1.5 else 1.0)
        backIn = if (c >= bar && g.edgeMeters / c <= limit) g.edgeMeters / c else null
    }
}

/** The route as a run field and the guidance screens show it. */
data class RouteNow(
    val name: String,
    val guidance: Guidance?,
    /** When the run last came back on route (Back on course shows a few seconds). */
    val backAt: Double? = null,
    /** The run's course over ground (degrees true) when moving: arrows turn by it, else by the compass. */
    val course: Double? = null,
    /** Off course but making progress: about how many seconds until back on. */
    val backIn: Double? = null,
) {
    /** Degrees to turn an arrow pointing the way back (0: straight ahead). */
    fun turn(heading: Double?): Double? {
        val g = guidance ?: return null
        if (g.state == Guidance.State.OFF && backIn != null) return 0.0 // keep going: straight ahead
        // With no course or heading to turn it by, it leans the way to steer: a bearing drawn north-up reads as a turn, the wrong one half the time.
        val by = course ?: heading ?: run {
            val lean = if (g.state == Guidance.State.OFF) 90.0 else 45.0
            return if (steer == Guidance.Side.RIGHT) lean else 360 - lean
        }
        return Radar.turn(g.back, by)
    }

    /** The way to steer: away from the nearest edge, back across the one crossed. */
    val steer: Guidance.Side?
        get() = guidance?.let { if (it.side == Guidance.Side.LEFT) Guidance.Side.RIGHT else Guidance.Side.LEFT }

    /** What the guidance screen says in big letters: "Veer right", "Turn right". */
    val headline: String
        get() {
            val g = guidance
            val s = steer
            if (g == null || g.state == Guidance.State.ON || s == null) return "Back on course"
            if (g.state == Guidance.State.OFF && backIn != null) return "Keep going"
            return (if (g.state == Guidance.State.OFF) "Turn " else "Veer ") + s.id
        }

    /** What the full-screen guidance shows at t: near, off, or just back (ON). */
    fun screen(t: Double): Guidance.State? {
        val g = guidance
        if (g != null && g.state != Guidance.State.ON) return g.state
        val b = backAt
        if (b != null && t - b < BACK_SHOWS) return Guidance.State.ON
        return null
    }

    /** The short line shown: "Veer right · 80 m" (to the edge), "Turn right · 140 m out". */
    val words: String
        get() {
            val g = guidance ?: return name
            val (v, u) = Geo.distance(g.edgeMeters)
            return when (g.state) {
                Guidance.State.ON -> "On course"
                Guidance.State.NEAR -> "$headline · $v $u"
                Guidance.State.OFF -> backIn?.let { "Keep going · back in ${minutes(it)}" } ?: "$headline · $v $u out"
            }
        }

    companion object {
        const val BACK_SHOWS = 3.0

        /** Hawaiian place names the voices say badly, spelled the way they should sound (Dustin 2026-12-23: Pailolo came out poorly). */
        val SAY_AS = listOf(
            "Pailolo" to "Pie-lo-lo", "Kaunakakai" to "Cow-na-ka-kai", "Honolua" to "Ho-no-loo-ah",
            "Kīhei" to "Kee-hay", "Kihei" to "Kee-hay", "Maliko" to "Mah-lee-ko", "Hoʻokipa" to "Ho-oh-kee-pa",
        )

        /** "2 min" ("2 minutes" said aloud), "under a minute". */
        fun minutes(seconds: Double, long: Boolean = false): String {
            if (seconds < 60) return if (long) "under a minute" else "<1 min"
            val m = (seconds / 60).roundToInt()
            return if (long) "$m minute${if (m == 1) "" else "s"}" else "$m min"
        }

        /** Words to hand a voice: the names in SAY_AS respelled. */
        fun forVoice(words: String): String = SAY_AS.fold(words) { w, (from, to) -> w.replace(from, to, ignoreCase = true) }

        /** What to say aloud for a cue (the phone, #163). */
        fun spoken(cue: RouteTracker.Cue, g: Guidance?): String = when (cue) {
            is RouteTracker.Cue.Picked -> "Guiding on ${cue.name}"
            is RouteTracker.Cue.Finished -> "${cue.name} finished"
            RouteTracker.Cue.Back -> "Back on course"
            is RouteTracker.Cue.Returning -> "Keep going, back on course in ${minutes(cue.seconds, long = true)}"
            is RouteTracker.Cue.Warn -> {
                val m = g?.let { (it.edgeMeters / 10).roundToInt() * 10 } ?: 0
                "Approaching edge, $m meters, veer ${if (cue.side == Guidance.Side.LEFT) "right" else "left"}"
            }
            is RouteTracker.Cue.Off -> "Off course, turn ${if (cue.side == Guidance.Side.LEFT) "right" else "left"}"
        }
    }
}
