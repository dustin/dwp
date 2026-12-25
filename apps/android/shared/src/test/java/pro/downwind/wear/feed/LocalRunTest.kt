package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The phone's own runs in the runs list (dwp #176): LocalRun.merged. */
class LocalRunTest {
    private fun run(id: String, start: Double, local: Boolean = false) =
        RunSummary(id = id, start = start, durationSec = 60.0, distanceKm = 1.0, local = local)

    private fun upload(id: String, state: UploadState = UploadState.QUEUED, report: UploadReport? = null, trial: Boolean? = null) =
        Upload(id = id, fileName = "$id.gpx", foil = "unspecified", created = 0.0, state = state, report = report, trial = trial)

    @Test
    fun aRunOnThePhoneIsListedUntilTheServerHasIt() {
        val server = listOf(run("a", 100.0), run("b", 300.0))
        val computed = mapOf("u1" to run("u1", 200.0, local = true), "u2" to run("u2", 400.0, local = true))
        val log = UploadLog(uploads = listOf(
            upload("u1"),
            // imported as b, which runs.csv has: the server's row only
            upload("u2", UploadState.DONE, UploadReport(url = "https://dustin.downwind.pro/run.html?id=B")),
        ))
        assertEquals(listOf("b", "u1", "a"), LocalRun.merged(log, server, computed).map { it.id })
    }

    @Test
    fun importedButNotInRunsCsvYetStaysListed() {
        val log = UploadLog(uploads = listOf(upload("u1", UploadState.DONE, UploadReport(run = "c"))))
        val got = LocalRun.merged(log, listOf(run("a", 1.0)), mapOf("u1" to run("u1", 200.0, local = true)))
        assertEquals(listOf("u1", "a"), got.map { it.id })
    }

    @Test
    fun anImportedCopyAMergeReplacedIsNot() {
        // u1 imported as c; u2 (the watch's copy) merged with it as d, which replaced c (#196)
        val log = UploadLog(uploads = listOf(
            upload("u1", UploadState.DONE, UploadReport(run = "c")),
            upload("u2", UploadState.DONE, UploadReport(run = "d")),
        ))
        val computed = mapOf("u1" to run("u1", 110.0, local = true), "u2" to run("u2", 100.0, local = true))
        assertEquals(listOf("d"), LocalRun.merged(log, listOf(run("d", 100.0)), computed).map { it.id })
    }

    @Test
    fun aNotYetImportedCopyStaysListed() {
        val got = LocalRun.merged(UploadLog(uploads = listOf(upload("u1"))), listOf(run("a", 100.0)),
            mapOf("u1" to run("u1", 110.0, local = true)))
        assertEquals(listOf("u1", "a"), got.map { it.id })
    }

    @Test
    fun trialsAndBackupsAndUncomputedAreNot() {
        val log = UploadLog(uploads = listOf(upload("t", trial = true), upload("k", UploadState.BACKUP), upload("n")))
        val computed = mapOf("t" to run("t", 2.0, true), "k" to run("k", 3.0, true))
        assertEquals(listOf("a"), LocalRun.merged(log, listOf(run("a", 1.0)), computed).map { it.id })
    }

    @Test
    fun serverRunFromReport() {
        assertEquals("abc", LocalRun.serverRun(upload("u", report = UploadReport(run = "ABC"))))
        assertEquals("d1", LocalRun.serverRun(upload("u", report = UploadReport(url = "https://x/run.html?id=D1&y=2"))))
        assertNull(LocalRun.serverRun(upload("u")))
    }

    @Test
    fun withoutRunRulesStillDistanceAndTime() {
        val gpx = """<?xml version="1.0"?><gpx><trk><trkseg>""" +
            (0 until 120).joinToString("") { i -> """<trkpt lat="${20.95 + i * 0.00004}" lon="-156.4"><time>2026-12-20T20:${"%02d".format(i / 60)}:${"%02d".format(i % 60)}Z</time></trkpt>""" } +
            "</trkseg></trk></gpx>"
        val p = LocalRun.process(gpx.toByteArray(), RunRules.EMPTY)
        val s = LocalRun.summary("u", p, RunRules.EMPTY)
        assertEquals(119.0, s.durationSec, 1e-9)
        assertEquals(0.53, s.distanceKm, 0.01)
        assertEquals(RunSummary.UNKNOWN_BEACH, s.startBeach)
        assertNull(s.maxDistanceFromLand)
        assertEquals(0, p.rulesVersion)
    }

    @Test
    fun aCheckIsKeyedAsTheDatabaseHasIt() {
        val c = LocalRun.checkStats(ImportStats.Stats(ts = 1.0, distanceKm = 2.0, paddleUpCount = 3, startBeach = "b"))
        // db/schema.sql run_check_diffs compares these keys
        assertEquals(setOf("ts", "distance_km", "duration_sec", "avg_speed_kmh", "max_speed_kmh", "max_speed_1k", "max_distance",
            "min_foiling_hr", "avg_foiling_hr", "longest_segment_distance", "longest_segment_start", "longest_segment_end",
            "paddle_up_count", "distance_to_first_paddle_up", "distance_on_foil", "duration_on_foil", "course_start",
            "course_end", "course_sec", "course_distance", "start_pos", "end_pos"), c.keys)
        assertEquals("3", c["paddle_up_count"].toString())
        assertEquals("\"b\"", c["start_pos"].toString())
        assertEquals("null", c["end_pos"].toString())
    }
}
