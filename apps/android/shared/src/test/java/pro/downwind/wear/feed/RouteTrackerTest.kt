package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** RouteTracker (#163): when the watch and phone tell a rider something. As DwpFeed's RouteTrackerTests. */
class RouteTrackerTest {
    private val m = 111195.0
    // East along 21.0 from -156.50 to -156.45, edges 200 m either side.
    private fun line(off: Double) = listOf(-156.50, -156.48, -156.46, -156.45).map { listOf(21.0 + off / m, it) }
    private val routes = Routes(
        routes = listOf(
            Routes.Route(
                route = "t", name = "Test", start = Routes.Spot(21.0, -156.5, 300.0),
                finish = Routes.Spot(21.0, -156.45, 200.0, "End"),
                center = line(0.0), left = line(200.0), right = line(-200.0),
            ),
        ),
    )

    private fun RouteTracker.at(s: Double, north: Double, lon: Double = -156.47, course: Double = 90.0) =
        take(s, 21.0 + north / m, lon, 5.0, 5.0, course, routes)

    /** Off course but closing on it well: keep going, not turn (Dustin 2026-12-23); moving away again: turn. */
    @Test
    fun keepGoingWhileClosing() {
        val t = RouteTracker()
        t.quiet = 0.0
        assertEquals(RouteTracker.Cue.Picked("Test"), t.at(1.0, 0.0, lon = -156.5))
        assertEquals(RouteTracker.Cue.Off(Guidance.Side.LEFT), t.at(5.0, 400.0))
        assertNull(t.at(7.0, 396.0)) // closing, but not 4 s of it yet
        val c = t.at(9.0, 392.0) as RouteTracker.Cue.Returning // 192 m out at 2 m/s
        assertEquals(96.0, c.seconds, 2.0)
        assertNull(t.at(10.0, 392.0)) // a wobble: still keep going
        assertNotNull(t.backIn)
        assertEquals(RouteTracker.Cue.Off(Guidance.Side.LEFT), t.at(16.0, 404.0)) // heading away: turn
        assertNull(t.backIn)
        assertEquals("Keep going, back on course in 2 minutes", RouteNow.spoken(RouteTracker.Cue.Returning(99.0), null))
    }

    @Test
    fun picksUpThenWarnsOffBack() {
        val t = RouteTracker()
        t.quiet = 0.0
        assertNull(t.at(0.0, 0.0, lon = -156.5, course = 270.0))
        assertEquals(RouteTracker.Cue.Picked("Test"), t.at(1.0, 0.0, lon = -156.5))
        assertNull(t.at(2.0, 0.0))
        assertEquals(RouteTracker.Cue.Warn(Guidance.Side.LEFT), t.at(3.0, 150.0))
        assertNull(t.at(4.0, 160.0))
        assertEquals(RouteTracker.Cue.Off(Guidance.Side.LEFT), t.at(5.0, 260.0))
        assertNull(t.at(8.0, 260.0))
        assertEquals(RouteTracker.Cue.Off(Guidance.Side.LEFT), t.at(15.0, 260.0))
        assertNull(t.at(16.0, 150.0)) // back inside, still near: headed right, no warning
        assertNull(t.at(17.0, 95.0)) // clear of the warning by less than 20 m: still near
        assertEquals(RouteTracker.Cue.Back, t.at(18.0, 50.0))
        assertEquals(18.0, t.backAt)
        assertEquals(RouteTracker.Cue.Finished("Test"), t.at(19.0, 0.0, lon = -156.4501))
        assertNull(t.route)
        assertNull(t.at(20.0, 0.0, lon = -156.5)) // done with it this run
    }

    /** No two cues within 10 s (Dustin 2026-12-23); what was held back is said after, as fits then. */
    @Test
    fun tenSecondsBetweenCues() {
        val t = RouteTracker()
        assertEquals(RouteTracker.Cue.Picked("Test"), t.at(1.0, 0.0, lon = -156.5))
        assertNull(t.at(3.0, 150.0))
        assertNull(t.at(5.0, 260.0))
        assertEquals(RouteTracker.Cue.Off(Guidance.Side.LEFT), t.at(11.0, 260.0))
        assertNull(t.at(12.0, 150.0))
        assertNull(t.at(13.0, 50.0))
        assertEquals(RouteTracker.Cue.Back, t.at(21.0, 50.0))
        assertNull(t.at(40.0, 50.0))
    }

    @Test
    fun roughFixesSayNothing() {
        val t = RouteTracker()
        assertNull(t.take(0.0, 21.0, -156.5, 40.0, 5.0, 90.0, routes))
        assertNull(t.route)
    }

    /** Fixes with no speed or course (an emulator's GPX) still pick up: both come from the last fix. */
    @Test
    fun picksUpWithoutSpeedOrCourse() {
        val t = RouteTracker()
        assertNull(t.take(0.0, 21.0, -156.5, 5.0, null, null, routes))
        assertEquals(RouteTracker.Cue.Picked("Test"), t.take(1.0, 21.0, -156.4999, 5.0, null, null, routes))
    }

    @Test
    fun screenAndWords() {
        val g = Guidance(Guidance.State.ON, Guidance.Side.LEFT, 150.0, 0.0, 0.5, 90.0)
        assertNull(RouteNow("T", g).screen(10.0))
        assertEquals(Guidance.State.ON, RouteNow("T", g, backAt = 9.0).screen(10.0))
        val off = g.copy(state = Guidance.State.OFF)
        assertEquals(Guidance.State.OFF, RouteNow("T", off).screen(10.0))
        assertEquals("Off course, turn right", RouteNow.spoken(RouteTracker.Cue.Off(Guidance.Side.LEFT), off))
        assertEquals("Guiding on Pie-lo-lo Channel", RouteNow.forVoice("Guiding on Pailolo Channel"))
        // Near the left edge: veer right, and with no course the arrow leans right too.
        val near = g.copy(state = Guidance.State.NEAR)
        assertEquals("Veer right", RouteNow("T", near).headline)
        assertEquals(45.0, RouteNow("T", near).turn(null)!!, 0.001)
        assertEquals("Turn right", RouteNow("T", off).headline)
        assertEquals(180.0, RouteNow("T", off, course = 270.0).turn(null)!!, 0.001) // back is 90
        assertEquals(
            "--", Slot(Field.ROUTE).shown(RunNow(now = 0.0, started = 0.0)).value,
        )
    }
}
