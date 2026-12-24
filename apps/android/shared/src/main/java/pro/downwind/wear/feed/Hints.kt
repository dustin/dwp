package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import java.util.UUID
import kotlin.math.roundToInt

// Escort hints (dwp #164, mockup "Hints from trusted escorts", Dustin
// 2026-12-23): an escort's phone sends one-tap guidance in its live batches
// (`hints`), to one rider or all it escorts. dwp-api keeps each for ten
// minutes and lists it with the escort (api/src/API/Live.hs). A rider's
// watch and phone take them from the `near` reply of their live batches,
// only from escorts they trust (RunScreen.trustedEscorts), and show them in
// blue, the escort's color, so a hint never looks like a route alarm.
// Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Hints.swift; cases in
// testcases/escort-hints.json.

/** One hint from an escort. */
@Serializable
data class EscortHint(
    val id: String,
    /** Sent at (epoch seconds). */
    val t: Double,
    /** A Kind's id; an unknown one (a newer server) is passed over. */
    val kind: String,
    /** The riders it's for; none: all the escort is with. */
    val to: List<String>? = null,
    /** Where, for a hazard or a place to head for. */
    val lat: Double? = null,
    val lon: Double? = null,
) {
    enum class Kind(val id: String, val words: String, val emoji: String) {
        WIDER("wider", "Go wider", "⬆️"),
        COME_IN("in", "Come in", "⬇️"),
        HAZARD("hazard", "Hazard", "⚠️"),
        HERE("here", "Head here", "📍"),
        BOAT("boat", "Come to the boat", "🛥️"),
        WAIT("wait", "Wait / regroup", "✋");

        /** Sent with a place (picked on the escort's map). */
        val placed: Boolean get() = this == HAZARD || this == HERE

        /** Shows a live arrow and distance: to the place, or to the escort. */
        val arrow: Boolean get() = this == HAZARD || this == HERE || this == BOAT

        companion object {
            fun of(id: String): Kind? = entries.firstOrNull { it.id == id }
        }
    }

    val known: Kind? get() = Kind.of(kind)

    /** Whether it's for this rider: to them, or to nobody in particular and they're among those the escort is with (or it's with nobody named). */
    fun isFor(me: String, with: List<String>): Boolean {
        val m = me.lowercase()
        val t = to
        if (!t.isNullOrEmpty()) return t.any { it.lowercase() == m }
        return with.isEmpty() || with.any { it.lowercase() == m }
    }

    companion object {
        fun make(t: Double, kind: Kind, to: List<String> = emptyList(), at: Pair<Double, Double>? = null) =
            EscortHint(UUID.randomUUID().toString(), t, kind.id, to.ifEmpty { null }, at?.first, at?.second)
    }
}

/** A hint as the watch and phone show it. */
data class HintNow(
    val hint: EscortHint,
    val kind: EscortHint.Kind,
    /** The escort's name and icon ("Ka'a boat", 🛥️). */
    val from: String,
    val icon: String,
    /** To the place or the escort, from here. */
    val meters: Double? = null,
    val bearing: Double? = null,
    /** Fills the screen (new, or a hazard close by); else it only shows in the Route field, as an arrow. */
    val full: Boolean,
) {
    /** "Go wider", "Hazard 250 m", "Head here 1.2 km". */
    val words: String
        get() {
            val m = meters
            if (!kind.arrow || m == null) return kind.words
            val (v, u) = Geo.distance(m)
            return "${kind.words} $v $u"
        }

    /** What the phone says: "Ka'a boat: go wider". */
    val spoken: String
        get() {
            var w = kind.words.replace(" / ", " and ")
            w = w.take(1).lowercase() + w.drop(1)
            val m = meters
            if (kind.arrow && m != null) w += ", ${(m / 10).roundToInt() * 10} meters"
            return "$from: $w"
        }
}

/** The hints for this rider from the escorts nearby, from one reply to the next: which are new (a cue), and what to show at each fix. */
class HintTracker {
    companion object {
        /** As dwp-api's hintShown. */
        const val SHOWN = 600.0
        /** A new hint fills the screen this long. */
        const val SCREEN = 10.0
        /** A place within this is reached: its arrow goes. */
        const val ARRIVED = 50.0
        /** A hazard this close fills the screen again. */
        const val HAZARD_NEAR = 200.0

        /** The trusted escorts' hints for `me`, from a reply's escorts. */
        fun forMe(escorts: List<Escort>, me: String?, trusted: List<String>): List<EscortHint> =
            pairs(escorts, me, trusted).map { it.second }

        internal fun pairs(escorts: List<Escort>, me: String?, trusted: List<String>): List<Pair<Escort, EscortHint>> {
            if (me.isNullOrEmpty()) return emptyList()
            val trust = trusted.map { it.lowercase() }.toSet()
            return escorts.filter { it.name.lowercase() in trust }.flatMap { e ->
                e.hints.filter { it.known != null && it.isFor(me, e.riders) }.map { e to it }
            }.sortedBy { it.second.t }
        }
    }

    private class Held(val hint: EscortHint, val kind: EscortHint.Kind, var escort: Escort, val came: Double)

    private val held = HashMap<String, Held>()
    private val seen = HashSet<String>()
    private val done = HashSet<String>()

    /** A reply's escorts at `now`: the newest hint not seen before, to cue. */
    @Synchronized
    fun take(escorts: List<Escort>, me: String?, trusted: List<String>, now: Double): EscortHint? {
        var fresh: EscortHint? = null
        for ((e, h) in pairs(escorts, me, trusted)) {
            if (now - h.t >= SHOWN) continue
            val k = h.known ?: continue
            held[h.id] = Held(h, k, e, held[h.id]?.came ?: now)
            if (seen.add(h.id)) fresh = h
        }
        // An escort's newer position moves a Come to the boat arrow.
        for (h in held.values) {
            escorts.firstOrNull { it.session == h.escort.session && it.latest != null }?.let { h.escort = it }
        }
        held.values.removeAll { now - it.hint.t >= SHOWN }
        return fresh
    }

    /** Put away what's showing (a tap on it): it shows no more. */
    @Synchronized
    fun dismiss(id: String) {
        done += id
    }

    /** The hint to show at t from here: the newest that fills the screen, else the newest arrow not yet reached. Reaching a place ends its arrow. */
    @Synchronized
    fun now(t: Double, lat: Double?, lon: Double?): HintNow? {
        var full: HintNow? = null
        var arrow: HintNow? = null
        for (h in held.values.sortedBy { it.hint.t }) {
            if (h.hint.id in done || t - h.hint.t >= SHOWN) continue
            val to: Pair<Double, Double>? = if (h.kind == EscortHint.Kind.BOAT) h.escort.latest?.let { it.lat to it.lon }
            else h.hint.lat?.let { a -> h.hint.lon?.let { a to it } }
            var n = HintNow(h.hint, h.kind, h.escort.title, h.escort.icon, full = t - h.came < SCREEN)
            if (lat != null && lon != null && to != null) {
                n = n.copy(meters = Geo.meters(lat, lon, to.first, to.second), bearing = Geo.bearing(lat, lon, to.first, to.second))
            }
            val m = n.meters
            if (h.kind == EscortHint.Kind.HAZARD && m != null && m < HAZARD_NEAR) n = n.copy(full = true)
            if (h.kind != EscortHint.Kind.HAZARD && h.kind.arrow && m != null && m < ARRIVED) {
                done += h.hint.id
                continue
            }
            if (n.full) full = n else if (h.kind.arrow && m != null) arrow = n
        }
        return full ?: arrow
    }
}

/**
 * Trusting an escort on the watch, with no phone around (Dustin 2026-12-23: "we need to be able to express trust
 * with no phone"). The list lives on the phone (RunScreen.trustedEscorts) and comes to the watch with the run screen;
 * the watch keeps its own changes on top until the phone says it has them (its last [seq] taken).
 */
@Serializable
data class TrustEdit(val name: String, val on: Boolean, val seq: Long = System.currentTimeMillis())

object Trust {
    fun has(list: List<String>, name: String): Boolean = list.any { it.equals(name, ignoreCase = true) }

    fun set(list: List<String>, name: String, on: Boolean): List<String> =
        if (on) (if (has(list, name)) list else list + name) else list.filterNot { it.equals(name, ignoreCase = true) }

    fun apply(list: List<String>, edits: List<TrustEdit>): List<String> =
        edits.sortedBy { it.seq }.fold(list) { l, e -> set(l, e.name, e.on) }

    /** Adds one, dropping any earlier one for the same escort. */
    fun adding(edits: List<TrustEdit>, e: TrustEdit): List<TrustEdit> =
        edits.filterNot { it.name.equals(e.name, ignoreCase = true) } + e
}
