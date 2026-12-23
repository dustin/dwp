package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RunLogTests.swift.
class RunLogTest {
    private val now = Instant.ofEpochSecond(1_796_148_000) // 2026-12-01 08:00 HST
    private val run = "2026-12-01/maliko/10"

    @Test
    fun undoWent() {
        var log = RunLog()
        log = log.record(RunCmd.WENT, run, seq = 1, now = now)
        log = log.record(RunCmd.RATE, run, score = 3, seq = 2, now = now)
        log = log.record(RunCmd.CLEAR_RATE, run, seq = 3, now = now)
        log = log.record(RunCmd.CLEAR_OUTCOME, run, seq = 4, now = now)
        assertNull(log.mine[run]) // nothing said any more
        assertEquals(listOf(RunCmd.CLEAR_RATE, RunCmd.CLEAR_OUTCOME), log.pending.map { it.cmd }) // they replace the went and the rate
        assertEquals("clear-outcome", runJson.parseToJsonElement(runJson.encodeToString(RunEvent.serializer(), log.pending[1])).let {
            (it as kotlinx.serialization.json.JsonObject)["cmd"].toString().trim('"')
        })
    }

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
    fun claim() {
        var log = RunLog()
        assertFalse(log.wantsWord)
        log = log.claimName(" Dustin ")
        assertEquals("dustin", log.claim)
        assertEquals(Account("dustin", "sending"), log.shownAccount)
        assertTrue(log.wantsWord)
        log = log.heard(Account("dustin", "pending"))
        assertNull(log.claim)
        assertTrue(log.wantsWord) // keep asking until it's decided
        log = log.heard(Account("dustin", "linked"))
        assertFalse(log.wantsWord)
        log = log.claimName("dustin") // already mine: nothing to send
        assertNull(log.claim)
        log = log.claimName("api")
        log = log.heard(Account("api", "refused", "that name is reserved"))
        assertEquals("that name is reserved", log.shownAccount?.why)
        log = log.heard(null) // an older server says nothing: keep what we had
        assertEquals("refused", log.account?.status)
        log = log.heard(Account("walter", "expired", "nobody answered; ask again"))
        log = log.claimName("walter") // expired: the same name may be asked again
        assertEquals("walter", log.claim)
        log = log.heard(Account()) // never claimed: {}
        assertNull(log.account)
        val old = runJson.decodeFromString(RunLog.serializer(), """{"pending":[],"mine":{}}""")
        assertNull(old.account)
        // Claim and account survive recording an event.
        val kept = RunLog().claimName("walter").record(RunCmd.WENT, run, seq = 1, now = now).prune(now)
        assertEquals("walter", kept.claim)
        val ack = runJson.decodeFromString(Ack.serializer(), """{"acked":3,"state":{"account":{"name":"walter","status":"pending"}}}""")
        assertEquals("pending", ack.state.account?.status)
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
    fun runCountUnknown() {
        val json = """{"run":"2026-12-01/kihei/10","hour":10,"going":[{"at":"10:30","n":2}],"went":1,"didntGo":0,"rated":null,""" +
            """"unknown":{"going":[{"at":"10:45","n":1}],"went":0,"didntGo":0,"rated":null}}"""
        val r = runJson.decodeFromString(RunCount.serializer(), json)
        assertEquals("going 10:45", r.unknown?.summary)
        assertEquals("10:00 · 3 going · went 1", r.line())
        val old = """{"run":"2026-12-01/kihei/10","hour":10,"going":[],"went":0,"didntGo":0,"rated":null}"""
        assertNull(runJson.decodeFromString(RunCount.serializer(), old).unknown)
    }

    @Test
    fun runCountLine() {
        val r = RunCount(run, 10, listOf(GoingAt("10:30", 2), GoingAt("11:00", 1)), went = 1, rated = Rated(2, 7.5))
        assertEquals("10:00 · 3 going · went 1 · 7.5/10", r.line())
    }

    @Test
    fun runCountCrews() {
        val json = """{"run":"2026-12-01/kihei/10","hour":10,"going":[{"at":"10:30","n":2},{"at":"10:45","n":1}],"went":1,"didntGo":0,""" +
            """"rated":{"n":1,"avg":8},"who":{"going":["apphia","jeff","walter"],"went":["walter"]},""" +
            """"unknown":{"going":[{"at":"10:30","n":2}],"went":2,"didntGo":0,"rated":{"n":2,"avg":7}}}"""
        val r = runJson.decodeFromString(RunCount.serializer(), json)
        assertEquals(
            listOf(RunPart("10:00 · "), RunPart("A W", true), RunPart(" +3 going · went "), RunPart("W", true), RunPart(" +2 · 7.3/10")),
            r.parts(setOf("walter", "apphia")),
        )
        assertEquals("10:00 · 5 going · went 3 · 7.3/10", r.line())
        assertEquals(listOf("Ma", "Mi", "W"), RunPart.initials(listOf("mariegrace", "mike", "walter")))
    }

    @Test
    fun syncedFromOtherDevices() {
        // #75: going said on the phone, the server's went, my unsent rating on top
        var log = RunLog().record(RunCmd.RATE, run, score = 8, seq = 1, now = now)
        log = log.synced(listOf(RunState(run, "going", at = "10:30"), RunState(run, "went"), RunState("2026-12-01/kihei/14", "not-going")))
        assertEquals(mapOf(run to MyRun(run, at = "10:30", outcome = RunCmd.WENT, score = 8)), log.mine)
        assertEquals(8, log.synced(null).mine[run]?.score) // an older server: keep what I have
        val ack = runJson.decodeFromString(Ack.serializer(), """{"acked":1,"state":{"account":{},"mine":[{"run":"$run","cmd":"went","at":null,"score":null}],"uploads":[],"export":null}}""")
        assertEquals(listOf(RunState(run, "went")), ack.state.mine)
    }

    @Test
    fun runForARecording() {
        val start = now.plusSeconds(20 * 60) // 08:20
        var log = RunLog()
        assertEquals("2026-12-01/maliko/08", log.run(Spot.MALIKO, start))
        log = log.record(RunCmd.GOING, run, at = "10:30", seq = 1, now = now)
            .record(RunCmd.GOING, "2026-12-01/maliko/07", at = "07:45", seq = 2, now = now)
        assertEquals("2026-12-01/maliko/07", log.run(Spot.MALIKO, start))
        assertEquals("2026-12-01/kihei/08", log.run(Spot.KIHEI, start))
        assertNull(log.went(start))
        log = log.record(RunCmd.WENT, run, seq = 3, now = now)
        assertEquals(run, log.went(start)?.run)
    }
}
