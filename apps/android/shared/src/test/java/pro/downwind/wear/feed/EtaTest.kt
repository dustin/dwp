package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class EtaTest {
    private val wailea = Destination("Wailea", 20.682, -156.443)

    // Due south toward Wailea at about 5 m/s (18 km/h), one fix a second.
    private fun track(seconds: Int, mps: Double = 5.0) =
        (0..seconds).map { s -> Fix(1000.0 + s, 20.744 - s * mps / 111_195.0, -156.443) }

    @Test
    fun closingGivesMinutes() {
        val e = Eta.of(track(120), wailea)!!
        assertEquals("Wailea", e.name)
        assertEquals(18.0, e.kmh!!, 0.2)
        // ~6.3 km to go at 5 m/s: 21 minutes.
        assertEquals(Math.round(e.meters / 5.0 / 60).toInt(), e.minutes)
    }

    @Test
    fun tooShortOrNotClosing() {
        assertNull(Eta.of(track(10), wailea)!!.minutes)
        assertNull(Eta.of(track(120, mps = 0.1), wailea)!!.minutes)
        assertNull(Eta.of(track(120), null))
        assertNull(Eta.of(emptyList(), wailea))
    }

    @Test
    fun fieldShowsMinutesAndWhere() {
        val n = RunNow(0.0, 0.0, eta = Eta("Wailea", 3_240.0, 18.0, 11))
        assertEquals(FieldShown("11", "min", note = "3.2 km · Wailea"), Slot(Field.ETA).shown(n))
        assertEquals("1:05", Slot(Field.ETA).shown(RunNow(0.0, 0.0, eta = Eta("Kanaha", 20_000.0, 18.0, 65))).value)
        assertEquals(FieldShown("--", dim = true, note = "No destination"), Slot(Field.ETA).shown(RunNow(0.0, 0.0)))
    }
}
