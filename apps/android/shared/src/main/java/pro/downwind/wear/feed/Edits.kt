package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.Serializable
import java.util.UUID

// Queued from/to edits (dwp #175, live/API.md "Edits"): every change to a
// run or to the rider's gear is an Edit, kept in an outbox and sent until
// dwp-api acks it. Each says what the field was when the rider asked
// (from) and what it's to be (to); the bot applies it only if the field is
// still from, so an edit can be sent any number of times and late.
// The phone (phone/Edits.kt) sends them; this is the part with no network.
// Coded by hand, not @Serializable: a from that's there and null (no gear)
// isn't one that isn't there (can't know), and kotlinx reads both as null.
// As apps/apple/DwpFeed/Sources/DwpFeed/Edits.swift.

/** A name, or null for none. */
fun editName(s: String?): JsonElement = s?.let(::JsonPrimitive) ?: JsonNull

private val JsonElement?.str: String? get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
private val JsonElement?.bool: Boolean? get() = (this as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull
private val JsonElement?.num: Double? get() = (this as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
private val JsonElement?.obj: JsonObject? get() = this as? JsonObject

/** What an edit is of: a run (with its id), the rider's gear, or the rider. */
enum class EditSubject(val json: String) {
    RUN("run"), GEAR("gear"), RIDER("rider");

    companion object {
        fun of(s: String?): EditSubject? = entries.firstOrNull { it.json == s }

        /** For an edit that doesn't say (an older build's outbox, a server's from before), as dwp-api's impliedSubject. */
        fun implied(run: String?, field: String): EditSubject = when {
            run != null -> RUN
            field.substringBefore(':') == "gear-item" -> GEAR
            else -> RIDER
        }
    }
}

/** One edit, as the device keeps and sends it. */
data class Edit(
    /** What it's of; a run's edit has the run's id, the others none. */
    val subject: EditSubject,
    val run: String?,
    val field: String,
    /** What the field was. null: the device can't know (a run's wing, which runs.csv doesn't carry), so it applies whatever it is. */
    val from: JsonElement?,
    val to: JsonElement,
    /** When the rider asked, epoch seconds. */
    val made: Double = System.currentTimeMillis() / 1000.0,
    /** Made when the rider asks: sending it again changes nothing. */
    val id: String = UUID.randomUUID().toString(),
) {
    fun json(): JsonObject = JsonObject(buildMap {
        put("id", JsonPrimitive(id))
        put("subject", JsonPrimitive(subject.json))
        run?.let { put("run", JsonPrimitive(it)) }
        put("field", JsonPrimitive(field))
        from?.let { put("from", it) }
        put("to", to)
        put("made", JsonPrimitive(made))
    })

    companion object {
        fun of(o: JsonObject): Edit? = runCatching {
            Edit(
                subject = EditSubject.of(o["subject"].str) ?: EditSubject.implied(o["run"].str, o["field"].str!!),
                run = o["run"].str,
                field = o["field"].str!!,
                from = o["from"],
                to = o["to"] ?: JsonNull,
                made = o["made"].num!!,
                id = o["id"].str!!,
            )
        }.getOrNull()

        /** The run's activity (a slug). */
        fun activity(run: String, from: String?, to: String) = Edit(EditSubject.RUN, run, "activity", from?.let(::JsonPrimitive), JsonPrimitive(to))

        fun downwind(run: String, from: Boolean, to: Boolean) = Edit(EditSubject.RUN, run, "downwind", JsonPrimitive(from), JsonPrimitive(to))

        /** The run's gear of a kind: a name, or null for none. from null when the published files don't say (kinds other than foil, board, tail). */
        fun gear(run: String, kind: String, from: JsonElement?, to: String?) = Edit(EditSubject.RUN, run, "gear:$kind", from, editName(to))

        /** The run's trim: its kept part's ends (null for an end not trimmed); to null to undo it. */
        fun trim(run: String, from: Pair<Double?, Double?>, to: Pair<Double?, Double?>?) =
            Edit(EditSubject.RUN, run, "trim", ends(from), to?.let(::ends) ?: JsonNull)

        /** Trimmed again where it starts or ends on land. */
        fun autoTrim(run: String, from: Pair<Double?, Double?>) = Edit(EditSubject.RUN, run, "trim", ends(from), JsonPrimitive("auto"))

        private fun ends(e: Pair<Double?, Double?>) = JsonObject(mapOf("start" to JsonPrimitive(e.first), "end" to JsonPrimitive(e.second)))

        /** The reading at time at (epoch seconds) left out of the top speed, or put back. */
        fun glitch(run: String, at: Double, dropped: Boolean) =
            Edit(EditSubject.RUN, run, "glitch:${Math.round(at)}", JsonPrimitive(!dropped), JsonPrimitive(dropped))

        /** The run deleted (true) or brought back (false): bringing it back imports its upload again, as a new run (live/API.md, deleted). */
        fun deleted(run: String, deleted: Boolean) = Edit(EditSubject.RUN, run, "deleted", JsonPrimitive(!deleted), JsonPrimitive(deleted))

        /** A piece of the rider's gear: from null for a new one. Only the keys that change go in to (and name in from, which says which it is). */
        /** Characters in a rider's name, as the bot keeps it (bot/common.py NAME_MAX). */
        const val NAME_MAX = 60

        /** The rider's name (dwp #213), as written: from is the one the site has now (SiteRider.named),
         *  to the one asked for; null or blank for none, so the username is shown. Trimmed, nothing else changed. */
        fun riderName(from: String?, to: String?): Edit {
            fun clean(s: String?) = editName(s?.trim()?.ifEmpty { null })
            return Edit(EditSubject.RIDER, null, "name", clean(from), clean(to))
        }

        fun gearItem(kind: String, from: GearItem?, name: String?, retired: Boolean?, only: List<String>?): Edit {
            val to = buildMap<String, JsonElement> {
                name?.let { put("name", JsonPrimitive(it)) }
                retired?.let { put("retired", JsonPrimitive(it)) }
                only?.let { l -> put("for", JsonArray(l.map(::JsonPrimitive))) }
                if (from == null) {
                    if ("retired" !in this) put("retired", JsonPrimitive(false))
                    if ("for" !in this) put("for", JsonArray(emptyList()))
                }
            }
            val was = from?.let { g ->
                JsonObject(buildMap {
                    put("name", JsonPrimitive(g.name))
                    if (retired != null) put("retired", JsonPrimitive(g.retired))
                    if (only != null) put("for", JsonArray(g.only.map(::JsonPrimitive)))
                })
            } ?: JsonNull
            return Edit(EditSubject.GEAR, null, "gear-item:$kind", was, JsonObject(to))
        }
    }
}

/** What dwp-api says of an edit (the state's edits). */
data class SentEdit(
    val edit: Edit,
    val received: Double,
    /** queued, applied, same, conflict, refused or failed. */
    val state: String,
    /** For a conflict: what the field is. */
    val current: JsonElement? = null,
    val why: String? = null,
    val done: Double? = null,
    /** This device sent it. */
    val mine: Boolean = true,
) {
    /** It came to nothing: the change isn't (or won't be) there. */
    val undone: Boolean get() = state in listOf("conflict", "refused", "failed")

    fun json(): JsonObject = JsonObject(edit.json() + buildMap {
        put("received", JsonPrimitive(received))
        put("state", JsonPrimitive(state))
        current?.let { put("current", it) }
        why?.let { put("why", JsonPrimitive(it)) }
        done?.let { put("done", JsonPrimitive(it)) }
        put("mine", JsonPrimitive(mine))
    })

    companion object {
        fun of(o: JsonObject): SentEdit? = Edit.of(o)?.let { e ->
            SentEdit(e, o["received"].num ?: e.made, o["state"].str ?: return null,
                o["current"]?.takeIf { it != JsonNull || o["state"].str == "conflict" }, o["why"].str, o["done"].num, o["mine"].bool ?: true)
        }

        /** The state's edits. */
        fun list(e: JsonElement?): List<SentEdit> = (e as? JsonArray)?.mapNotNull { (it as? JsonObject)?.let(::of) } ?: emptyList()
    }
}

/** The outbox, and what dwp-api last said of the rider's edits. */
data class EditLog(
    /** Not yet acked, oldest first. */
    val outbox: List<Edit> = emptyList(),
    /** Refused by dwp-api itself (not by the bot), by id: why. */
    val refused: Map<String, String> = emptyMap(),
    /** The state's edits, newest first. */
    val sent: List<SentEdit> = emptyList(),
) {
    fun add(edits: List<Edit>) = copy(outbox = outbox + edits)

    /** The next batch to send. */
    val next: List<Edit> get() = outbox.take(BATCH)

    /** An answer: acked and refused ones leave the outbox; the state's edits, when it had them, replace what was known. */
    fun took(acked: List<String>, refused: List<Pair<String, String>>, sent: List<SentEdit>?): EditLog {
        val gone = acked.toSet() + refused.map { it.first }
        return EditLog(outbox.filter { it.id !in gone }, this.refused + refused, sent ?: this.sent)
    }

    /** Whether an edit hasn't been settled yet: not sent, or the server still has it queued
     *  (one to a run the server hasn't imported, dwp #176, waits there till it has). */
    fun open(id: String?): Boolean = id != null &&
        (outbox.any { it.id == id } || sent.firstOrNull { it.edit.id == id }?.state == "queued")

    /** Whether an edit came to nothing, so what it changes shouldn't be shown. */
    fun undone(id: String?): Boolean = id != null && (id in refused || sent.firstOrNull { it.edit.id == id }?.undone == true)

    /** The name the rider asked for that the server hasn't settled yet (dwp #213), to show over the
     *  site's until it has: Asked(null) for none; null when no name edit is open. */
    val askedName: Asked?
        get() {
            val open = outbox.lastOrNull { it.field == "name" }?.to
                ?: sent.firstOrNull { it.edit.field == "name" && it.state == "queued" }?.edit?.to
                ?: return null
            return Asked(open.str)
        }

    /** A name asked for: the name, or null for none. */
    data class Asked(val name: String?)

    /** One line per edit for the Edits list: waiting first, then dwp-api's. */
    val rows: List<EditRow>
        get() = EditRow.marked(outbox.reversed().map { EditRow(it, "waiting", null, refused[it.id], true) } +
            sent.map { EditRow(it.edit, it.state, it.current, it.why, it.mine) })

    fun json(): JsonObject = JsonObject(mapOf(
        "outbox" to JsonArray(outbox.map { it.json() }),
        "refused" to JsonObject(refused.mapValues { JsonPrimitive(it.value) }),
        "sent" to JsonArray(sent.map { it.json() }),
    ))

    companion object {
        /** Batches as dwp-api takes them. */
        const val BATCH = 50

        fun of(o: JsonObject): EditLog = EditLog(
            (o["outbox"] as? JsonArray)?.mapNotNull { (it as? JsonObject)?.let(Edit::of) } ?: emptyList(),
            (o["refused"] as? JsonObject)?.mapNotNull { (k, v) -> v.str?.let { k to it } }?.toMap() ?: emptyMap(),
            SentEdit.list(o["sent"]),
        )
    }
}

/** An edit as the Edits list shows it. */
data class EditRow(
    val edit: Edit,
    /** waiting (not sent yet), queued, applied, same, conflict, refused, failed. */
    val state: String,
    val current: JsonElement?,
    val why: String?,
    val mine: Boolean,
    /** A conflict a later edit of the same field of the same run (waiting, queued, done or already so) has taken the place of: nothing to do. */
    val replaced: Boolean = false,
) {
    val id: String get() = edit.id

    companion object {
        private val STILL = setOf("waiting", "queued", "applied", "same")

        /** rows with replaced set (testcases/edit-rows.json). */
        fun marked(rows: List<EditRow>): List<EditRow> = rows.map { r ->
            r.copy(replaced = r.state == "conflict" && rows.any { o ->
                o.id != r.id && o.edit.field == r.edit.field && o.edit.run == r.edit.run &&
                    o.edit.made > r.edit.made && o.state in STILL
            })
        }
    }

    /** What it changes, in words: "Foil: Orca 685 → Spitfire 1180". */
    val what: String
        get() {
            val f = edit.field
            val name = f.substringBefore(':')
            val of = f.substringAfter(':', "")
            return when (name) {
                "activity" -> "Activity: ${text(edit.from)} → ${text(edit.to)}"
                "downwind" -> if (edit.to.bool == true) "Downwind" else "Not downwind"
                "gear" -> "${of.replaceFirstChar { it.uppercase() }}: ${text(edit.from)} → ${text(edit.to)}"
                "trim" -> when {
                    edit.to.str == "auto" -> "Auto trim"
                    edit.to == JsonNull -> "Undo trim"
                    else -> "Trim"
                }
                "glitch" -> if (edit.to.bool == true) "Drop a top speed reading" else "Put back a top speed reading"
                "split" -> "Split"
                "join" -> "Join"
                "deleted" -> if (edit.to.bool == true) "Delete the run" else "Bring the run back"
                "name" -> "Name: ${text(edit.from)} → ${text(edit.to)}"
                "pin" -> PinEdits.what(edit)
                "gear-item" -> {
                    val to = edit.to.obj ?: JsonObject(emptyMap())
                    val was = edit.from.obj?.get("name").str
                    if (edit.from == null || edit.from == JsonNull) "New $of: ${to["name"].str ?: ""}"
                    else {
                        val parts = buildList {
                            to["name"].str?.takeIf { it != was }?.let { add("renamed $it") }
                            to["retired"].bool?.let { add(if (it) "retired" else "back in use") }
                            if ("for" in to) add("what it's for")
                        }
                        "${was ?: of.replaceFirstChar { it.uppercase() }}: " + parts.joinToString(", ")
                    }
                }
                else -> f
            }
        }

    /** How it went, in words. */
    val outcome: String
        get() = when (state) {
            "waiting" -> why?.let { "Not sent: $it" } ?: "Waiting to send"
            "queued" -> "Sent, waiting for the server"
            "applied" -> "Done"
            "same" -> "Already that"
            "conflict" -> if (replaced) "Replaced by a later edit"
                else "Not changed: it's ${if (edit.field.startsWith("pin:")) PinEdits.now(current) else text(current)} now"
            "refused" -> "Not done" + (why?.let { ": $it" } ?: "")
            "failed" -> "Failed" + (why?.let { ": $it" } ?: "")
            else -> state
        }

    /** The edit to send for "Use mine" on a conflict: the same change, from what it is now. */
    val again: Edit?
        get() = if (state != "conflict" || replaced) null else Edit(edit.subject, edit.run, edit.field, current ?: JsonNull, edit.to)

    private fun text(v: JsonElement?): String = when (v) {
        null -> "?"
        JsonNull -> "none"
        is JsonPrimitive -> v.str ?: v.bool?.let { if (it) "yes" else "no" } ?: v.num?.toLong()?.toString() ?: v.content
        is JsonArray -> v.mapNotNull { it.str }.joinToString(", ")
        is JsonObject -> v["name"].str ?: "…"
    }
}

/**
 * A run this device deleted, kept for [KEEP] so it can be brought back
 * (Restore on the You page: the deleted edit to false, which imports its
 * upload again). What the list shows is kept with it, since the run is
 * gone from runs.csv once the delete is published.
 * As DeletedRun in apps/apple/DwpFeed/Sources/DwpFeed/Edits.swift.
 */
@Serializable
data class DeletedRun(
    val run: String,
    /** The run's start, epoch seconds. */
    val start: Double,
    val title: String,
    val distanceKm: Double,
    val durationSec: Double,
    /** When it was deleted, epoch seconds. */
    val at: Double,
    /** The delete's edit, so one that came to nothing stops hiding the run. */
    val edit: String,
) {
    companion object {
        /** 30 days. */
        const val KEEP = 30 * 86400.0

        /** Those still kept at now whose delete didn't come to nothing, newest first. */
        fun live(runs: List<DeletedRun>, now: Double, undone: (String) -> Boolean = { false }): List<DeletedRun> =
            runs.filter { now - it.at < KEEP && !undone(it.edit) }.sortedByDescending { it.at }
    }
}
