package pro.downwind.wear

import org.junit.Assert.assertEquals
import org.junit.Test

class AsksTest {
    private fun ask(rider: String, vararg minutes: Int, day: String? = null) = Asks.Ask(rider, minutes.toList(), day)

    @Test
    fun changesReplaceARiderAndStopWithNoMinutes() {
        val group = listOf(ask("dustin", 15), ask("walter", 20, 10))
        assertEquals(
            listOf(ask("apphia", 5), ask("walter", 30)),
            Asks.applying(listOf(ask("walter", 30), ask("dustin"), ask("apphia", 5)), group),
        )
    }

    @Test
    fun timesReadLargestFirst() {
        assertEquals("20 · 10 min · today", ask("walter", 20, 10, day = "2026-12-12").label)
        assertEquals("15 min · every run", ask("dustin", 15).label)
    }
}
