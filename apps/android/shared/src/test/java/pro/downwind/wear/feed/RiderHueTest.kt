package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RiderHueTests.swift.
class RiderHueTest {
    @Test
    fun picksDropUnknownAndLowercase() {
        assertEquals(mapOf("walter" to RiderHue.ORANGE), RiderHue.picks(mapOf("Walter" to "orange", "jeff" to "plaid")))
    }

    @Test
    fun of() {
        val raw = mapOf("walter" to "cyan")
        assertEquals(RiderHue.CYAN, RiderHue.of("Walter", raw))
        assertNull(RiderHue.of("jeff", raw))
    }

}
