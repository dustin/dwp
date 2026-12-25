package pro.downwind.wear.feed

import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/**
 * A made-up escort for trying escort messages and places without a second phone (Dustin 2026-12-25: a simulated run
 * where you can pop in avoid and seek messages). Debug builds' run screen has a Fake escort button: each pick adds a
 * hint placed from where the run is and the way it's going, and Nearby feeds the escort straight into the rider's
 * HintTracker, so the takeover, the guidance page and cues work as on the water. Nothing goes to dwp-api. Mirrors
 * apps/apple/DwpFeed/Sources/DwpFeed/FakeEscort.swift.
 */
class FakeEscort {
    enum class Pick(val words: String) {
        HAZARD_AHEAD("⚠️ Hazard 300 m ahead"),
        HAZARD_LEFT("⚠️ Hazard 250 m ahead, a bit left"),
        HAZARD_RIGHT("🦈 Shark 400 m ahead, a bit right"),
        GO_AHEAD("📍 Go here, 800 m ahead"),
        GO_RIGHT("📍 Go here, 600 m to the right"),
        GO_LEFT("📍 Meet here, 500 m behind left"),
        BOAT("🛥️ Come to the boat (acknowledge)"),
        STOP("✋ STOP (acknowledge)"),
    }

    private val list = ArrayList<EscortHint>()
    /** Where the boat sits: set by the first pick, 400 m behind and to the left. */
    private var boat: Pair<Double, Double>? = null

    /** The ids of its hints, to keep out of what the run tells dwp-api. */
    val ids: List<String> @Synchronized get() = list.map { it.id }

    /** Add a pick at t, placed from (lat, lon) going [course] (north when not moving). */
    @Synchronized
    fun add(p: Pick, t: Double, lat: Double, lon: Double, course: Double?) {
        val c = course ?: 0.0
        if (boat == null) boat = moved(lat, lon, c + 225, 400.0)
        fun at(off: Double, m: Double) = moved(lat, lon, c + off, m)
        val id = "fake-${t.toLong()}-${list.size}"
        list += when (p) {
            Pick.HAZARD_AHEAD -> place(id, t, "hazard", "Hazard here", "⚠️", "orange", at(0.0, 300.0), "avoid")
            Pick.HAZARD_LEFT -> place(id, t, "hazard", "Hazard here", "⚠️", "orange", at(-12.0, 250.0), "avoid")
            Pick.HAZARD_RIGHT -> place(id, t, "message", "Shark", "🦈", "red", at(10.0, 400.0), "avoid")
            Pick.GO_AHEAD -> place(id, t, "here", "Head here", "📍", "blue", at(0.0, 800.0), "go")
            Pick.GO_RIGHT -> place(id, t, "here", "Head here", "📍", "blue", at(90.0, 600.0), "go")
            Pick.GO_LEFT -> place(id, t, "message", "Meet here", "📍", "teal", at(225.0, 500.0), "go")
            Pick.BOAT -> EscortHint(id, t, "boat", text = "Come to the boat", emoji = "🛥️", color = "blue", ack = true, point = "escort")
            Pick.STOP -> EscortHint(id, t, "message", text = "STOP", emoji = "✋", color = "red", ack = true)
        }
    }

    private fun place(id: String, t: Double, kind: String, text: String, emoji: String, color: String, at: Pair<Double, Double>, aim: String) =
        EscortHint(id, t, kind, lat = at.first, lon = at.second, text = text, emoji = emoji, color = color, aim = aim)

    /** The escort as a reply would list it at t, with this rider ([me]), or null before the first pick. */
    @Synchronized
    fun escort(t: Double, me: String): Escort? {
        val b = boat ?: return null
        return Escort(NAME, SESSION, "Fake escort", "🛥️", listOf(me), t, listOf(listOf(t, b.first, b.second, 0.0)),
            list.filter { t - it.t < HintTracker.SHOWN })
    }

    companion object {
        /** Its name, trusted for its hints whatever the rider trusts. */
        const val NAME = "fake-escort"
        const val SESSION = "fake-escort-session"

        /** (lat, lon) moved [meters] toward [bearing] (degrees true). */
        fun moved(lat: Double, lon: Double, bearing: Double, meters: Double): Pair<Double, Double> {
            val r = 6_371_000.0
            val rad = Math.PI / 180
            val d = meters / r
            val b = bearing * rad
            val p1 = lat * rad
            val l1 = lon * rad
            val p2 = asin(sin(p1) * cos(d) + cos(p1) * sin(d) * cos(b))
            val l2 = l1 + atan2(sin(b) * sin(d) * cos(p1), cos(d) - sin(p1) * sin(p2))
            return p2 / rad to l2 / rad
        }
    }
}
