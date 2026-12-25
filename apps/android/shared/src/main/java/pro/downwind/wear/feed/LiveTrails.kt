package pro.downwind.wear.feed

import kotlinx.serialization.Serializable

// The phone app's live map, like downwind.pro/live.html
// (web/lib/components/live-map.js): every rider live now with their whole
// trail, kept up to date from GET /public/live polls. This part is the data:
// merging polls, the trail's line pieces and a rider's numbers. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/LiveTrails.swift; keep it in step with
// live-map.js.

@Serializable
data class LiveTrails(
    val riders: Map<String, Trail> = emptyMap(),
    /** The newest point seen: the next small poll's `after`. */
    val after: Double = 0.0,
    /** Server time of the last poll. */
    val asOf: Double? = null,
    /** Escorts live now (#68) by session: a short tail each, no numbers. */
    val escorts: Map<String, EscortTrail> = emptyMap(),
) {
    companion object {
        /** A longer gap in a trail is left as a gap. */
        const val GAP = 60.0

        /** No point for this long: "no signal". */
        const val QUIET = 60.0
    }

    @Serializable
    data class Trail(
        val rider: String,
        val session: String,
        val spot: String? = null,
        val started: Double? = null,
        val ended: Double? = null,
        /** A replay of a run that started then (0 if unknown; null: a real run). */
        val replayOf: Double? = null,
        val isReplay: Boolean = false,
        /** "live", "ended" or "quiet" (#59). */
        val state: String? = null,
        val foil: String? = null,
        /** Their map emoji (MapEmoji). */
        val emoji: String? = null,
        /** Where they're going as this phone sees it: the rider's own, or this phone's private pick ([picked], #136, DestinationOverride.kt). */
        val destination: Destination? = null,
        val eta: LiveFeed.Eta? = null,
        /** The rider's own destination and the feed's ETA for it. */
        val ridersDestination: Destination? = null,
        val ridersEta: LiveFeed.Eta? = null,
        /** true: [destination] is this phone's pick, not the rider's. */
        val picked: Boolean = false,
        /** Their latest quick message from the run. */
        val message: LiveMessage? = null,
        /** Oldest first, one per t. */
        val points: List<OutRider.Pt> = emptyList(),
        /** Their guidance on the route they picked, while live (#170). */
        val route: LiveFeed.Route? = null,
    ) {
        /** Off the route they picked: flagged on the map. */
        val offCourse: Boolean get() = state == "live" && route?.state == "off"

        /** The trail as line pieces (each at least two points), broken where the device had no fix for GAP. */
        val lines: List<List<OutRider.Pt>>
            get() {
                val out = ArrayList<List<OutRider.Pt>>()
                var cur = ArrayList<OutRider.Pt>()
                for (p in points) {
                    val l = cur.lastOrNull()
                    if (l != null && p.t - l.t > GAP) {
                        if (cur.size > 1) out += cur
                        cur = ArrayList()
                    }
                    cur += p
                }
                if (cur.size > 1) out += cur
                return out
            }

        /** A point's speed (m/s): the GPS speed it came with, else from positions over the ~3 s before it. */
        fun speedAt(i: Int): Double? {
            points[i].spd?.let { return it }
            var j = i
            while (j > 0 && points[i].t - points[j].t < 3) j--
            val dt = points[i].t - points[j].t
            if (dt < 2 || dt > 15) return null
            var d = 0.0
            for (k in j + 1..i) d += Geo.meters(points[k - 1].lat, points[k - 1].lon, points[k].lat, points[k].lon)
            return d / dt
        }

        /** Speed (m/s) through the run so far, averaged over [step] seconds: the live run page's chart. GPS jumps (over 60 m/s) are left out. */
        fun speedSeries(step: Double = 10.0): List<Pair<Double, Double>> {
            val first = points.firstOrNull() ?: return emptyList()
            val out = ArrayList<Pair<Double, Double>>()
            var bucket = -1.0
            var sum = 0.0
            var n = 0
            for (i in points.indices) {
                val v = speedAt(i) ?: continue
                if (v > 60) continue
                val b = kotlin.math.floor((points[i].t - first.t) / step)
                if (b != bucket) {
                    if (n > 0) out += (first.t + bucket * step) to sum / n
                    bucket = b
                    sum = 0.0
                    n = 0
                }
                sum += v
                n++
            }
            if (n > 0) out += (first.t + bucket * step) to sum / n
            return out
        }

        /** Ended or gone quiet (#59). */
        val finished: Boolean get() = (state ?: if (ended != null) "ended" else "live") != "live"

        /** "→ Kanahā · 3.2 km · 25 min" while live with a destination (#62). */
        val heading: String?
            get() = if (finished) null else LiveFeed.Eta.text(
                // "→ Ka'a (your guess) · …" when it's this phone's pick (#136).
                if (picked) destination?.let { it.copy(name = it.name + " (your guess)") } else destination, eta,
            )

        /** Where along the coast: "passing Ka'a, toward Kanaha", "1.2 km SW of Ka'a"; finished: "Landed at Kanaha", "Last seen 2 km N of Ka'a". */
        fun place(speed: Double?, beaches: List<Beach>): String? {
            val b = points.lastOrNull() ?: return null
            if (finished) return if (beaches.isEmpty()) null else Beach.finished(b.lat, b.lon, state == "quiet", beaches)
            val moving = (speed ?: 0.0) >= 1
            var course: Double? = null
            if (moving) {
                val a = points.lastOrNull { b.t - it.t >= 8 } ?: points.first()
                if (Geo.meters(a.lat, a.lon, b.lat, b.lon) > 15) course = Geo.bearing(a.lat, a.lon, b.lat, b.lon)
            }
            val (here, toward) = Beach.describe(b.lat, b.lon, course, moving, beaches)
            if (here.isEmpty()) return null
            return (listOf(here) + listOfNotNull(toward?.let { "toward $it" }))
                .joinToString(", ")
        }

        fun stats(now: Double): Stats? {
            val last = points.lastOrNull() ?: return null
            val first = points.first()
            var meters = 0.0
            for (i in 1 until points.size) meters += Geo.meters(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            var speed: Double? = null
            var i = points.size - 1
            while (i >= 0 && points[i].t >= last.t - 10) {
                val v = speedAt(i)
                if (v != null) {
                    speed = v
                    break
                }
                i--
            }
            var max5: Double? = null
            i = points.size - 1
            while (i >= 0 && points[i].t >= last.t - 300) {
                // Over 60 m/s is a GPS jump, not a rider.
                val v = speedAt(i)
                if (v != null && v <= 60) max5 = maxOf(max5 ?: 0.0, v)
                i--
            }
            val hr = points.lastOrNull { it.hr != null && it.t >= last.t - 30 }?.hr
            return Stats(last, now - last.t, speed, max5, hr, meters, last.t - first.t)
        }
    }

    /** m/s for speeds. */
    data class Stats(
        val last: OutRider.Pt,
        val age: Double,
        val speed: Double?,
        val max5: Double?,
        val hr: Int?,
        val meters: Double,
        val seconds: Double,
    )

    /**
     * Merge a poll. A full poll (after=0) also drops riders no longer in it; a rider's new session starts a new trail.
     * Follow it with [applyPicks] for this phone's own destination picks (#136).
     */
    fun take(feed: LiveFeed, full: Boolean): LiveTrails {
        var after = this.after
        val next = HashMap(riders)
        val seen = HashSet<String>()
        for (s in feed.riders) {
            seen += s.rider
            var t = next[s.rider]
            if (t == null || t.session != s.session) t = Trail(s.rider, s.session)
            val byT = LinkedHashMap<Double, OutRider.Pt>()
            for (p in t.points) byT[p.t] = p
            for (p in s.points) {
                if (p.size < 3) continue
                val pt = p[0] ?: continue
                val lat = p[1] ?: continue
                val lon = p[2] ?: continue
                byT[pt] = OutRider.Pt(pt, lat, lon, p.getOrNull(3), p.getOrNull(4)?.toInt())
                after = maxOf(after, pt)
            }
            next[s.rider] = t.copy(
                spot = s.spot,
                started = s.started ?: t.started,
                ended = s.ended,
                isReplay = s.replay != null,
                replayOf = s.replay?.let { it.started ?: 0.0 },
                state = s.state ?: if (s.ended != null) "ended" else "live",
                foil = s.foil, emoji = s.emoji, destination = s.destination, eta = s.eta, message = s.message,
                ridersDestination = s.destination, ridersEta = s.eta, picked = false, route = s.route,
                points = byT.values.sortedBy { it.t },
            )
        }
        // Every poll lists every live escort: gone from it, gone here.
        val es = feed.escorts?.let { list ->
            list.mapNotNull { e ->
                val byT = LinkedHashMap<Double, OutRider.Pt>()
                escorts[e.session]?.points?.forEach { byT[it.t] = it }
                for (p in e.pts) { byT[p.t] = p; after = maxOf(after, p.t) }
                val newest = byT.keys.maxOrNull() ?: return@mapNotNull null
                e.session to EscortTrail(e.trimmed, byT.values.filter { newest - it.t <= EscortTrail.TAIL }.sortedBy { it.t })
            }.toMap()
        } ?: escorts
        return LiveTrails(if (full) next.filterKeys { it in seen } else next, after, feed.now, es)
    }

    /** Riders with points, live ones first (#59), by name. */
    val shown: List<Trail> get() = riders.values.filter { it.points.isNotEmpty() }.sortedWith(compareBy<Trail> { it.finished }.thenBy { it.rider })
}
