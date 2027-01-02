package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

// RunCurrent mirrors web/lib/components/current.js (currentSummary).
class RunCurrentTest {
    @Test
    fun averagesTheMinutes() {
        val c = RunCurrent.fromCsv("""
            ts,along_kn,cross_kn,hind
            2026-12-24 23:37:11.999+00,-0.3,0.2,true
            2026-12-24 23:38:00.999+00,-0.5,0.4,true
        """.trimIndent())!!
        assertEquals(-0.4, c.alongKn, 1e-9)
        assertEquals(2, c.minutes)
        assertEquals("against", c.label)
        assertEquals("Against 0.4 kn · 0.3 kn across", c.text)
    }

    @Test
    fun slackAndForecast() {
        val c = RunCurrent.fromCsv("ts,along_kn,cross_kn,hind\nx,0.1,0.4,false\n")!!
        assertEquals("slack", c.label)
        assertEquals("Slack (+0.1 kn) · 0.4 kn across · forecast", c.text)
    }

    @Test
    fun noRowsIsNull() {
        assertNull(RunCurrent.fromCsv("ts,along_kn,cross_kn,hind\n"))
        assertNull(RunCurrent.fromCsv(""))
    }

    @Test
    fun minutesWithDirection() {
        val ms = RunCurrent.minutesFromCsv("""
            ts,along_kn,cross_kn,hind,u_kn,v_kn
            2026-12-24 23:38:00.999+00,0.05,0.5,true,-0.5,0.0
            2026-12-24 23:37:11.999+00,-0.6,0.1,false,0.1,0.6
        """.trimIndent())
        assertEquals(2, ms.size)
        val first = ms.first()
        assertEquals(1798155431.999, first.t, 1e-6)
        assertEquals("Current against 0.6 kn", first.text)
        assertEquals(9.46, first.towardDeg, 0.01)
        assertEquals("Current across 0.5 kn", ms[1].text)
        assertEquals(270.0, ms[1].towardDeg, 1e-9)
        assertEquals(ms[1], RunCurrent.at(1798155510.0, ms))
        assertNull(RunCurrent.at(1798155600.0, ms))
    }

    @Test
    fun noDirectionNoMinutes() {
        assertEquals(0, RunCurrent.minutesFromCsv("ts,along_kn,cross_kn,hind\nx,0.1,0.4,false\n").size)
    }
}
