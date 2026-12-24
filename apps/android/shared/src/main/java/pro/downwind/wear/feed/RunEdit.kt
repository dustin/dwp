package pro.downwind.wear.feed

import kotlinx.serialization.Serializable

// Changing a finished run's activity, downwind and gear from the phone (the
// run page's and a done upload's Edit run). Each change is a queued Edit
// (Edits.kt, dwp #175); kind is a gear kind, or "activity" (a slug) or
// "downwind" ("true"/"false"). The phone shows a change at once and keeps
// it on top of runs.csv for an hour, as the site does. As RunEdit.swift in
// the Swift DwpFeed.

/** One change asked for on a run. */
@Serializable
data class RunEdit(
    val run: String,
    /** A gear kind, "activity" or "downwind". */
    val kind: String,
    val value: String,
    /** When it was asked for, epoch seconds. */
    val asked: Double,
    /** The queued Edit's id (Edits.kt): not shown once that comes to nothing. */
    val id: String? = null,
) {
    companion object {
        /** How long a change shows before runs.csv is trusted again. */
        const val KEEP = 3600.0

        /** The edits still shown at now, the latest per run and kind: for KEEP, and while
         *  open (not settled yet: an edit made offline shows until it's been applied). */
        fun live(edits: List<RunEdit>, now: Double, open: (String?) -> Boolean = { false }): List<RunEdit> =
            edits.filter { now - it.asked < KEEP || open(it.id) }.associateBy { it.run + "\u0000" + it.kind }.values.sortedBy { it.asked }

        /** run with its changes on top. Gear kinds the summary doesn't carry (a wing, say) don't show on it. */
        fun apply(edits: List<RunEdit>, run: RunSummary): RunSummary = edits.filter { it.run == run.id }.fold(run) { r, e ->
            val gear = if (GearName.isUnspecified(e.value)) null else e.value.removePrefix("new ")
            when (e.kind) {
                "activity" -> r.copy(activity = e.value)
                "downwind" -> r.copy(downwind = e.value == "true")
                "foil" -> r.copy(foil = gear)
                "board" -> r.copy(board = gear)
                "tail" -> r.copy(tail = gear)
                else -> r
            }
        }

        /** The run's gear of kind as published (null: none, or not published). */
        fun current(run: RunSummary, kind: String): String? = when (kind) {
            "foil" -> run.foil
            "board" -> run.board
            "tail" -> run.tail
            else -> null
        }

        /** Whether runs.csv carries this kind for every run, so null means none. */
        fun published(kind: String): Boolean = kind in listOf("foil", "board", "tail")
    }
}
