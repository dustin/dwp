package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant

// Mirrors watch/DwpFeed/Tests/DwpFeedTests/RunLogTests.swift.
class RunLogTest {
    private val now = Instant.ofEpochSecond(1_796_148_000) // 2026-12-01 08:00 HST
    private val run = "2026-12-01/maliko/10"

    @Test
    fun latestPerKindWaits() {
        var log = RunLog()
        log = log.record(RunCmd.GOING, run, at = "10:30", seq = 1, now = now)
        log = log.record(RunCmd.GOING, run, at = "10:45", seq = 2, now = now)
        log = log.record(RunCmd.RATE, run, score = 8, seq = 3, now = now)
        assertEquals(listOf(2, 3), log.pending.map { it.seq })
        assertEquals(MyRun(run, at = "10:45", outcome = null, score = 8), log.mine[run])
        assertEquals("2026-12-01T08:00:00-10:00", log.pending[0].ts)
        log = log.record(RunCmd.NOT_GOING, run, seq = 4, now = now)
        assertNull(log.mine[run]?.at)
    }

    @Test
    fun ackAndLostCounter() {
        var log = RunLog()
        log = log.record(RunCmd.GOING, run, at = "10:30", seq = 1, now = now)
        log = log.record(RunCmd.WENT, run, seq = 2, now = now)
        val (a, issued) = log.acked(1, issued = 2)
        assertEquals(2, issued)
        assertEquals(listOf(2), a.pending.map { it.seq })
        // The server already had seq 57 from this key: renumber and resend.
        val (b, issued2) = a.acked(57, issued = 2)
        assertEquals(58, issued2)
        assertEquals(listOf(58), b.pending.map { it.seq })
    }

    @Test
    fun batchEncodesWithoutNulls() {
        val log = RunLog().record(RunCmd.WENT, run, seq = 1, now = now)
        val json = runJson.encodeToString(RunBatch.serializer(), RunBatch("k", log.batch))
        assertFalse(json.contains("score"))
        assertFalse(json.contains("null"))
        assertTrue(json.contains("\"cmd\":\"went\""))
    }

    @Test
    fun clock() {
        assertEquals("2026-12-01", RunClock.day(now))
        assertEquals("2026-12-01/kihei/13", RunClock.run("2026-12-01", Spot.KIHEI, "13:15"))
        assertEquals(listOf("08:15", "08:30", "08:45", "09:00"), RunClock.quarters(8 * 60 + 1, 9 * 60))
        assertEquals(emptyList<String>(), RunClock.quarters(20 * 60, 19 * 60))
    }

    @Test
    fun prune() {
        var log = RunLog()
        log = log.record(RunCmd.WENT, "2026-11-28/kihei/09", seq = 1, now = now.minus(Duration.ofDays(3)))
        log = log.record(RunCmd.WENT, run, seq = 2, now = now)
        log = log.prune(now)
        assertEquals(listOf(2), log.pending.map { it.seq })
        assertEquals(listOf(run), log.mine.keys.toList())
    }

    @Test
    fun peopleLine() {
        val r = PeopleRun(run, 10, listOf(GoingAt("10:30", 2), GoingAt("11:00", 1)), went = 1, rated = Rated(2, 7.5))
        assertEquals("10:00 · going 10:30 ×2, 11:00 · went 1 · 7.5/10 (2)", r.line())
    }
}
