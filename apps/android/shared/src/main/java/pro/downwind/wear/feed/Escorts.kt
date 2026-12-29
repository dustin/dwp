package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// Escorts (dwp #68): someone not riding, on a support boat say, sharing
// their position from the phone app (live/app_live.py). GET /public/live and a
// live batch's `near` reply list them apart from riders, under `escorts`.
// Shown with an icon and a short tail: never a rider's color or numbers.
// For now everyone sees every escort; `for` (the riders they're with) is
// shown, and is there for filtering by crews later. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/Escorts.swift.

/** An escort that picked no icon (Dustin 2026-12-06: a name and an icon of their choice). */
const val ESCORT_ICON = "🛥️"

/** The icons an escort picks from when it starts. */
val ESCORT_ICONS = listOf("🛥️", "🚤", "⛵", "🛶", "🚣", "🏄", "🪁", "🚁", "🦺", "🚩", "📷", "🐢", "🛻", "🚚", "🚐", "🚌", "🚙", "🚗")

@Serializable
data class Escort(
    /** Who's sharing it: a rider's name, or a device's made-up guest name. */
    val name: String,
    val session: String,
    /** The escort's name, if it gave one. */
    val label: String? = null,
    /** The emoji it picked (null from an older dwp-api). */
    @SerialName("icon") val picked: String? = null,
    /** The riders they're with. */
    @SerialName("for") val riders: List<String> = emptyList(),
    val last: Double? = null,
    /** [t, lat, lon, spd], oldest first. Emptied once taken in (trimmed). */
    val points: List<List<Double?>> = emptyList(),
    /** Its hints from the last ten minutes (#164, Hints.kt). */
    val hints: List<EscortHint> = emptyList(),
    /** In a reply's `crew` (unified messages): "rider" for a crew-mate's run, whose messages come as hints; "escort", or null, for an escort. */
    val role: String? = null,
) {
    val icon: String get() = picked ?: ESCORT_ICON

    /** A crew-mate riding, not an escort. */
    val isRider: Boolean get() = role == "rider"

    /** Its name ("Walter's boat"), else who's sharing it, as they're called (never re-capitalized, Dustin 2026-12-24): "Escort · swift-honu". */
    val title: String get() = label ?: if (isRider) name else "Escort · $name"

    /** "with dustin, walter": their usernames as they are (dwp #213), or null. */
    val with: String?
        get() = if (riders.isEmpty()) null else "with " + riders.joinToString(", ")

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

/** What an escort's batch says about it (POST /app/live `escort`). */
@Serializable
data class EscortInfo(
    val label: String? = null,
    val icon: String = ESCORT_ICON,
    @SerialName("for") val riders: List<String> = emptyList(),
) {
    companion object {
        fun of(label: String?, icon: String, riders: List<String>) = EscortInfo(label?.trim()?.take(40)?.ifEmpty { null }, icon, riders)

        /** The name a new escort starts with (Dustin 2026-12-24): the rider's real name from runs/riders.csv, else their username as it is. */
        fun defaultLabel(me: String?, ridersCsv: String?): String? {
            if (me.isNullOrEmpty()) return null
            val rows = ridersCsv?.let { Csv.parse(it) } ?: return me
            val head = rows.firstOrNull() ?: return me
            val col = Columns(head)
            return rows.drop(1).firstOrNull { col.text(it, "rider")?.equals(me, ignoreCase = true) == true }
                ?.let { col.text(it, "name")?.trim()?.ifEmpty { null } } ?: me
        }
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
    /** Hints not yet through (#164); left out when none (the encoder drops defaults). */
    val hints: List<EscortHint>? = null,
)
