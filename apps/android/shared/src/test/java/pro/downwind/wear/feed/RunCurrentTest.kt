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
}
