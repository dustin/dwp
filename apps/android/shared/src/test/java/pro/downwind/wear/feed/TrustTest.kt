package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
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
}
