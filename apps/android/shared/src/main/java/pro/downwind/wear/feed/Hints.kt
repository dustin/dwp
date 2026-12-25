package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.SerialName
import java.util.UUID
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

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
    /** Whose device took it to show and when (rider → epoch seconds), in the escort's listing (#171 receipts). */
    val got: Map<String, Double>? = null,
    /** A condition to show it on (#172): any this app gets holds the hint. */
    @SerialName("when") val condition: JsonElement? = null,
    /** For one with a place: "go" (steer there) or "avoid" (steer clear), an [Aim]'s id. None: a hazard is avoided, any other place gone to. */
    val aim: String? = null,
) {
    /** What a rider does about a place (Dustin 2026-12-24): steer to it, or clear of it. */
    enum class Aim(val id: String) {
        GO("go"), AVOID("avoid");

        companion object {
            fun of(id: String?): Aim? = entries.firstOrNull { it.id == id }
        }
    }

    /** Go to its place (or the escort), or avoid it; null when it has no place. */
    val placeAim: Aim?
        get() {
            if (toEscort) return Aim.GO
            if (lat == null || lon == null) return null
            return Aim.of(aim) ?: if (isHazard) Aim.AVOID else Aim.GO
        }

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

    /** The same message as [other], sent again within [REPEAT_WINDOW]: same words, emoji, kind, place and riders. */
    fun repeats(other: EscortHint): Boolean =
        kotlin.math.abs(t - other.t) <= REPEAT_WINDOW && kind == other.kind && title == other.title && symbol == other.symbol &&
            lat == other.lat && lon == other.lon && placeAim == other.placeAim &&
            (to ?: emptyList()).map { it.lowercase() }.toSet() == (other.to ?: emptyList()).map { it.lowercase() }.toSet()

    /** How it's doing with each rider it went to, for the escort (#171 receipts): those it was for, then anyone else whose device took it. */
    fun receipts(targets: List<String>, through: Boolean): List<HintReceipt> {
        val names = ArrayList<String>()
        for (n in targets + (got ?: emptyMap()).keys.sorted() + (seen ?: emptyMap()).keys.sorted()) {
            if (names.none { it.equals(n, ignoreCase = true) }) names += n
        }
        fun at(m: Map<String, Double>?, n: String) = m?.entries?.firstOrNull { it.key.equals(n, ignoreCase = true) }?.value
        return names.map { n ->
            val s = at(seen, n)
            val g = at(got, n)
            when {
                s != null -> HintReceipt(n, HintReceipt.State.ACKNOWLEDGED, maxOf(0.0, s - t))
                g != null -> HintReceipt(n, HintReceipt.State.GOT, maxOf(0.0, g - t))
                else -> HintReceipt(n, if (through) HintReceipt.State.SENT else HintReceipt.State.SENDING, null)
            }
        }
    }

    /** Whether it's for this rider: to them, or to nobody in particular and they're among those the escort is with (or it's with nobody named). */
    fun isFor(me: String, with: List<String>): Boolean {
        val m = me.lowercase()
        val t = to
        if (!t.isNullOrEmpty()) return t.any { it.lowercase() == m }
        return with.isEmpty() || with.any { it.lowercase() == m }
    }

    companion object {
        /** Sending the same message again this soon is a repeat: the escort's phone doesn't send it, and a rider's watch shows it as the one before. */
        const val REPEAT_WINDOW = 30.0

        fun make(t: Double, kind: Kind, to: List<String> = emptyList(), at: Pair<Double, Double>? = null) =
            EscortHint(UUID.randomUUID().toString(), t, kind.id, to.ifEmpty { null }, at?.first, at?.second)
    }
}

/** Where a message stands with one rider, as its escort sees it. */
data class HintReceipt(val rider: String, val state: State, /** Seconds after it was sent. */ val after: Double?) {
    enum class State(val id: String) {
        /** Not yet through to the server. */
        SENDING("sending"),
        /** On the server; the rider's device hasn't taken it yet. */
        SENT("sent"),
        /** The rider's watch or phone has it on screen. */
        GOT("got"),
        /** The rider acknowledged it. */
        ACKNOWLEDGED("acknowledged"),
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
    /** With a place: go there or keep clear ([EscortHint.Aim]); null as its kind says. */
    val aim: String? = null,
) {
    val tint: HintColor get() = HintColor.of(color) ?: HintColor.BLUE

    /** What its place asks of the rider: as set, else a hazard is avoided and any other place gone to. */
    val placeAim: EscortHint.Aim?
        get() = if (!place) null else EscortHint.Aim.of(aim) ?: if (kind == EscortHint.Kind.HAZARD.id) EscortHint.Aim.AVOID else EscortHint.Aim.GO

    fun hint(t: Double, to: List<String> = emptyList(), at: Pair<Double, Double>? = null): EscortHint {
        val p = if (place) at else null
        return EscortHint(
            UUID.randomUUID().toString(), t, kind ?: EscortHint.Kind.MESSAGE.id, to.ifEmpty { null }, p?.first, p?.second,
            text = text, emoji = emoji, color = color, ack = if (ack) true else null, point = if (toEscort) "escort" else null,
            aim = if (p != null) placeAim?.id else null,
        )
    }

    companion object {
        /** At most this long, to fit a watch in big type (dwp-api's maxHintText). */
        const val MAX_TEXT = 40

        /** Text cut to what dwp-api takes: MAX_TEXT code points, as it counts them, never half of one (dwp #204). */
        fun fit(s: String): String {
            if (s.codePointCount(0, s.length) <= MAX_TEXT) return s
            return s.substring(0, s.offsetByCodePoints(0, MAX_TEXT))
        }

        /** What a new escort starts with: the old six, and a few more. */
        val starting = listOf(
            EscortMessage("wider", "Go wider", "⬆️", "blue", kind = "wider"),
            EscortMessage("boat", "Come to the boat", "🛥️", "blue", ack = true, toEscort = true, kind = "boat"),
            EscortMessage("stop", "STOP", "✋", "red", ack = true),
            EscortMessage("look", "Look around", "👀", "teal"),
            EscortMessage("breath", "Take a breath", "🌬️", "green"),
            EscortMessage("hazard", "Hazard here", "⚠️", "orange", place = true, kind = "hazard", aim = "avoid"),
            EscortMessage("here", "Head here", "📍", "blue", place = true, kind = "here", aim = "go"),
            EscortMessage("in", "Come in", "⬇️", "blue", kind = "in"),
            EscortMessage("wait", "Wait, regroup", "⏸️", "purple", kind = "wait"),
        )

        /** The composer's emoji. */
        val emojis = listOf("⬆️", "⬇️", "⬅️", "➡️", "✋", "👀", "🌬️", "🛥️", "⚠️", "🦈", "🐢", "🌊", "💨", "⏸️", "👍", "🆘")
    }
}

/**
 * An escort's place on the course guidance page (Dustin 2026-12-24): steer to a place to go, clear of a place to
 * avoid, with cues as the course's. [HintTracker.guide] picks it. Mirrors PlaceGuide in Hints.swift.
 */
data class PlaceGuide(
    val hint: EscortHint,
    /** The escort's name and icon. */
    val from: String,
    val icon: String,
    val state: State,
    val meters: Double,
    val bearing: Double,
    /** The run's course over ground (degrees true) when moving. */
    val course: Double? = null,
    /** Degrees from the course to the place, −180…180, + to the right; null when not moving. */
    val off: Double? = null,
    /** The way to steer; null: straight on, or no course to steer by. */
    val steer: Guidance.Side? = null,
    /** Heading well off a place to go (past TURN_DEG, held to TURN_HOLD). */
    val turning: Boolean = false,
    /** Set when the rider is to be told now. */
    val cue: Cue? = null,
    /** Seconds since the escort's position was sent, going to the escort (Come to the boat); null for a fixed place. */
    val age: Double? = null,
) {
    enum class State(val id: String) { GO("go"), AHEAD("ahead"), INSIDE("inside"), REACHED("reached"), CLEAR("clear") }
    enum class Cue(val id: String) { AHEAD("ahead"), INSIDE("inside"), CLEAR("clear"), TURN("turn"), REACHED("reached") }

    /** What it's called: "Hazard" for the fixed hazard, else its words ("Reef", "Head here"). */
    val name: String get() = if (hint.isHazard && (hint.text == null || hint.text == "Hazard here")) "Hazard" else hint.title

    /** Its name inside a sentence: "hazard", "reef"; all capitals kept ("STOP"). */
    private val midName: String get() = if (name == name.uppercase()) name else name.take(1).lowercase() + name.drop(1)

    /** The big words: "Veer left", "Turn right", "Straight on", "Keep clear". */
    /** Inside a place to avoid with the course already taking the rider away from it (it's behind them): keep going, not turn (dwp #208). */
    val leaving: Boolean get() = state == State.INSIDE && off?.let { abs(it) > 90 } == true

    val headline: String
        get() = when (state) {
            State.REACHED -> "You're there"
            State.CLEAR -> "Clear of $midName"
            State.GO -> if (off == null) hint.title else steer?.let { (if (turning) "Turn " else "Veer ") + it.id } ?: "Straight on"
            State.AHEAD -> steer?.let { "Veer ${it.id}" } ?: "Keep clear"
            State.INSIDE -> steer?.let { "Turn ${it.id}" } ?: if (leaving) "Keep going" else "Keep clear"
        }

    /** The line under it: "Head here · 600 m", "Hazard ahead · 300 m". */
    val words: String
        get() {
            val (v, u) = Geo.distance(meters)
            return when (state) {
                State.GO -> "${hint.title} · $v $u" + (HintTracker.old(age, false)?.let { " · $it" } ?: "")
                State.AHEAD -> "$name ahead · $v $u"
                State.INSIDE -> "$name · $v $u · keep clear"
                State.REACHED -> hint.title
                State.CLEAR -> "$name · $v $u behind"
            }
        }

    /** Degrees to turn the page's arrow (0: straight ahead): at a place to go; the way to steer from one to avoid. Null: nothing to turn it by. */
    fun turn(heading: Double?): Double? = when (state) {
        State.REACHED, State.CLEAR -> null
        State.GO -> (course ?: heading)?.let { Radar.turn(bearing, it) }
        State.AHEAD, State.INSIDE -> {
            val s = steer
            if (s != null) {
                val a = if (state == State.INSIDE) 90.0 else 45.0
                if (s == Guidance.Side.RIGHT) a else 360 - a
            } else heading?.let { Radar.turn(bearing + 180, it) }
        }
    }

    /** What the watch or phone says for its cue: "Hazard ahead, 300 meters, veer left", "Head here, turn right, 600 meters". */
    val spoken: String
        get() {
            val m = (meters / 10).roundToInt() * 10
            return when (cue ?: Cue.AHEAD) {
                Cue.AHEAD -> "$name ahead, $m meters" + (steer?.let { ", veer ${it.id}" } ?: ", keep clear")
                Cue.INSIDE -> "$name, " + (steer?.let { "turn ${it.id}" } ?: if (leaving) "keep going" else "keep clear")
                Cue.CLEAR -> headline
                Cue.TURN -> "${hint.title}, turn ${steer?.id ?: "around"}, $m meters" + (HintTracker.old(age, true)?.let { ", $it" } ?: "")
                Cue.REACHED -> "${hint.title}, you're there"
            }
        }
}

/** What the guidance page shows: the course, or an escort's place. Mirrors GuideScreen in Hints.swift. */
sealed class GuideScreen {
    data class Route(val route: RouteNow, val state: Guidance.State) : GuideScreen()
    data class Place(val place: PlaceGuide) : GuideScreen()

    /** The page is turned to when this changes to something new: the course near or off, a place to avoid in the way or inside it, a new place to go. */
    val jump: String?
        get() = when (this) {
            is Route -> if (state == Guidance.State.ON) null else "route-${state.id}"
            is Place -> when (place.state) {
                PlaceGuide.State.AHEAD, PlaceGuide.State.INSIDE, PlaceGuide.State.GO -> "place-${place.state.id}-${place.hint.id}"
                else -> null
            }
        }

    companion object {
        /** A place to avoid in the way comes first, then the course near or off an edge, then a place to go, then Back on course; null: no page. */
        fun pick(route: RouteNow?, place: PlaceGuide?, t: Double): GuideScreen? {
            val rs = route?.screen(t)
            if (place != null && (place.state == PlaceGuide.State.AHEAD || place.state == PlaceGuide.State.INSIDE)) return Place(place)
            if (route != null && rs != null && rs != Guidance.State.ON) return Route(route, rs)
            if (place != null) return Place(place)
            return if (route != null && rs != null) Route(route, rs) else null
        }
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
    /** Seconds since the escort's position was sent, pointing at the escort (Come to the boat); null for a fixed place. */
    val age: Double? = null,
) {
    /** The distance line under it: "250 m", "250 m · keep clear", "800 m · 3 min old". */
    val distance: String?
        get() {
            val m = meters
            if (!hint.arrow || m == null) return null
            val (v, u) = Geo.distance(m)
            return "$v $u" + (if (hint.isHazard) " · keep clear" else "") + (HintTracker.old(age, false)?.let { " · $it" } ?: "")
        }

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
            if (hint.arrow && m != null) {
                w += ", ${(m / 10).roundToInt() * 10} meters"
                HintTracker.old(age, true)?.let { w += ", $it" }
            }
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
        /** Not moving (no course to go by), a place to avoid this close is in the way. */
        const val HAZARD_NEAR = 200.0
        /** Places on the guidance page (Dustin 2026-12-24): a place to avoid is in the way when the run's line passes within CLEARANCE of it in the next LOOK_AHEAD meters, and the rider is inside it within INSIDE. */
        const val LOOK_AHEAD = 500.0
        const val CLEARANCE = 100.0
        const val INSIDE = 50.0
        /** Heading for a place: within this many degrees is straight on, past TURN_DEG a turn (cued, again every GO_AGAIN while it holds; it holds until back within TURN_HOLD). */
        const val STRAIGHT = 20.0
        const val TURN_DEG = 60.0
        const val TURN_HOLD = 30.0
        const val GO_AGAIN = 30.0
        /** A place to avoid in the way is cued again this often, once inside it this often. */
        const val AHEAD_AGAIN = 30.0
        const val INSIDE_AGAIN = 10.0
        /** No two place cues closer than this (as the course's); one held back is said after, if it still holds. */
        const val QUIET = 10.0
        /** You're there / Clear of it shows this long. */
        const val END_SHOWS = 3.0
        /** The escort's position is said to be old past this (dwp #206). */
        const val STALE = 60.0

        /** How old the escort's position is, once stale: "3 min old", spoken "position 3 minutes old"; null while fresh. */
        fun old(age: Double?, spoken: Boolean): String? {
            if (age == null || age < STALE) return null
            val n = maxOf(1, (age / 60).toInt())
            return if (spoken) "position $n minute${if (n == 1) "" else "s"} old" else "$n min old"
        }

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
    /** Put away: its takeover is over (a place stays on the guidance page until [placeDone]). */
    private val done = HashSet<String>()
    /** Places reached, or a newer place to go from the same escort took over. */
    private val placeDone = HashSet<String>()
    private class Told(val state: PlaceGuide.State, val turning: Boolean, val at: Double)
    /** Per place, what the rider was last told (a cue said), and when. */
    private val toldPlace = HashMap<String, Told>()
    private var lastPlaceCue: Double? = null
    /** Just reached a place or got clear of one: shown END_SHOWS. */
    private var ended: Pair<PlaceGuide, Double>? = null

    /** What the last [guide] says to tell the rider now (its cue), if anything. */
    @Volatile var say: PlaceGuide? = null
        private set

    /** What the last [guide] showed, for a rough fix to keep showing. */
    private var lastShown: PlaceGuide? = null
    /** A repeat ([EscortHint.repeats]) → the message it repeats. */
    private val repeatOf = HashMap<String, String>()
    private val ackList = ArrayList<String>()
    private val gotList = ArrayList<String>()

    /** Acknowledged, until a batch has told the escort (LiveSender). */
    val acks: List<String> @Synchronized get() = ackList.toList()

    /** Taken to show, until a batch has told the escort (#171 receipts). */
    val got: List<String> @Synchronized get() = gotList.toList()

    /** A reply's escorts at `now`. Returns the newest hint not held before. */
    @Synchronized
    fun take(escorts: List<Escort>, me: String?, trusted: List<String>, now: Double): EscortHint? {
        var fresh: EscortHint? = null
        for ((e, h) in pairs(escorts, me, trusted)) {
            if (now - h.t >= SHOWN) continue
            val old = held[h.id]
            val new = old == null && h.id !in done
            if (new) gotList += h.id
            // The escort sent it again (it didn't know the first got through): the same message, put away with it, never a new takeover.
            val first = if (new) held.values.firstOrNull { it.hint.id !in repeatOf && it.escort.session == e.session && it.hint.repeats(h) } else null
            if (first != null) {
                repeatOf[h.id] = first.hint.id
                done += h.id
                if (first.hint.id in done && h.needsAck) ackList += h.id
            } else if (new) {
                fresh = h
            }
            held[h.id] = Held(h, e, old?.came ?: now, old?.cuedAt)
        }
        // An escort's newer position moves a Come to the boat arrow.
        for (h in held.values) {
            escorts.firstOrNull { it.session == h.escort.session && it.latest != null }?.let { h.escort = it }
        }
        held.values.removeAll { now - it.hint.t >= SHOWN }
        toldPlace.keys.retainAll(held.keys)
        repeatOf.keys.retainAll(held.keys)
        return fresh
    }

    /** Put away what's showing (a tap, the crown, a button): acknowledged when it asked to be. */
    @Synchronized
    fun dismiss(id: String) {
        if (!done.add(id)) return
        if (held[id]?.hint?.needsAck == true) ackList += id
        // its repeats go with it, acknowledged too
        for ((r, first) in repeatOf.entries.sortedBy { it.key }) {
            if (first == id && held[r]?.hint?.needsAck == true && r !in ackList) ackList += r
        }
    }

    /** The escort has been told of these (acknowledged or taken). */
    @Synchronized
    fun told(ids: List<String>) {
        ackList.removeAll(ids.toSet())
        gotList.removeAll(ids.toSet())
    }

    /**
     * The hint to show at t from here: the newest that fills the screen, else the newest place not yet reached (an
     * arrow in the Route field). Putting a hint away ends its takeover, not its place (Dustin 2026-12-24): a place goes
     * once reached, or after SHOWN.
     */
    @Synchronized
    fun now(t: Double, lat: Double?, lon: Double?, accuracy: Double? = null): HintNow? {
        // a fix rougher than route guidance takes can't say a place is reached (dwp #205)
        val rough = accuracy != null && accuracy > RouteTracker.MAX_ACCURACY
        val full = ArrayList<HintNow>()
        var arrow: HintNow? = null
        for (h in held.values.sortedBy { it.hint.t }) {
            if (t - h.hint.t >= SHOWN) continue
            val place = h.hint.placeAim != null && h.hint.id !in placeDone
            val put = h.hint.id in done
            if (put && !place) continue
            val waiting = h.hint.needsAck && !put
            var n = HintNow(h.hint, h.escort.title, h.escort.icon, full = !put && (waiting || t - h.came < SCREEN))
            val to = target(h)
            if (lat != null && lon != null && to != null) {
                n = n.copy(meters = Geo.meters(lat, lon, to.first, to.second), bearing = Geo.bearing(lat, lon, to.first, to.second), age = age(h, t))
            }
            val m = n.meters
            if (h.hint.placeAim == EscortHint.Aim.GO && !waiting && !rough && m != null && m < ARRIVED) {
                placeDone += h.hint.id
                done += h.hint.id
                continue
            }
            if (n.full) full += n else if (place && m != null) arrow = n
        }
        // one waiting for its acknowledgement comes first
        return full.lastOrNull { it.hint.needsAck } ?: full.lastOrNull() ?: arrow
    }

    /** How long ago the escort sent the position a hint points at, if it points at the escort. */
    private fun age(h: Held, t: Double): Double? = if (h.hint.toEscort) h.escort.latest?.let { maxOf(0.0, t - it.t) } else null

    /** Where a hint points: its place, or the escort's latest position. */
    private fun target(h: Held): Pair<Double, Double>? =
        if (h.hint.toEscort) h.escort.latest?.let { it.lat to it.lon } else h.hint.lat?.let { a -> h.hint.lon?.let { a to it } }

    /**
     * The escorts' places on the guidance page at t (#160, Dustin 2026-12-24: "The position isn't useful if we can't
     * use the course guidance system to help with it"): a place to avoid in the way (or inside it) first, else the
     * newest place to go; else, for a few seconds, one just reached or got clear of. [course] is the run's course over
     * ground when moving. [say] is set when the rider is to be told now (a tap and the words). Mirrors Hints.swift.
     */
    @Synchronized
    fun guide(t: Double, lat: Double?, lon: Double?, course: Double?, accuracy: Double? = null): PlaceGuide? {
        // A fix rougher than route guidance takes changes nothing and says nothing: the page stays as it was (dwp #205).
        if (accuracy != null && accuracy > RouteTracker.MAX_ACCURACY && lat != null) {
            say = null
            return lastShown?.takeIf { t - it.hint.t < SHOWN }
        }
        val live = held.values.filter { it.hint.placeAim != null && it.hint.id !in placeDone && t - it.hint.t < SHOWN }.sortedBy { it.hint.t }
        // a newer place to go from the same escort takes over
        for (h in live) {
            if (h.hint.placeAim == EscortHint.Aim.GO &&
                live.any { it.hint.t > h.hint.t && it.hint.placeAim == EscortHint.Aim.GO && it.escort.session == h.escort.session }
            ) placeDone += h.hint.id
        }
        val avoid = ArrayList<PlaceGuide>()
        var go: PlaceGuide? = null
        var endCue: PlaceGuide? = null
        if (lat != null && lon != null) {
            for (h in live) {
                if (h.hint.id in placeDone) continue
                val to = target(h) ?: continue
                val aim = h.hint.placeAim ?: continue
                val m = Geo.meters(lat, lon, to.first, to.second)
                val b = Geo.bearing(lat, lon, to.first, to.second)
                val off = course?.let { c ->
                    var d = (b - c) % 360
                    if (d > 180) d -= 360 else if (d < -180) d += 360
                    d
                }
                var g = PlaceGuide(h.hint, h.escort.title, h.escort.icon, PlaceGuide.State.GO, m, b, course, off, age = age(h, t))
                val was = toldPlace[h.hint.id]
                when (aim) {
                    EscortHint.Aim.GO -> {
                        if (m < ARRIVED) {
                            placeDone += h.hint.id
                            done += h.hint.id
                            endCue = g.copy(state = PlaceGuide.State.REACHED, steer = null, cue = PlaceGuide.Cue.REACHED)
                            continue
                        }
                        val turning = off?.let { abs(it) > TURN_DEG || (was?.turning == true && abs(it) > TURN_HOLD) } ?: false
                        val steer = off?.let { if (abs(it) <= STRAIGHT) null else if (it > 0) Guidance.Side.RIGHT else Guidance.Side.LEFT }
                        g = g.copy(steer = steer, turning = turning)
                        if (turning && (was?.turning != true || t - (was?.at ?: 0.0) >= GO_AGAIN)) {
                            g = g.copy(cue = PlaceGuide.Cue.TURN)
                        } else if (!turning && was != null && was.turning) {
                            toldPlace[h.hint.id] = Told(PlaceGuide.State.GO, false, was.at)
                        }
                        go = g
                    }
                    EscortHint.Aim.AVOID -> {
                        val inWay: Boolean
                        if (m <= INSIDE) {
                            g = g.copy(state = PlaceGuide.State.INSIDE)
                            inWay = true
                        } else if (off != null) {
                            val along = m * cos(Math.toRadians(off))
                            val across = m * sin(Math.toRadians(off))
                            inWay = along > 0 && along <= LOOK_AHEAD && abs(across) < CLEARANCE
                            g = g.copy(state = PlaceGuide.State.AHEAD)
                        } else {
                            inWay = m <= HAZARD_NEAR
                            g = g.copy(state = PlaceGuide.State.AHEAD)
                        }
                        g = g.copy(steer = off?.let { if (it >= 0) Guidance.Side.LEFT else Guidance.Side.RIGHT })
                        if (g.leaving) g = g.copy(steer = null)
                        if (!inWay) {
                            if (was != null && (was.state == PlaceGuide.State.AHEAD || was.state == PlaceGuide.State.INSIDE)) {
                                toldPlace.remove(h.hint.id)
                                endCue = g.copy(state = PlaceGuide.State.CLEAR, cue = PlaceGuide.Cue.CLEAR)
                            }
                            continue
                        }
                        if (g.state == PlaceGuide.State.INSIDE) {
                            // leaving it: said once, not again every INSIDE_AGAIN (dwp #208)
                            if (was == null || was.state != PlaceGuide.State.INSIDE || (!g.leaving && t - was.at >= INSIDE_AGAIN)) g = g.copy(cue = PlaceGuide.Cue.INSIDE)
                        } else if (was == null || was.state == PlaceGuide.State.CLEAR || t - was.at >= AHEAD_AGAIN) {
                            g = g.copy(cue = PlaceGuide.Cue.AHEAD)
                        }
                        avoid += g
                    }
                }
            }
        }
        endCue?.let { ended = it to t }
        val pick = avoid.maxWithOrNull(compareBy<PlaceGuide>({ if (it.state == PlaceGuide.State.INSIDE) 1 else 0 }, { -it.meters })) ?: go
        var out = pick
        val e = ended
        if (out == null && e != null && t - e.second < END_SHOWS) out = e.first
        // what to say now: the page's own cue, else a place just reached or got clear of
        var cue = if (pick?.cue != null) pick else endCue
        val c0 = cue?.cue
        val q = lastPlaceCue
        if (c0 != null && q != null && t - q < QUIET && c0 != PlaceGuide.Cue.REACHED && c0 != PlaceGuide.Cue.INSIDE) {
            cue = null // held back: said once the gap is up, if it still holds
        }
        val c = cue?.cue
        if (cue != null && c != null) {
            lastPlaceCue = t
            if (c == PlaceGuide.Cue.REACHED || c == PlaceGuide.Cue.CLEAR) toldPlace.remove(cue.hint.id)
            else toldPlace[cue.hint.id] = Told(cue.state, cue.turning, t)
        }
        say = cue
        lastShown = out?.copy(cue = null)
        return lastShown
    }

    /** What to cue at t, if anything: a hint when it first shows (its words), then again every AGAIN seconds while it fills the screen, or every NAG seconds saying to look while it waits for its acknowledgement. */
    @Synchronized
    fun due(t: Double, lat: Double?, lon: Double?, accuracy: Double? = null): HintNow? {
        var n = now(t, lat, lon, accuracy) ?: return null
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
