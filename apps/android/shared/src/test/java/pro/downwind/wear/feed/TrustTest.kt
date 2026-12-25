package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Trusting escorts on the watch on top of the phone's list (TrustEdit). */
class TrustTest {
    @Test
    fun watchEditsOnTopOfThePhonesList() {
        val phone = listOf("Boat")
        var edits = Trust.adding(emptyList(), TrustEdit("Ski", true, 1))
        edits = Trust.adding(edits, TrustEdit("boat", false, 2))
        assertEquals(listOf("Ski"), Trust.apply(phone, edits))
        // A later change for the same escort replaces the earlier one.
        edits = Trust.adding(edits, TrustEdit("Ski", false, 3))
        assertEquals(2, edits.size)
        assertEquals(emptyList<String>(), Trust.apply(phone, edits))
    }

    @Test
    fun crewMatesTrustedOnlyWhenTurnedOn() {
        val crew = setOf("walter", "apphia")
        assertEquals(listOf("Boat"), Trust.effective(listOf("Boat"), crew, false))
        assertEquals(listOf("Walter", "apphia"), Trust.effective(listOf("Walter"), crew, true))
        assertTrue(Trust.byCrew(listOf("Boat"), "Walter", crew, true))
        assertFalse(Trust.byCrew(listOf("walter"), "Walter", crew, true))
        assertFalse(Trust.byCrew(emptyList(), "Walter", crew, false))
        assertFalse(Trust.byCrew(emptyList(), "Swift-honu", crew, true))
    }
}
