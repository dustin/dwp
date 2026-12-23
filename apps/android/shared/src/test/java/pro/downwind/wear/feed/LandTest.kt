package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The run screen's Land and Beach fields (#119). The distance math itself is held to testcases/land-distance.json in SharedCasesTest. Mirrors LandTests.swift. */
class LandTest {
    private val square = Land(listOf(listOf(listOf(-156.46, 20.79), listOf(-156.44, 20.79), listOf(-156.44, 20.81), listOf(-156.46, 20.81), listOf(-156.46, 20.79))))
    private val beaches = listOf(Beach("Kaʻa", "Maui North Shore", 20.80, -156.42), Beach("Far", null, 21.5, -157.0))

    @Test
    fun bundledOutlinesDecode() {
        val land = Land.decode(javaClass.classLoader!!.getResource("islands.json")!!.readText())
        assertNotNull(land)
        assertTrue(land!!.rings.size > 5)
        // Kahului, inland: on land.
        assertEquals(0.0, land.nearest(20.87, -156.46)!!.meters, 0.0)
        // A couple of km off Kanaha: land to the south.
        val off = land.nearest(20.93, -156.44)!!
        assertTrue(off.meters > 500 && off.meters < 5000)
        val b = off.bearing!!
        assertTrue("$b", b > 120 && b < 240)
    }

    @Test
    fun whereabouts() {
        val w = Whereabouts.of(20.80, -156.43, square, beaches)
        assertEquals("Kaʻa", w.beach)
        assertEquals(1040.0, w.beachMeters!!, 10.0)
        assertEquals(90.0, w.beachBearing!!, 1.0)
        assertEquals(1040.6, w.land!!.meters, 0.5)
        assertEquals(270.0, w.land!!.bearing!!, 0.1)
    }

    @Test
    fun fields() {
        val t = 1_000_000.0
        var n = RunNow(now = t, started = t, lastFixAt = t)
        assertEquals(FieldShown("--", dim = true, note = "No GPS fix"), Slot(Field.LAND).shown(n))

        n = n.copy(whereabouts = Whereabouts.of(20.80, -156.43, square, beaches), heading = 180.0)
        val land = Slot(Field.LAND).shown(n)
        assertEquals("1.0", land.value)
        assertEquals("km", land.unit)
        assertEquals("270°", land.note)
        assertEquals(90.0, land.arrow!!, 0.1) // west, facing south: to the right
        assertFalse(land.dim)

        val beach = Slot(Field.BEACH).shown(n)
        assertEquals("KAʻA", beach.label)
        assertEquals("090°", beach.note)
        assertEquals("km", beach.unit)

        n = n.copy(whereabouts = Whereabouts.of(20.80, -156.45, square, beaches))
        assertEquals(FieldShown("0", "m", note = "On land"), Slot(Field.LAND).shown(n))

        n = n.copy(whereabouts = Whereabouts.of(20.80, -156.43, null, emptyList()))
        assertEquals("Loading…", Slot(Field.LAND).shown(n).note)
        assertEquals("No beaches", Slot(Field.BEACH).shown(n).note)

        n = n.copy(whereabouts = Whereabouts.of(20.80, -156.43, square, beaches), now = t + 60)
        assertTrue(Slot(Field.LAND).shown(n).dim)
    }
}
