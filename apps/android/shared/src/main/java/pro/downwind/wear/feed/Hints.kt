package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.SerialName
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

/**
 * One hint from an escort. Since #171 an escort writes its own messages (kind message, with text, an emoji, a color,
 * and whether the rider must acknowledge it); the six fixed hints are saved messages now ([EscortMessage.starting]),
 * sent with their old kind too so older apps still show them. Messages grow: a field this app doesn't know is passed
 * over, and one with a `when` (#172, shown on a condition) is held, never shown early.
 */
@Serializable
data class EscortHint(
    val id: String,
    /** Sent at (epoch seconds). */
    val t: Double,
    /** A Kind's id; an unknown one (a newer server) is passed over. */
    val kind: String = Kind.MESSAGE.id,
    /** The riders it's for; none: all the escort is with. */
    val to: List<String>? = null,
    /** Where, for a hazard or a place to head for. */
    val lat: Double? = null,
    val lon: Double? = null,
    /** The escort's own words (#171), at most 40 characters. */
    val text: String? = null,
    val emoji: String? = null,
    /** A [HintColor] id. */
    val color: String? = null,
    /** The rider must acknowledge it. */
    val ack: Boolean? = null,
    /** "escort": its arrow points at the escort (Come to the boat). */
    val point: String? = null,
    /** Who acknowledged it and when (rider → epoch seconds), in the escort's listing. */
    val seen: Map<String, Double>? = null,
    /** A condition to show it on (#172): any this app gets holds the hint. */
    @SerialName("when") val condition: JsonElement? = null,
) {
    enum class Kind(val id: String, val words: String, val emoji: String) {
        WIDER("wider", "Go wider", "⬆️"),
        COME_IN("in", "Come in", "⬇️"),
        HAZARD("hazard", "Hazard", "⚠️"),
        HERE("here", "Head here", "📍"),
        BOAT("boat", "Come to the boat", "🛥️"),
        WAIT("wait", "Wait / regroup", "✋"),
        MESSAGE("message", "Message", "💬");

        /** Sent with a place (picked on the escort's map). */
        val placed: Boolean get() = this == HAZARD || this == HERE

        /** Shows a live arrow and distance: to the place, or to the escort. */
        val arrow: Boolean get() = this == HAZARD || this == HERE || this == BOAT

        companion object {
            fun of(id: String): Kind? = entries.firstOrNull { it.id == id }
        }
    }

    val known: Kind? get() = Kind.of(kind)

    /** This app can show it: a kind it knows, with its words, and no condition it can't check. */
    val showable: Boolean
        get() {
            val k = known ?: return false
            if (condition != null && condition !is JsonNull) return false
            return k != Kind.MESSAGE || !text.isNullOrEmpty()
        }

    /** "Take a breath", or a fixed hint's words. */
    val title: String get() = text ?: known?.words ?: ""
    val symbol: String get() = emoji ?: known?.emoji ?: "💬"
    val tint: HintColor get() = color?.let { HintColor.of(it) } ?: if (known == Kind.HAZARD) HintColor.ORANGE else HintColor.BLUE
    val needsAck: Boolean get() = ack == true
    val isHazard: Boolean get() = known == Kind.HAZARD
    /** Points at the escort itself. */
    val toEscort: Boolean get() = point == "escort" || known == Kind.BOAT
    /** Shows a live arrow and distance: to its place, or to the escort. */
    val arrow: Boolean get() = toEscort || (lat != null && lon != null)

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

/** An escort message's color (#171): one of seven, so it reads on a watch. */
enum class HintColor(val id: String, val argb: Long) {
    BLUE("blue", 0xFF0A84FF),
    RED("red", 0xFFFF3B30),
    ORANGE("orange", 0xFFFF9F0A),
    YELLOW("yellow", 0xFFFFD60A),
    GREEN("green", 0xFF34C759),
    TEAL("teal", 0xFF30B0C7),
    PURPLE("purple", 0xFF5E5CE6);

    /** Black words on it read better than white. */
    val darkText: Boolean get() = this == YELLOW

    companion object {
        fun of(id: String): HintColor? = entries.firstOrNull { it.id == id }
    }
}

/** A message an escort keeps to send again (#171): picked from a list, or written on the spot and saved. */
@Serializable
data class EscortMessage(
    val id: String = UUID.randomUUID().toString(),
    val text: String,
    val emoji: String,
    val color: String = HintColor.BLUE.id,
    /** The rider must acknowledge it. */
    val ack: Boolean = false,
    /** Sent with a place picked on the map. */
    val place: Boolean = false,
    /** Its arrow points at the escort. */
    val toEscort: Boolean = false,
    /** The fixed hint it stands for, for apps from before #171. */
    val kind: String? = null,
) {
    val tint: HintColor get() = HintColor.of(color) ?: HintColor.BLUE

    fun hint(t: Double, to: List<String> = emptyList(), at: Pair<Double, Double>? = null): EscortHint {
        val p = if (place) at else null
        return EscortHint(
            UUID.randomUUID().toString(), t, kind ?: EscortHint.Kind.MESSAGE.id, to.ifEmpty { null }, p?.first, p?.second,
            text = text, emoji = emoji, color = color, ack = if (ack) true else null, point = if (toEscort) "escort" else null,
        )
    }

    companion object {
        /** At most this long, to fit a watch in big type (dwp-api's maxHintText). */
        const val MAX_TEXT = 40

        /** What a new escort starts with: the old six, and a few more. */
        val starting = listOf(
            EscortMessage("wider", "Go wider", "⬆️", "blue", kind = "wider"),
            EscortMessage("boat", "Come to the boat", "🛥️", "blue", ack = true, toEscort = true, kind = "boat"),
            EscortMessage("stop", "STOP", "✋", "red", ack = true),
            EscortMessage("look", "Look around", "👀", "teal"),
            EscortMessage("breath", "Take a breath", "🌬️", "green"),
            EscortMessage("hazard", "Hazard here", "⚠️", "orange", place = true, kind = "hazard"),
            EscortMessage("here", "Head here", "📍", "blue", place = true, kind = "here"),
            EscortMessage("in", "Come in", "⬇️", "blue", kind = "in"),
            EscortMessage("wait", "Wait, regroup", "⏸️", "purple", kind = "wait"),
        )

        /** The composer's emoji. */
        val emojis = listOf("⬆️", "⬇️", "⬅️", "➡️", "✋", "👀", "🌬️", "🛥️", "⚠️", "🦈", "🐢", "🌊", "💨", "⏸️", "👍", "🆘")
    }
}

/** A hint as the watch and phone show it. */
data class HintNow(
    val hint: EscortHint,
    /** The escort's name and icon ("Ka'a boat", 🛥️). */
    val from: String,
    val icon: String,
    /** To the place or the escort, from here. */
    val meters: Double? = null,
    val bearing: Double? = null,
    /** Fills the screen (new, waiting for its acknowledgement, or a hazard close by); else it only shows in the Route field, as an arrow. */
    val full: Boolean,
    /** A cue that only says to look (waiting for an acknowledgement). */
    val reminder: Boolean = false,
) {
    /** "Go wider", "Hazard here 250 m". */
    val words: String
        get() {
            val m = meters
            if (!hint.arrow || m == null) return hint.title
            val (v, u) = Geo.distance(m)
            return "${hint.title} $v $u"
        }

    /** What the watch or phone says: "Ka'a boat: go wider". */
    val spoken: String
        get() {
            if (reminder) return LOOK_WORDS
            var w = hint.title.replace(" / ", " and ")
            if (w != w.uppercase()) w = w.take(1).lowercase() + w.drop(1)
            val m = meters
            if (hint.arrow && m != null) w += ", ${(m / 10).roundToInt() * 10} meters"
            return "$from: $w"
        }

    companion object {
        /** What a waiting acknowledgement says every few seconds (Dustin 2026-12-23). */
        const val LOOK_WORDS = "Message from your escort, look at your watch"
    }
}

/** The hints for this rider from the escorts nearby, from one reply to the next: which to show at each moment, and when to cue (tap, say) again. */
class HintTracker {
    companion object {
        /** As dwp-api's hintShown. */
        const val SHOWN = 600.0
        /** A message with no acknowledgement fills the screen this long… */
        const val SCREEN = 60.0
        /** …cued when it comes and this often while it shows (Dustin 2026-12-23). */
        const val AGAIN = 15.0
        /** One waiting for its acknowledgement says to look this often. */
        const val NAG = 5.0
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
                e.hints.filter { it.showable && it.isFor(me, e.riders) }.map { e to it }
            }.sortedBy { it.second.t }
        }
    }

    private class Held(var hint: EscortHint, var escort: Escort, val came: Double, var cuedAt: Double? = null)

    private val held = HashMap<String, Held>()
    private val done = HashSet<String>()
    private val ackList = ArrayList<String>()

    /** Acknowledged, until a batch has told the escort (LiveSender). */
    val acks: List<String> @Synchronized get() = ackList.toList()

    /** A reply's escorts at `now`. Returns the newest hint not held before. */
    @Synchronized
    fun take(escorts: List<Escort>, me: String?, trusted: List<String>, now: Double): EscortHint? {
        var fresh: EscortHint? = null
        for ((e, h) in pairs(escorts, me, trusted)) {
            if (now - h.t >= SHOWN) continue
            val old = held[h.id]
            if (old == null && h.id !in done) fresh = h
            held[h.id] = Held(h, e, old?.came ?: now, old?.cuedAt)
        }
        // An escort's newer position moves a Come to the boat arrow.
        for (h in held.values) {
            escorts.firstOrNull { it.session == h.escort.session && it.latest != null }?.let { h.escort = it }
        }
        held.values.removeAll { now - it.hint.t >= SHOWN }
        return fresh
    }

    /** Put away what's showing (a tap, the crown, a button): acknowledged when it asked to be. */
    @Synchronized
    fun dismiss(id: String) {
        if (!done.add(id)) return
        if (held[id]?.hint?.needsAck == true) ackList += id
    }

    /** The escort has been told of these. */
    @Synchronized
    fun told(ids: List<String>) {
        ackList.removeAll(ids.toSet())
    }

    /** The hint to show at t from here: the newest that fills the screen, else the newest arrow not yet reached. Reaching a place ends its arrow. */
    @Synchronized
    fun now(t: Double, lat: Double?, lon: Double?): HintNow? {
        val full = ArrayList<HintNow>()
        var arrow: HintNow? = null
        for (h in held.values.sortedBy { it.hint.t }) {
            if (h.hint.id in done || t - h.hint.t >= SHOWN) continue
            val waiting = h.hint.needsAck
            val to: Pair<Double, Double>? = if (h.hint.toEscort) h.escort.latest?.let { it.lat to it.lon }
            else h.hint.lat?.let { a -> h.hint.lon?.let { a to it } }
            var n = HintNow(h.hint, h.escort.title, h.escort.icon, full = waiting || t - h.came < SCREEN)
            if (lat != null && lon != null && to != null) {
                n = n.copy(meters = Geo.meters(lat, lon, to.first, to.second), bearing = Geo.bearing(lat, lon, to.first, to.second))
            }
            val m = n.meters
            if (h.hint.isHazard && m != null && m < HAZARD_NEAR) n = n.copy(full = true)
            if (!h.hint.isHazard && !waiting && h.hint.arrow && m != null && m < ARRIVED) {
                done += h.hint.id
                continue
            }
            if (n.full) full += n else if (h.hint.arrow && m != null) arrow = n
        }
        // one waiting for its acknowledgement comes first
        return full.lastOrNull { it.hint.needsAck } ?: full.lastOrNull() ?: arrow
    }

    /** What to cue at t, if anything: a hint when it first shows (its words), then again every AGAIN seconds while it fills the screen, or every NAG seconds saying to look while it waits for its acknowledgement. */
    @Synchronized
    fun due(t: Double, lat: Double?, lon: Double?): HintNow? {
        var n = now(t, lat, lon) ?: return null
        if (!n.full) return null
        val h = held[n.hint.id] ?: return null
        val c = h.cuedAt
        if (c != null) {
            if (t - c < if (n.hint.needsAck) NAG else AGAIN) return null
            n = n.copy(reminder = n.hint.needsAck)
        }
        h.cuedAt = t
        return n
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

    /**
     * Whom to take hints from: the list, and with [crews] on, everyone in the rider's crews too (an escort shared by a
     * crew mate, under their rider name; guests' names have a hyphen no rider's has).
     */
    fun effective(list: List<String>, crewRiders: Set<String>, crews: Boolean): List<String> =
        if (!crews) list else crewRiders.sorted().fold(list) { l, r -> set(l, r, true) }

    /** Trusted only for being in one of the rider's crews: not on the list. */
    fun byCrew(list: List<String>, name: String, crewRiders: Set<String>, crews: Boolean): Boolean =
        crews && !has(list, name) && name.lowercase() in crewRiders

    /** Adds one, dropping any earlier one for the same escort. */
    fun adding(edits: List<TrustEdit>, e: TrustEdit): List<TrustEdit> =
        edits.filterNot { it.name.equals(e.name, ignoreCase = true) } + e
}
