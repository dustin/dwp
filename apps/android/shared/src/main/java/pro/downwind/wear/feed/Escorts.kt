package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// Escorts (dwp #68): someone not riding, on a support boat say, sharing
// their position from the phone app (live/app_live.py). GET /v1/live and a
// live batch's `near` reply list them apart from riders, under `escorts`.
// Shown with an icon and a short tail: never a rider's colour or numbers.
// For now everyone sees every escort; `for` (the riders they're with) is
// shown, and is there for filtering by crews later. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/Escorts.swift.

enum class EscortKind(val id: String, val icon: String, val label: String) {
    BOAT("boat", "🛥️", "Boat"),
    JETSKI("jetski", "🚤", "Jet ski"),
    SHORE("shore", "🚩", "Shore spotter");

    companion object {
        fun of(id: String?): EscortKind? = entries.firstOrNull { it.id == id }
    }
}

@Serializable
data class Escort(
    /** Who's sharing it: a rider's name, or a device's made-up guest name. */
    val name: String,
    val session: String,
    val kind: String,
    val label: String? = null,
    /** The riders they're with. */
    @SerialName("for") val riders: List<String> = emptyList(),
    val last: Double? = null,
    /** [t, lat, lon, spd], oldest first. Emptied once taken in (trimmed). */
    val points: List<List<Double?>> = emptyList(),
) {
    val icon: String get() = EscortKind.of(kind)?.icon ?: "⚓"

    /** "Walter's boat", else the kind and who's sharing it: "Boat · Swift-honu". */
    val title: String get() = label ?: "${EscortKind.of(kind)?.label ?: "Escort"} · ${name.replaceFirstChar { it.uppercase() }}"

    /** "with Dustin, Walter", or null. */
    val with: String?
        get() = if (riders.isEmpty()) null else "with " + riders.joinToString(", ") { r -> r.replaceFirstChar { it.uppercase() } }

    val pts: List<OutRider.Pt>
        get() = points.mapNotNull { p ->
            if (p.size < 3) return@mapNotNull null
            OutRider.Pt(p[0] ?: return@mapNotNull null, p[1] ?: return@mapNotNull null, p[2] ?: return@mapNotNull null, p.getOrNull(3))
        }
    val latest: OutRider.Pt? get() = pts.lastOrNull()
    val trimmed: Escort get() = copy(points = emptyList())
}

/** An escort as Who's out and the radar keep it: where it was last. */
@Serializable
data class OutEscort(val escort: Escort, val at: OutRider.Pt)

/** An escort as seen from here. */
data class EscortRow(val escort: Escort, val meters: Double?, val bearing: Double?, val age: Double)

/** Escorts from here, nearest first (by title with no position). */
fun OutBoard.escortRows(here: Pair<Double, Double>?, now: Double): List<EscortRow> =
    escorts.map { e ->
        EscortRow(
            e.escort,
            here?.let { Geo.meters(it.first, it.second, e.at.lat, e.at.lon) },
            here?.let { Geo.bearing(it.first, it.second, e.at.lat, e.at.lon) },
            maxOf(0.0, now - e.at.t),
        )
    }.sortedWith(compareBy<EscortRow> { it.meters ?: Double.POSITIVE_INFINITY }.thenBy { it.escort.title })

/** An escort on the phone's live map: the last TAIL seconds, oldest first. */
@Serializable
data class EscortTrail(val escort: Escort, val points: List<OutRider.Pt> = emptyList()) {
    companion object {
        const val TAIL = 600.0
    }

    /** The tail as line pieces, broken at gaps like a rider's trail. */
    val lines: List<List<OutRider.Pt>>
        get() {
            val out = ArrayList<List<OutRider.Pt>>()
            var cur = ArrayList<OutRider.Pt>()
            for (p in points) {
                val l = cur.lastOrNull()
                if (l != null && p.t - l.t > LiveTrails.GAP) {
                    if (cur.size > 1) out += cur
                    cur = ArrayList()
                }
                cur += p
            }
            if (cur.size > 1) out += cur
            return out
        }
}

/** Escorts with points, by title. */
val LiveTrails.escortsShown: List<EscortTrail>
    get() = escorts.values.filter { it.points.isNotEmpty() }.sortedBy { it.escort.title }

/** What an escort's batch says about it (POST /v1/live `escort`). */
@Serializable
data class EscortInfo(val kind: String, val label: String? = null, @SerialName("for") val riders: List<String> = emptyList()) {
    companion object {
        fun of(kind: EscortKind, label: String?, riders: List<String>) =
            EscortInfo(kind.id, label?.trim()?.take(40)?.ifEmpty { null }, riders)
    }
}

/** A batch from an escort: points as a run's (hr null), and `escort`. */
@Serializable
data class EscortBody(
    val key: String,
    val session: String,
    val started: String,
    val points: List<LivePoint>,
    val ended: Boolean? = null,
    val escort: EscortInfo,
)
