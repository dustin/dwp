package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Run screens per activity and their new fields (#102); mirrors DwpFeed's RecordingTests. */
class RunScreensTest {
    @Test
    fun foilIslandsCountLikeRunStats() {
        val f = FoilIslands()
        var m = 0.0
        var t = 0.0
        fun go(secs: Int, v: Double) = repeat(secs) { t += 1; m += v; f.add(t, v, m) }
        go(20, 2.0)          // paddling
        go(40, 5.0)          // up: 40 s over 11 km/h
        assertEquals(1, f.paddleUps)
        go(10, 2.0)          // a short touch, bridged
        go(10, 5.0)
        assertEquals(1, f.paddleUps)
        go(30, 1.0)          // down for good
        go(5, 5.0)           // a failed try: not a paddle up
        go(30, 1.0)
        assertEquals(1, f.paddleUps)
        // 39 s + 10 s bridged + 10 s at 5 m/s, then the 4 s try.
        assertEquals(39 * 5.0 + 10 * 2 + 10 * 5 + 4 * 5, f.meters, 0.01)
    }

    @Test
    fun newFields() {
        val n = RunNow(now = 552.0, started = 0.0, meters = 1000.0)
        assertEquals(FieldShown("9:12", "/km"), Slot(Field.PACE).shown(n))
        assertEquals("6.5", Slot(Field.AVG_SPEED).shown(n).value)
        assertTrue(Slot(Field.ON_FOIL).shown(n).dim)
        val up = n.copy(onFoilMeters = 860.0, paddleUps = 2)
        assertEquals(FieldShown("86", "%"), Slot(Field.ON_FOIL).shown(up))
        assertEquals(FieldShown("2"), Slot(Field.PADDLE_UPS).shown(up))
        assertTrue(Slot(Field.PACE).shown(RunNow(0.0, 0.0)).dim)
    }

    @Test
    fun pagesPerActivity() {
        val sup = Activity.find("sup", Activity.builtIn)
        val wing = Activity.find("wing", Activity.builtIn)
        var screen = RunScreen(listOf(RunPage.of(PageLayout.FOUR, Field.ON_FOIL, Field.PADDLE_UPS, Field.PACE, Field.SPEED)))
        // Default everywhere, with stand-ins where a field doesn't fit.
        assertEquals(listOf(Field.AVG_SPEED, Field.DISTANCE, Field.PACE, Field.SPEED), screen.pagesFor(sup, true)[0].slots.map { it.field })
        assertEquals(listOf(Field.ON_FOIL, Field.DISTANCE, Field.PACE, Field.SPEED), screen.pagesFor(wing, false)[0].slots.map { it.field })
        assertEquals(listOf(Field.ON_FOIL, Field.PADDLE_UPS, Field.PACE, Field.SPEED), screen.pagesFor(null, null, emptyList())[0].slots.map { it.field })
        screen = screen.copy(byActivity = mapOf("wing" to listOf(RunPage.of(PageLayout.ONE, Field.BEST_SPEED))))
        assertEquals(listOf(PageLayout.ONE), screen.pagesFor(wing, false).map { it.layout })
        assertEquals(listOf(PageLayout.FOUR), screen.pagesFor(sup, true).map { it.layout })
        assertFalse(Field.ON_FOIL in RunScreen.fields(sup))
        assertTrue(Field.PADDLE_UPS in RunScreen.fields(wing))
        assertEquals(Field.entries, RunScreen.fields(null))
        // Round trip, and a field from a newer phone doesn't lose the setup.
        assertEquals(screen, recJson.decodeFromString(RunScreen.serializer(), recJson.encodeToString(RunScreen.serializer(), screen)))
        val newer = "{\"layout\": \"one\", \"slots\": [{\"field\": \"jumps\"}]}"
        assertEquals(listOf(Field.DURATION), recJson.decodeFromString(RunPage.serializer(), newer).slots.map { it.field })
    }
}
