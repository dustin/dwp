package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RadarTests.swift.
class RadarTest {
    private fun row(rider: String, m: Double?, bearing: Double = 0.0, age: Double = 5.0, ended: Boolean = false) =
        OutRow(rider, rider, m, bearing, "", null, null, null, age, ended, null)

    @Test
    fun whoCounts() {
        val rows = listOf(row("far", 3000.0), row("near", 400.0), row("old", 100.0, age = 16 * 60.0),
            row("done", 50.0, ended = true), row("nowhere", null))
        assertEquals(listOf("near", "far"), Radar.riders(rows).map { it.rider })
    }

    @Test
    fun ringsFitTheNearestThree() {
        assertEquals(500.0, Radar.outer(emptyList()), 0.0)
        assertEquals(5000.0, Radar.outer(listOf(row("a", 420.0), row("b", 780.0), row("c", 9000.0), row("d", 2300.0))), 0.0)
        assertEquals(10_000.0, Radar.outer(listOf(row("a", 42_000.0))), 0.0)
        assertEquals("250 m", Radar.label(250.0))
        assertEquals("2 km", Radar.label(2000.0))
    }

    @Test
    fun turnedByWhereYouLook() {
        assertEquals(90.0, Radar.turn(90.0, 0.0), 1e-9)
        assertEquals(0.0, Radar.turn(90.0, 90.0), 1e-9)
        assertEquals(270.0, Radar.turn(0.0, 90.0), 1e-9)
        val d = Radar.dot(250.0, 90.0, 0.0, 500.0)
        assertEquals(0.5, d.x, 1e-9)
        assertEquals(0.0, d.y, 1e-9)
        assertFalse(d.edge)
        val e = Radar.dot(2300.0, 0.0, 0.0, 1000.0)
        assertEquals(-1.0, e.y, 1e-9)
        assertTrue(e.edge)
    }

    @Test
    fun upIsTheCourseWhileMovingElseTheCompass() {
        var u = Radar.up(0.5, 220.0, 165.0, false)
        assertEquals(165.0, u.first)
        u = Radar.up(5.0, 220.0, 165.0, u.second)
        assertEquals(220.0, u.first)
        u = Radar.up(1.4, 221.0, 165.0, u.second)
        assertEquals(221.0, u.first)
        u = Radar.up(0.8, 221.0, 165.0, u.second)
        assertEquals(165.0, u.first)
    }

    @Test
    fun nearField() {
        val n = RunNow(now = 1000.0, started = 1000.0, heading = 312.0, nearbyAt = 1000.0,
            nearby = listOf(row("apphia", 780.0, 250.0, 130.0), row("walter", 420.0, 340.0, 12.0)))
        val f = Slot(Field.NEAR).shown(n)
        assertEquals("420", f.value)
        assertEquals("m", f.unit)
        assertEquals("walter · 12s", f.note)
        assertEquals("walter", f.rider)
        assertEquals(28.0, f.arrow!!, 1e-9)
        assertEquals("Nobody near", Slot(Field.NEAR).shown(n.copy(nearby = emptyList())).note)
        assertEquals(emptyList<Slot>(), RunPage.of(PageLayout.RADAR, Field.SPEED).slots)
    }

    @Test
    fun riderField() {
        val n = RunNow(now = 1000.0, started = 1000.0, heading = 312.0, nearbyAt = 1000.0,
            nearby = listOf(row("apphia", 780.0, 250.0, 130.0), row("walter", 420.0, 340.0, 12.0)))
        val f = Slot(Field.RIDER, rider = "Apphia").shown(n)
        assertEquals("780", f.value)
        assertEquals("APPHIA", f.label)
        assertEquals("apphia", f.rider)
        assertTrue(f.dim) // 130 s old
        val gone = Slot(Field.RIDER, rider = "jeff").shown(n)
        assertEquals("--", gone.value)
        assertEquals("Not near", gone.note)
        assertEquals("Pick a rider", Slot(Field.RIDER).shown(n).note)
    }

    @Test
    fun batchAsksForNearbyOnlyWhenTold() {
        val h = RunHeader(session = "S", started = 0.0, app = "wear/1")
        assertTrue(liveJson.encodeToString(LiveBody.serializer(), Live.body("K", h, emptyList(), ended = false)).contains("\"near\":null"))
        assertTrue(liveJson.encodeToString(LiveBody.serializer(), Live.body("K", h, emptyList(), ended = false, near = 990.0)).contains("\"near\":990.0"))
    }

    // dwp #216: pressed pins sit at the nearest fix, numbered; escort messages and pins with no fix near
    // them don't; the Last pin field points from the last fix to the last one.
    @Test
    fun droppedPins() {
        val fixes = listOf(Fix(100.0, 20.90, -156.40), Fix(110.0, 20.91, -156.40), Fix(400.0, 20.92, -156.40))
        val pins = listOf(Pin(104.0), Pin(106.0, "📤 Sent: OK"), Pin(108.0), Pin(250.0))
        val placed = DroppedPin.placed(pins, fixes)
        assertEquals(listOf(1, 2), placed.map { it.n })
        assertEquals(listOf(20.90, 20.91), placed.map { it.lat })
        assertEquals(180.0, placed[1].bearing!!, 0.1)
        assertEquals(1112.0, placed[1].meters!!, 5.0)
        assertEquals(emptyList<DroppedPin>(), DroppedPin.placed(pins, emptyList()))

        val n = RunNow(now = 108.0 + 125, started = 100.0, lastFixAt = 230.0)
        assertEquals("No pins yet", Slot(Field.PIN).shown(n).note)
        val f = Slot(Field.PIN).shown(n.copy(pins = placed, heading = 90.0))
        assertEquals("1.1", f.value)
        assertEquals("km", f.unit)
        assertEquals(90.0, f.arrow!!, 0.1)
        assertEquals("Pin 2 · 2m", f.note)
    }
}
