package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

// Edit run's pending changes and the pickers' gear for an activity.
// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RunEditTests.swift.
class RunEditTest {
    private val gear = GearList(listOf(
        GearItem("board", "Kalama Gator 95", only = listOf("sup_foil")),
        GearItem("board", "Slingshot Wing Craft", only = listOf("wing")),
        GearItem("board", "Old Board", retired = true),
        GearItem("foil", "Axis ART 999"),
    ))

    @Test fun offersOnlyGearForTheActivity() {
        assertEquals(listOf("Kalama Gator 95"), gear.options("board", "sup_foil"))
        assertEquals(listOf("Slingshot Wing Craft"), gear.options("board", "wing"))
        assertEquals(listOf("Kalama Gator 95"), gear.options("board", null))
        // what the run has stays on top even when it isn't for the activity
        assertEquals(listOf("Old Board", "Slingshot Wing Craft"), gear.options("board", "wing", keeping = "Old Board"))
        assertEquals(listOf("Slingshot Wing Craft"), gear.options("board", "wing", keeping = "unspecified"))
        // no gear.csv of that kind yet: runs.csv's names
        assertEquals(listOf("a", "b"), gear.options("tail", "wing", fallback = listOf("a", "b")))
    }

    @Test fun pendingChangesShowOnTheRun() {
        val run = RunSummary("r", 0.0, 60.0, 1.0, activity = "sup_foil", foil = "Axis ART 999", board = "Kalama Gator 95")
        val edits = listOf(
            RunEdit("r", "activity", "wing", 10.0),
            RunEdit("r", "downwind", "false", 10.0),
            RunEdit("r", "board", "new Slingshot Wing Craft", 10.0),
            RunEdit("r", "foil", "unspecified", 10.0),
            RunEdit("other", "activity", "sup", 10.0),
        )
        val shown = RunEdit.apply(RunEdit.live(edits, 100.0), run)
        assertEquals("wing", shown.activity)
        assertEquals(false, shown.downwind)
        assertEquals("Slingshot Wing Craft", shown.board)
        assertNull(shown.foil)
        // an hour on, runs.csv is trusted again
        assertEquals(run, RunEdit.apply(RunEdit.live(edits, 10.0 + RunEdit.KEEP), run))
        // made offline, not settled yet: still shown however long it takes (dwp #176)
        val open = RunEdit.apply(RunEdit.live(edits.map { it.copy(id = "q") }, 10.0 + RunEdit.KEEP) { it == "q" }, run)
        assertEquals("wing", open.activity)
        // the latest change per kind wins
        assertEquals(listOf(RunEdit("r", "activity", "sup", 20.0)),
            RunEdit.live(listOf(RunEdit("r", "activity", "wing", 10.0), RunEdit("r", "activity", "sup", 20.0)), 30.0))
    }
}
