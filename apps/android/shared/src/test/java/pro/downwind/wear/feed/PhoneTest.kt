package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

// What the Android phone app adds to the shared code: the live map's
// trails, GPX files shared to it, the rider's stats, and phone runs held
// for the watch's copy. Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests
// (LiveTrailsTests, UploadsTests).
class PhoneTest {
    private fun session(rider: String, id: String, vararg pts: List<Double?>, ended: Double? = null, replay: LiveFeed.Replay? = null) =
        LiveFeed.Session(rider, id, "maliko", 1000.0, null, ended, pts.toList(), replay)

    @Test
    fun trailsMergeAndBreakAtGaps() {
        var t = LiveTrails().take(
            LiveFeed(1100.0, listOf(session("walter", "s1", listOf(1000.0, 20.9, -156.4, 5.0), listOf(1001.0, 20.9001, -156.4001)))),
            full = true,
        )
        // A later small poll adds points (and repeats one); a long gap breaks the line.
        t = t.take(
            LiveFeed(1200.0, listOf(session("walter", "s1", listOf(1001.0, 20.9001, -156.4001), listOf(1100.0, 20.91, -156.41), listOf(1101.0, 20.9101, -156.4101)))),
            full = false,
        )
        val w = t.riders.getValue("walter")
        assertEquals(4, w.points.size)
        assertEquals(1101.0, t.after, 0.0)
        assertEquals(2, w.lines.size)
        // A full poll without the rider drops them; a new session starts a new trail.
        assertTrue(t.take(LiveFeed(1300.0, emptyList()), full = true).riders.isEmpty())
        val t2 = t.take(LiveFeed(1300.0, listOf(session("walter", "s2", listOf(1290.0, 20.8, -156.3)))), full = false)
        assertEquals(1, t2.riders.getValue("walter").points.size)
    }

    @Test
    fun trailStatsAndReplays() {
        val pts = (0..20).map { listOf(1000.0 + it, 20.9, -156.4 + it * 0.00005, 6.0, 140.0) }.toTypedArray()
        val t = LiveTrails().take(
            LiveFeed(1030.0, listOf(session("dustin", "s1", *pts, replay = LiveFeed.Replay("gpx:x.gpx", 900.0)))),
            full = true,
        )
        val tr = t.shown.single()
        assertTrue(tr.isReplay)
        assertEquals(900.0, tr.replayOf!!, 0.0)
        val st = tr.stats(1030.0)!!
        assertEquals(6.0, st.speed!!, 0.0)
        assertEquals(140, st.hr)
        assertEquals(20.0, st.seconds, 0.0)
        assertEquals(10.0, st.age, 0.0)
        assertTrue(st.meters > 90 && st.meters < 120)
    }

    @Test
    fun gpxSummary() {
        val gpx = """<?xml version="1.0"?>
            <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>
            <trkpt lat="20.9" lon="-156.4"><time>2026-12-02T20:00:00Z</time></trkpt>
            <trkpt lat="20.91" lon="-156.4"><time>2026-12-02T20:10:00.500Z</time></trkpt>
            </trkseg></trk></gpx>""".toByteArray()
        val s = GPXSummary.read(gpx)!!
        assertEquals(2, s.points)
        assertEquals(Instant.parse("2026-12-02T20:00:00Z").epochSecond.toDouble(), s.start!!, 0.0)
        assertEquals(600.5, s.duration!!, 0.001)
        assertEquals(1112.0, s.meters, 5.0)
        assertNull(GPXSummary.read("not xml".toByteArray()))
        assertNull(GPXSummary.read("<kml></kml>".toByteArray()))
    }

    @Test
    fun gpxTrack() {
        val gpx = """<?xml version="1.0"?><gpx xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1"><trk><trkseg>
            <trkpt lat="20.9" lon="-156.4"><ele>1.5</ele><time>2026-12-02T20:00:00Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>131</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
            <trkpt lat="20.91" lon="-156.4"><time>2026-12-02T20:00:01.500Z</time></trkpt>
            <trkpt lat="20.92" lon="-156.4"></trkpt>
            </trkseg></trk></gpx>""".toByteArray()
        val pts = GPXTrack.read(gpx)
        assertEquals(2, pts.size)
        assertEquals(GPXTrack.Pt(Instant.parse("2026-12-02T20:00:00Z").epochSecond.toDouble(), 20.9, -156.4, 1.5, 131), pts[0])
        assertEquals(null, pts[1].hr)
        assertEquals(1.5, pts[1].t - pts[0].t, 0.001)
        assertTrue(GPXTrack.read("not xml".toByteArray()).isEmpty())
    }

    @Test
    fun gearStats() {
        // 2026-06-01 and 2025-06-01 (HST), newest first in the lists.
        val csv = "ts,foil,board,distance_km,distance_on_foil\n" +
            "1780308000,Axis 1180,Kalama,10.0,8000\n" +
            "1748772000,Spitfire,\"Board, big\",5.5,2500\n"
        val g = Gear.fromCsv(csv, Instant.parse("2026-12-03T00:00:00Z"))
        assertEquals(listOf("Axis 1180", "Spitfire"), g.foils)
        assertEquals(listOf("Kalama", "Board, big"), g.boards)
        assertEquals(1780308000.0, g.latest!!, 0.0)
        val st = g.stats!!
        assertEquals(2, st.all.runs)
        assertEquals(15.5, st.all.km, 1e-9)
        assertEquals(10.5, st.all.foilKm, 1e-9)
        assertEquals(2026, st.year)
        assertEquals(1, st.thisYear.runs)
        assertNull(Gear.fromCsv("ts,foil,board\n").stats)
    }

    private fun up(id: String, source: String?, start: Double, end: Double, state: UploadState = UploadState.ACCEPTED) =
        Upload(id, "$id.gpx", "f", null, GPXSummary(start, end, 1000.0, 10), start, state, source = source)

    @Test
    fun phoneRunsWaitForTheWatch() {
        var log = UploadLog().accept(up("p", "phone/1.0", 1000.0, 2000.0, UploadState.HELD))
        // Not yet 3 h after the run: still held. After: sent after all.
        assertEquals(UploadState.HELD, log.release(2000.0 + 3600)["p"]!!.state)
        assertEquals(UploadState.ACCEPTED, log.release(2000.0 + UploadLog.HOLD_FOR + 1)["p"]!!.state)
        // The watch's run arrives: the phone's becomes a backup, told already.
        val w = up("w", "wear/1.0.5", 990.0, 2010.0)
        log = log.accept(w)
        val (next, ids) = log.supersede(w, 2100.0)
        assertEquals(listOf("p"), ids)
        assertEquals(UploadState.BACKUP, next["p"]!!.state)
        assertTrue(next["p"]!!.told)
        assertTrue(next["p"]!!.state.settled)
        assertTrue(w.fromWatch)
        assertFalse(w.fromPhone)
        // A run at another time isn't touched.
        assertFalse(up("x", "phone/1", 5000.0, 6000.0).overlaps(w))
    }

    @Test
    fun trialsMoveOnAndTell() {
        var log = UploadLog().accept(up("a", "wear/1", 0.0, 1.0, UploadState.TRIAL).copy(told = true, finished = 5.0))
        log = log.heard(UploadStatus("a", UploadState.DONE, UploadReport(text = "ok")), 10.0)
        assertEquals(UploadState.DONE, log["a"]!!.state)
        assertFalse(log["a"]!!.told)
        assertEquals(listOf("a"), log.untold.map { it.id })
        assertTrue(log.told("a").untold.isEmpty())
        // Never backwards.
        assertEquals(UploadState.DONE, log.heard(UploadStatus("a", UploadState.QUEUED), 11.0)["a"]!!.state)
    }

    @Test
    fun vouchGoesOnce() {
        val log = RunLog(vouch = "abc")
        assertTrue(log.wantsWord)
        assertEquals(listOf("abc"), log.devices)
        assertNull(log.vouched("abc").vouch)
        assertNotNull(log.vouched("other").vouch)
        val body = runJson.encodeToString(RunBatch.serializer(), RunBatch("k", emptyList()))
        assertFalse(body.contains("devices"))
    }
}
