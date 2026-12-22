package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// StationWind mirrors web/lib/components/wind-at.js (tests/wind-at-test.mjs).
class StationWindTest {
    private val csv = """
        ts,wavg,wdir,wgust,wlull
        2026-12-21 12:00:00.000-10,10,350,18,4
        2026-12-21 12:05:00-10,20,10,28,14
        2026-12-21 13:00:00.5-10,15,20,20,10
    """.trimIndent()
    private val wind = StationWind.fromCsv(csv)
    private val t0 = wind.first().t

    @Test
    fun parsesHstTimes() {
        assertEquals(3, wind.size)
        assertEquals(1797890400.0, t0, 0.0) // 2026-12-21 22:00 UTC
        assertEquals(300.0, wind[1].t - t0, 0.0)
    }

    @Test
    fun interpolatesTheShortWayRound() {
        val w = StationWind.at(t0 + 150, wind)!!
        assertEquals(15.0, w.wavg!!, 1e-9)
        assertEquals(23.0, w.wgust!!, 1e-9)
        assertEquals(0.0, w.wdir!!, 1e-9)
        assertTrue(w.approx)
        assertEquals(355.0, StationWind.at(t0 + 75, wind)!!.wdir!!, 1e-9)
        assertEquals("15g23 kn 0°", w.short)
    }

    @Test
    fun readingsGapsAndEnds() {
        assertFalse(StationWind.at(t0 + 300, wind)!!.approx)
        assertNull(StationWind.at(t0 + 1200, wind)) // a 55 min hole
        assertFalse(StationWind.at(t0 - 120, wind)!!.approx)
        assertTrue(StationWind.at(t0 - 600, wind)!!.approx)
        assertNull(StationWind.at(t0 - 3600, wind))
        assertEquals("kihei", StationWind.site("Kihei"))
        assertEquals("2026-12-21", StationWind.day(t0 + 7000))
    }
}
