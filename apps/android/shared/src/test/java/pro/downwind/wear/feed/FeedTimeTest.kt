package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.OffsetDateTime

// The hand-read stamps must agree with java.time's parser.
class FeedTimeTest {
    @Test
    fun fastMatchesJavaTime() {
        listOf(
            "2026-11-30T09:50:37-10:00",
            "2026-12-31T23:59:59-10:00",
            "2024-02-29T00:00:00+00:00",
            "2026-06-01T12:30:00+05:30",
            "2026-03-08T02:15:00Z",
        ).forEach { s ->
            assertEquals(s, OffsetDateTime.parse(s).toInstant(), FeedTime.fast(s))
            assertEquals(s, OffsetDateTime.parse(s).toInstant(), FeedTime.instant(s))
        }
    }

    @Test
    fun oddStampsFallBack() {
        assertNull(FeedTime.fast("2026-02-30T00:00:00-10:00"))
        assertNull(FeedTime.fast("2026-11-30T09:50:37.5-10:00"))
        assertNull(FeedTime.fast("2026-11-30 09:50:37-10:00"))
        assertEquals(OffsetDateTime.parse("2026-11-30T09:50:37.5-10:00").toInstant(), FeedTime.instant("2026-11-30T09:50:37.5-10:00"))
        assertNull(FeedTime.instant("nope"))
        assertNull(FeedTime.instant(null))
    }

    @Test
    fun clockReadsHawaiiDigits() {
        assertEquals("09:50", FeedTime.clock("2026-11-30T09:50:37-10:00"))
        assertEquals("23:50", FeedTime.clock("2026-12-01T09:50:37Z"))
        assertEquals("", FeedTime.clock("nope"))
    }
}
