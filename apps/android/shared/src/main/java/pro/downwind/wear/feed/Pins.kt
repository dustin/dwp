package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlin.math.abs
import kotlin.math.cos

// Pins on a run (dwp #192): the ones the watch's Action button dropped and
// the ones the rider added afterwards, with notes. run.json's pins are the
// published ones; the rider's changes go as pin:<id> edits through the
// edit queue (Edits.kt, live/API.md "Edits"), and show at once over the
// published pins until they're settled (PinEdits.shown).
// Held to testcases/pin-edits.json. As DwpFeed/Pins.swift.

/**
 * A pin as run.json has it: id is what an edit names (a recorded pin's epoch
 * milliseconds, or an added pin's UUID); km and speed are the nearest
 * reading's, null outside the kept track.
 */
@Serializable
data class RunPin(
    val id: String,
    @SerialName("tsi") val t: Double,
    val lat: Double,
    val lon: Double,
    val name: String? = null,
    val note: String? = null,
    val moved: Boolean = false,
    val added: Boolean = false,
    /** One emoji, null for 📍. */
    val icon: String? = null,
    /** More than the title (note): null for none. */
    val description: String? = null,
    /** An added pin's: on the track (at the reading nearest its time, moving along it as a recorded pin does) or off it (anywhere, its time set apart). */
    @SerialName("on_track") val onTrack: Boolean? = null,
    val km: Double? = null,
    val speed: Double? = null,
) {
    /** Whether it moves along the track (every recorded pin does). */
    val isOnTrack: Boolean get() = !added || onTrack == true

    /** What it shows as on a map. */
    val shownIcon: String get() = icon ?: PinEdits.DEFAULT_ICON

    /** What the watch or phone named it, when that says more than a press's "Marked 10:42:07": a message sent or received during the run (#251). */
    val recordedName: String? get() = name?.trim()?.takeIf { it.isNotEmpty() && !it.startsWith("Marked ") }

    /** Its title: the rider's note, else what it was recorded as. */
    val title: String? get() = note ?: recordedName
}

/** A reading of the run's track, for snapping pins to it. */
data class PinPoint(val t: Double, val lat: Double, val lon: Double)

object PinEdits {
    /** Characters in a pin's note, as the bot keeps it (edits.PIN_NOTE_MAX). */
    const val NOTE_MAX = 200

    /** A note as it's sent: trimmed, blank for none, at most NOTE_MAX. */
    fun clean(note: String?): String? = note?.trim()?.ifEmpty { null }?.take(NOTE_MAX)

    private fun num(v: Double) = JsonPrimitive(v)

    private fun edit(run: String, id: String, from: Map<String, JsonElement>, to: Map<String, JsonElement>) =
        Edit(EditSubject.RUN, run, "pin:$id", JsonObject(from), JsonObject(to))

    /** Characters in a pin's description (edits.PIN_DESCRIPTION_MAX). */
    const val DESCRIPTION_MAX = 1000

    /** A description as it's sent: trimmed, blank for none, at most DESCRIPTION_MAX. */
    fun cleanDescription(s: String?): String? = s?.trim()?.ifEmpty { null }?.take(DESCRIPTION_MAX)

    /** The pin's description. */
    fun description(run: String, pin: RunPin, to: String?) =
        edit(run, pin.id, mapOf("description" to editName(pin.description)), mapOf("description" to editName(cleanDescription(to))))

    /** A pin with no icon of its own shows this. */
    const val DEFAULT_ICON = "📍"
    /** Quick picks for a pin's icon; any one emoji goes. */
    val ICON_CHOICES = listOf("📍", "🐋", "🐢", "🐬", "🦈", "🪸", "🌊", "⚠️", "⭐", "🏄")
    /** Code points in one icon at most (edits.PIN_ICON_MAX). */
    const val ICON_MAX = 8

    /** Whether this is one emoji as the bot takes it: at most ICON_MAX code points, none ASCII, no spaces; blank (none) counts. */
    fun isIcon(s: String?): Boolean {
        val v = s.orEmpty().trim()
        return v.codePointCount(0, v.length) <= ICON_MAX && v.codePoints().noneMatch { it < 128 || Character.isWhitespace(it) }
    }

    /** An icon as it's sent: trimmed, 📍 or blank as none. */
    fun cleanIcon(s: String?): String? = s.orEmpty().trim().takeUnless { it.isEmpty() || it == DEFAULT_ICON }

    /** The pin's icon. */
    fun icon(run: String, pin: RunPin, to: String?) =
        edit(run, pin.id, mapOf("icon" to editName(pin.icon)), mapOf("icon" to editName(cleanIcon(to))))

    /** The pin's note. */
    fun note(run: String, pin: RunPin, to: String?) =
        edit(run, pin.id, mapOf("note" to editName(pin.note)), mapOf("note" to editName(clean(to))))

    /** A pin on the track moved along it: to the time of the reading nearest t. */
    fun move(run: String, pin: RunPin, t: Double, track: List<PinPoint>): Edit {
        val at = track.minByOrNull { abs(it.t - t) }?.t ?: t
        return edit(run, pin.id, mapOf("t" to num(pin.t)), mapOf("t" to num(at)))
    }

    /** An added pin off the track moved anywhere, at time t. */
    fun place(run: String, pin: RunPin, lat: Double, lon: Double, t: Double) =
        edit(run, pin.id, mapOf("t" to num(pin.t), "lat" to num(pin.lat), "lon" to num(pin.lon)),
            mapOf("t" to num(t), "lat" to num(lat), "lon" to num(lon)))

    /** An added pin off the track given a time, where it is. */
    fun time(run: String, pin: RunPin, t: Double) = edit(run, pin.id, mapOf("t" to num(pin.t)), mapOf("t" to num(t)))

    /** An added pin put on the track (at the reading nearest its time) or taken off it (staying where it is). */
    fun onTrack(run: String, pin: RunPin, on: Boolean) =
        edit(run, pin.id, mapOf("on_track" to JsonPrimitive(pin.isOnTrack)), mapOf("on_track" to JsonPrimitive(on)))

    /** How near the track (meters) a pin placed by hand goes onto it. */
    const val SNAP_METERS = 15.0

    /** The reading nearest a place, when it's within SNAP_METERS. */
    fun snap(lat: Double, lon: Double, track: List<PinPoint>): PinPoint? {
        val k = cos(Math.toRadians(lat))
        val r = track.minByOrNull { (it.lon - lon) * k * (it.lon - lon) * k + (it.lat - lat) * (it.lat - lat) } ?: return null
        val m = kotlin.math.hypot((r.lon - lon) * k, r.lat - lat) * 111_195
        return r.takeIf { m <= SNAP_METERS }
    }

    /** Deleted, or put back. */
    fun delete(run: String, pin: RunPin, deleted: Boolean) =
        edit(run, pin.id, mapOf("deleted" to JsonPrimitive(!deleted)), mapOf("deleted" to JsonPrimitive(deleted)))

    /** A pin added where the rider put it, with a new id; its time is the reading nearest the place. onTrack: put on that reading instead (the server keeps it there). */
    fun add(run: String, lat: Double, lon: Double, note: String?, track: List<PinPoint>,
            id: String = UUID.randomUUID().toString(), onTrack: Boolean = false): Edit {
        val t = nearest(lat, lon, track) ?: track.firstOrNull()?.t ?: 0.0
        val r = if (onTrack) track.firstOrNull { it.t == t } else null
        val to = buildMap<String, JsonElement> {
            put("t", num(t))
            put("lat", num(r?.lat ?: lat))
            put("lon", num(r?.lon ?: lon))
            if (r != null) put("on_track", JsonPrimitive(true))
            clean(note)?.let { put("note", JsonPrimitive(it)) }
        }
        return Edit(EditSubject.RUN, run, "pin:$id", JsonNull, JsonObject(to))
    }

    /** The time of the reading nearest a place (flat, scaled by latitude). */
    fun nearest(lat: Double, lon: Double, track: List<PinPoint>): Double? {
        val k = cos(Math.toRadians(lat))
        return track.minByOrNull { (it.lon - lon) * k * (it.lon - lon) * k + (it.lat - lat) * (it.lat - lat) }?.t
    }

    /** The run's pins with this device's unsettled pin edits on top, in the order they were made: what the run page shows. */
    fun shown(pins: List<RunPin>, run: String, log: EditLog, track: List<PinPoint>): List<RunPin> {
        val queued = log.sent.filter { it.state == "queued" && it.edit.run == run }.reversed().map { it.edit.field to it.edit.to }
        val waiting = log.outbox.filter { it.run == run }.map { it.field to it.to }
        return apply(pins, queued + waiting, track)
    }

    private val JsonElement?.n: Double? get() = (this as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
    private val JsonElement?.b: Boolean? get() = (this as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull
    private val JsonElement?.s: String? get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** pins with edits (field, to) applied in order. */
    fun apply(pins: List<RunPin>, edits: List<Pair<String, JsonElement>>, track: List<PinPoint>): List<RunPin> {
        val byId = LinkedHashMap<String, RunPin>()
        pins.forEach { byId[it.id] = it }
        val gone = mutableSetOf<String>()
        for ((field, value) in edits) {
            if (!field.startsWith("pin:")) continue
            val id = field.removePrefix("pin:").lowercase()
            val to = value as? JsonObject ?: continue
            var pin = byId[id] ?: run {
                val t = to["t"].n ?: return@run null
                val lat = to["lat"].n ?: return@run null
                val lon = to["lon"].n ?: return@run null
                RunPin(id, t, lat, lon, added = true, onTrack = to["on_track"].b ?: false)
            } ?: continue
            if ("note" in to) pin = pin.copy(note = to["note"].s)
            if ("icon" in to) pin = pin.copy(icon = to["icon"].s)
            if ("description" in to) pin = pin.copy(description = to["description"].s)
            if (pin.added) to["on_track"].b?.let { pin = pin.copy(onTrack = it) }
            val t = to["t"].n
            if (t != null) pin = pin.copy(t = t)
            if (t != null || "on_track" in to) {
                val lat = to["lat"].n
                val lon = to["lon"].n
                // On the track: at the reading nearest its time.
                val r = if (pin.isOnTrack) track.minByOrNull { abs(it.t - pin.t) } else null
                pin = when {
                    r != null -> pin.copy(lat = r.lat, lon = r.lon, moved = pin.moved || !pin.added, km = null, speed = null)
                    !pin.isOnTrack && lat != null && lon != null -> pin.copy(lat = lat, lon = lon, km = null, speed = null)
                    else -> pin.copy(km = null, speed = null)
                }
            }
            to["deleted"].b?.let { if (it) gone += id else gone -= id }
            byId[id] = pin
        }
        return byId.values.filter { it.id !in gone }.withIndex()
            .sortedWith(compareBy({ it.value.t }, { it.index })).map { it.value }
    }

    private val clock = DateTimeFormatter.ofPattern("HH:mm:ss").withZone(ZoneId.of("Pacific/Honolulu"))

    /** An edit in words, for the Edits list. */
    /** A pin as a conflict says it is now: icon (📍 for none), title and time; deleted; gone when there's no such pin. */
    fun now(v: JsonElement?): String {
        val o = v as? JsonObject ?: return "gone"
        if (o["deleted"].b == true) return "deleted"
        val at = o["t"].n?.let { "at " + clock.format(Instant.ofEpochMilli((it * 1000).toLong())) }
        return listOfNotNull(o["icon"].s ?: DEFAULT_ICON, o["note"].s, at).joinToString(" ")
    }

    fun what(e: Edit): String {
        val to = e.to as? JsonObject ?: JsonObject(emptyMap())
        fun at(t: Double) = clock.format(Instant.ofEpochMilli((t * 1000).toLong()))
        if (e.from == null || e.from == JsonNull) {
            return "Add a pin" + (if (to["on_track"].b == true) " on the track" else "") +
                (to["t"].n?.let { " at ${at(it)}" } ?: "") + (to["note"].s?.let { ": $it" } ?: "")
        }
        to["deleted"].b?.let { return if (it) "Delete a pin" else "Put a pin back" }
        val parts = buildList {
            to["on_track"].b?.let { add(if (it) "Put a pin on the track" else "Take a pin off the track") }
            to["t"].n?.let { add("Move a pin to ${at(it)}") }
            if ("note" in to) add(to["note"].s?.let { "Pin title: $it" } ?: "Pin title removed")
            if ("icon" in to) add("Pin icon ${to["icon"].s ?: DEFAULT_ICON}")
            if ("description" in to) add(if (to["description"].s == null) "Pin description removed" else "Pin description")
        }
        return if (parts.isEmpty()) "Pin" else parts.joinToString(", ")
    }
}
