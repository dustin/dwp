package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.ZoneOffset
import kotlin.math.PI
import kotlin.math.cos

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RecordingTests.swift.
class RecordingTest {
    private val t0 = 1_764_700_000.0 // 2025-12-02T18:26:40Z

    /** Heading east at `v` m/s near Kīhei, one fix a second. */
    private fun fixes(n: Int, v: Double = 5.0, from: Double = t0, acc: Double = 5.0): List<Fix> {
        val mPerDegLon = 111_320 * cos(20.75 * PI / 180)
        return (0 until n).map { i -> Fix(from + i, 20.75, -156.46 + i * v / mPerDegLon, acc = acc, spd = v) }
    }

    private fun header() = RunHeader(
        session = "8F2C6C3E-5B1E-4C55-9E57-3F1E7A0D9C11", started = t0, spot = Spot.KIHEI,
        foil = "Axis Spitfire 1180", board = "Kalama 105", live = true, app = "wear/1.0",
    )

    @Test
    fun journalRoundTripSurvivesATornLine() {
        val f = File.createTempFile("run", ".jsonl")
        try {
            val j = Journal.create(f, header())
            for (x in fixes(3)) j.append(x)
            j.append(Beat(t0 + 1, 140.0))
            j.close()
            f.appendText("{\"k\":\"f\",\"f\":{\"t\":17") // a crash mid-write leaves half a line
            val again = Journal.reopen(f)
            again.append(fixes(1, from = t0 + 3)[0])
            again.end(t0 + 4)
            again.close()
            val rec = RunRecord.read(f.readBytes())!!
            assertEquals(header(), rec.header)
            assertEquals(4, rec.fixes.size)
            assertEquals(listOf(Beat(t0 + 1, 140.0)), rec.beats)
            assertEquals(t0 + 4, rec.ended!!, 0.0)
        } finally {
            f.delete()
        }
    }

    @Test
    fun statsSpeedDistanceAndGlitches() {
        val s = RunStats(t0)
        for (f in fixes(60, v = 6.0)) s.add(f)
        assertEquals(6.0, s.speed(t0 + 59)!!, 0.01)
        assertEquals(354.0, s.meters, 3.0)
        // A wild fix 5 km away is a glitch: no distance, no top speed.
        val w = fixes(1, from = t0 + 60)[0]
        s.add(w.copy(lat = w.lat + 0.05, spd = 40.0))
        assertEquals(354.0, s.meters, 3.0)
        assertEquals(6.0, s.max5(t0 + 60)!!, 0.01)
        // Poor accuracy doesn't count either.
        s.add(Fix(t0 + 61, 20.75, -156.45, acc = 80.0, spd = 20.0))
        assertEquals(6.0, s.best!!, 0.01)
        assertEquals(t0 + 59, s.lastMoved!!, 0.0)
    }

    @Test
    fun max5ForgetsOldSpeeds() {
        val s = RunStats(t0)
        for (f in fixes(10, v = 9.0)) s.add(f)
        for (f in fixes(10, v = 4.0, from = t0 + 400)) s.add(f)
        assertEquals(4.0, s.max5(t0 + 409)!!, 0.01)
        assertEquals(9.0, s.best!!, 0.01)
    }

    @Test
    fun trimCutsAfterTheLastMovement() {
        val rec = RunRecord(
            header(), fixes(100, v = 5.0) + fixes(600, v = 0.0, from = t0 + 100),
            listOf(Beat(t0 + 50, 150.0), Beat(t0 + 500, 90.0)), t0 + 700,
        )
        val cut = rec.trimmed()
        assertEquals(t0 + 129, cut.fixes.last().t, 0.0)
        assertEquals(1, cut.beats.size)
        assertEquals(t0 + 129, cut.ended!!, 0.0)
    }

    @Test
    fun gpxHasHeartRateAndNames() {
        val rec = RunRecord(header(), fixes(30), listOf(Beat(t0 + 2, 141.4), Beat(t0 + 25, 150.0)))
        val text = String(rec.gpx())
        assertTrue(text.contains("<gpxtpx:hr>141</gpxtpx:hr>"))
        assertTrue(text.contains("<time>2025-12-02T18:26:40.000Z</time>"))
        assertEquals(30, Regex("<trkpt ").findAll(text).count())
        val sum = rec.summary()
        assertEquals(30, sum.points)
        assertEquals(145.0, sum.meters, 2.0)
        assertEquals(29.0, sum.duration!!, 0.0)
        assertEquals("2025-12-02 08:26 Kīhei", rec.name)
        assertEquals("2025-12-02 0826 Kihei.gpx", rec.fileName)
    }

    @Test
    fun pinsGoToTheJournalAndTheGpx() {
        val f = File.createTempFile("run", ".jsonl")
        try {
            val j = Journal.create(f, header())
            for (x in fixes(5)) j.append(x)
            j.pin(Pin(t0 + 3.4))
            j.pin(Pin(t0 + 60, "📤 Sent: Heading in")) // after the last fix: the last fix; a message sent
            j.close()
            val rec = RunRecord.read(f.readBytes())!!
            assertEquals(listOf(Pin(t0 + 3.4), Pin(t0 + 60, "📤 Sent: Heading in")), rec.pins)
            assertEquals(2, rec.trimmed().pins.size)
            val text = String(rec.gpx())
            val f3 = fixes(5)[3]
            val f4 = fixes(5)[4]
            assertTrue(text.contains("<wpt lat=\"${RunRecord.coord(f3.lat)}\" lon=\"${RunRecord.coord(f3.lon)}\">" +
                "<time>2025-12-02T18:26:43.400Z</time><name>Marked 08:26:43</name>"))
            assertTrue(text.contains("<wpt lat=\"${RunRecord.coord(f4.lat)}\" lon=\"${RunRecord.coord(f4.lon)}\">"))
            assertEquals(2, Regex("<type>pin</type></wpt>").findAll(text).count())
            assertTrue(text.contains("<name>📤 Sent: Heading in</name>"))
            // Waypoints come before the track (GPX 1.1 order), and aren't points.
            assertTrue(text.indexOf("<wpt") < text.indexOf("<trk>"))
            assertEquals(5, Regex("<trkpt ").findAll(text).count())
            // No fixes: nowhere to put a pin.
            assertFalse(String(RunRecord(header(), pins = listOf(Pin(t0))).gpx()).contains("<wpt"))
        } finally {
            f.delete()
        }
    }

    @Test
    fun pinsInTheBatch() {
        fun sent(pins: List<Pin>) = liveJson.encodeToString(LiveBody.serializer(), Live.body("K", header(), emptyList(), ended = false, pins = pins))
        assertTrue(sent(emptyList()).contains("\"pins\":null"))
        val body = sent(listOf(Pin(5.0), Pin(9.0, "📤 Sent: Heading in")))
        assertTrue(body.contains("\"pins\":[{\"t\":5.0,\"name\":null},{\"t\":9.0,\"name\":\"📤 Sent: Heading in\"}]"))
        assertEquals(Live.MAX_PINS, Live.body("K", header(), emptyList(), ended = false, pins = (1..250).map { Pin(it.toDouble()) }).pins!!.size)
    }

    @Test
    fun livePointsAfterTheServersLast() {
        val fx = fixes(20) + Fix(t0 + 19.5, Double.NaN, 0.0) // never sent
        val beats = listOf(Beat(t0, 300.0), Beat(t0 + 8, 130.0))
        val pts = Live.points(fx, beats, after = t0.toLong() + 4)
        assertEquals(15, pts.size)
        assertEquals(t0.toLong() + 5, pts.first().t)
        assertEquals(130, pts.first().hr)
        assertEquals(7, Live.points(fx, beats, 0, limit = 7).size)
        assertNull(Live.points(fx, beats, 0).first().hr) // 300 bpm is out of range
        assertEquals("2025-12-02T08:26:40-10:00", Live.iso(t0))
        val body = recJson.encodeToString(LiveBody.serializer(), Live.body("K", header(), pts.take(1), ended = false))
        assertFalse(body.contains("ended"))
        assertTrue(body.contains("\"spot\":\"kihei\""))
    }

    @Test
    fun nearestSpot() {
        assertEquals(Spot.KIHEI, spotNear(20.78, -156.46))
        assertEquals(Spot.MALIKO, spotNear(20.94, -156.34))
        assertNull(spotNear(21.3, -157.8))
    }

    @Test
    fun fieldsFormat() {
        val now = t0 + 3725
        val n = RunNow(
            now = now, started = t0, heartRate = 148.0, heartRateAt = now - 20, speed = 6.0, meters = 6420.0,
            sharing = true, liveSentAt = now - 6, zone = ZoneOffset.UTC,
        )
        assertEquals("1:02:05", Slot(Field.DURATION).shown(n).value)
        assertEquals(FieldShown("21.6", "km/h"), Slot(Field.SPEED).shown(n))
        assertEquals("11.7", Slot(Field.SPEED, speed = SpeedUnit.KNOTS).shown(n).value)
        assertTrue(Slot(Field.HEART_RATE).shown(n).dim)
        assertEquals("6.42", Slot(Field.DISTANCE).shown(n).value)
        assertEquals(FieldShown("6s", "ago"), Slot(Field.LIVE).shown(n))
        assertTrue(Slot(Field.GPS).shown(n).warn)
        assertEquals("19:28", Slot(Field.CLOCK).shown(n).value)
        val p = RunPage(PageLayout.TWO, listOf(Slot(Field.SPEED))).fit()
        assertEquals(2, p.slots.size)
        assertEquals(listOf(Field.SPEED), p.copy(layout = PageLayout.ONE).fit().slots.map { it.field })
        // The standard first page is the hero, and a setup saved before Show units existed has units on.
        assertEquals(5, RunScreen.standard.pages[0].slots.size)
        val old = recJson.decodeFromString(RunScreen.serializer(), "{\"pages\": [{\"layout\": \"hero\", \"slots\": []}], \"maxHaptic\": false}")
        assertTrue(old.showUnits)
        assertEquals(5, old.pages[0].fit().slots.size)
        assertEquals(RunScreen.standard, recJson.decodeFromString(RunScreen.serializer(), recJson.encodeToString(RunScreen.serializer(), RunScreen.standard)))
    }

    @Test
    fun uploadsDedupeAndTrialSettles() {
        val u = Upload("A", "x.gpx", "f", created = t0, source = "wear/1.0", trial = true)
        var log = UploadLog().accept(u).accept(u)
        assertEquals(1, log.uploads.size)
        log = log.heard(UploadStatus("A", UploadState.QUEUED), t0)
        log = log.heard(UploadStatus("A", UploadState.TRIAL), t0)
        assertTrue(log["A"]!!.state.settled)
        log = log.heard(UploadStatus("A", UploadState.QUEUED), t0) // a late reply can't undo it
        assertEquals(UploadState.TRIAL, log["A"]!!.state)
        assertEquals("🧪 Kept for comparison", log["A"]!!.stateLine(false))
        val many = (1..12).fold(UploadLog()) { l, i ->
            l.accept(Upload("$i", "x", "f", created = t0)).heard(UploadStatus("$i", UploadState.DONE), t0)
        }.accept(Upload("new", "x", "f", created = t0))
        val (kept, dropped) = many.prune()
        assertEquals(11, kept.uploads.size)
        assertEquals(setOf("1", "2"), dropped.toSet())
        assertNotNull(kept["new"])
    }

    @Test
    fun aFailedUploadIsTriedAgain() {
        var log = UploadLog().accept(Upload("a", "x.gpx", "f", created = t0))
        log = log.heard(UploadStatus("a", UploadState.FAILED, UploadReport(why = "duckdb failed")), t0)
        assertTrue(log.untold.map { it.id }.contains("a"))
        // The server is trying it again: not settled, still asked about, and
        // told again how it ends (dwp #84).
        log = log.heard(
            UploadStatus("a", UploadState.FAILED, UploadReport(why = "duckdb failed"), retryAt = "2026-12-01T10:15:00-10:00"), t0,
        )
        assertEquals("⏳ Will try again: duckdb failed", log["a"]!!.stateLine(false))
        assertEquals(listOf("a"), log.waiting.map { it.id })
        assertFalse(log["a"]!!.settled)
        log = log.heard(UploadStatus("a", UploadState.QUEUED), t0)
        assertEquals(UploadState.QUEUED, log["a"]!!.state)
        assertNull(log["a"]!!.retryAt)
        assertFalse(log["a"]!!.told)
        log = log.heard(UploadStatus("a", UploadState.DONE), t0)
        assertEquals(UploadState.DONE, log["a"]!!.state)
        // A failure nothing will change stays failed, and one out of tries says so.
        val stuck = UploadLog().accept(Upload("b", "x.gpx", "f", created = t0))
            .heard(UploadStatus("b", UploadState.FAILED, UploadReport(why = "it broke"), stuck = true), t0)
        assertTrue(stuck["b"]!!.settled)
        assertEquals("❌ Needs a look: it broke", stuck["b"]!!.stateLine(false))
        assertTrue(stuck.waiting.isEmpty())
        // Hearing the same failure again (a gear change's reply) tells no one twice.
        val again = stuck.told("b")
            .heard(UploadStatus("b", UploadState.FAILED, UploadReport(why = "it broke"), stuck = true), t0)
            .heard(UploadStatus("b", UploadState.FAILED, UploadReport(why = "it broke"), stuck = false), t0)
        assertTrue(again.untold.isEmpty())
    }

    @Test
    fun aLateWordAboutAnOlderTryChangesNothing() {
        var log = UploadLog().accept(Upload("a", "x.gpx", "f", created = t0))
            .heard(UploadStatus("a", UploadState.IMPORTING, tries = 1), t0)
            .heard(UploadStatus("a", UploadState.FAILED, UploadReport(why = "it broke"), stuck = false, tries = 1), t0)
            .told("a")
        // A reply from before the failure arrives late: still failed, nobody told.
        log = log.heard(UploadStatus("a", UploadState.IMPORTING, tries = 1), t0)
        assertEquals(UploadState.FAILED, log["a"]!!.state)
        assertTrue(log.untold.isEmpty())
        // The second try, then a late word about the first: the second stands.
        log = log.heard(UploadStatus("a", UploadState.QUEUED, tries = 2), t0)
        assertEquals(UploadState.QUEUED, log["a"]!!.state)
        log = log.heard(UploadStatus("a", UploadState.FAILED, UploadReport(why = "it broke"), stuck = false, tries = 1), t0)
        assertEquals(UploadState.QUEUED, log["a"]!!.state)
        assertEquals(2, log["a"]!!.tries)
    }

    @Test
    fun tryAgainIsTheSameUpload() {
        var log = UploadLog().accept(Upload("a", "x.gpx", "f", created = t0))
            .heard(UploadStatus("a", UploadState.FAILED, UploadReport(why = "no such foil"), stuck = false, tries = 1), t0)
            .told("a")
        log = log.askRetry("a")
        assertEquals(listOf("a"), log.retryUnsent.map { it.id })
        assertFalse(log["a"]!!.settled)
        assertEquals("⏳ Trying again", log["a"]!!.stateLine(false))
        log = log.retrySent(UploadStatus("a", UploadState.QUEUED, tries = 2), t0)
        assertTrue(log.retryUnsent.isEmpty())
        assertEquals(UploadState.QUEUED, log["a"]!!.state)
        assertFalse(log["a"]!!.told)
        // A server that never took it: sent again, the same upload.
        val unknown = UploadLog().accept(Upload("b", "x.gpx", "f", created = t0))
            .refused("b", "Too big.", t0).askRetry("b").retryUnknown("b")
        assertEquals(listOf("b"), unknown.unsent.map { it.id })
    }

    @Test
    fun aNewVersionSendsAgainWhatTheServerNeverTook() {
        val log = UploadLog()
            .accept(Upload("never", "x.gpx", "f", created = t0)).refused("never", "Too big.", t0)
            .accept(Upload("server", "y.gpx", "f", created = t0))
            .heard(UploadStatus("server", UploadState.FAILED, UploadReport(why = "it broke"), stuck = true, tries = 7), t0)
            .accept(Upload("gone", "z.gpx", "f", created = t0)).refused("gone", "The file is gone from the phone.", t0)
        assertEquals(0, log["never"]!!.tries)
        // Failures the server has are still asked about; one it never took isn't.
        assertEquals(listOf("server"), log.failedOnServer.map { it.id })
        val next = log.revive("2") { it != "gone" }
        assertEquals(listOf("never"), next.unsent.map { it.id })
        assertEquals(UploadState.FAILED, next["server"]!!.state)
        assertEquals(UploadState.FAILED, next["gone"]!!.state)
        // Once a version.
        assertEquals(UploadState.FAILED, next.refused("never", "Too big.", t0).revive("2") { true }["never"]!!.state)
        // Never pruned: the file waits for a version that can send it.
        var many = UploadLog().accept(Upload("never", "x.gpx", "f", created = t0)).refused("never", "Too big.", t0)
        for (i in 0 until 12) many = many.accept(Upload("d$i", "d.gpx", "f", created = t0)).heard(UploadStatus("d$i", UploadState.DONE), t0)
        assertNotNull(many.prune().first["never"])
    }

    @Test
    fun aChangedGearTriesAFailureAgain() {
        val log = UploadLog().accept(Upload("a", "x.gpx", "nobody", created = t0))
            // The import named a foil to nobody: final, so no try is coming.
            .heard(UploadStatus("a", UploadState.FAILED, UploadReport(why = "no such foil"), stuck = false), t0)
        assertTrue(log.waiting.isEmpty())
        assertTrue(log["a"]!!.settled)
        // The rider changed the foil and the server is trying it again, so the
        // upload takes it and is told how this one ends (dwp #84).
        val next = log.heard(UploadStatus("a", UploadState.QUEUED), t0)
        assertEquals(UploadState.QUEUED, next["a"]!!.state)
        assertEquals(listOf("a"), next.waiting.map { it.id })
        assertFalse(next["a"]!!.told)
        assertFalse(next["a"]!!.settled)
        assertEquals(UploadState.DONE, next.heard(UploadStatus("a", UploadState.DONE), t0)["a"]!!.state)
    }

    @Test
    fun gearFromRunsCsv() {
        val csv = "ts,foil,board,distance_km\n" +
            "100,\"Axis, Spitfire 1180\",Kalama 105,10\n" +
            "300,Armstrong HA 1125,unknown,8\n" +
            "200,\"Axis, Spitfire 1180\",Kalama 95,9\n"
        val g = Gear.fromCsv(csv)
        assertEquals(listOf("Armstrong HA 1125", "Axis, Spitfire 1180"), g.foils)
        assertEquals(listOf("Kalama 95", "Kalama 105"), g.boards)
    }

    @Test
    fun eventsAndGapsReachTheJournalAndGpx() {
        val f = File.createTempFile("run", ".jsonl")
        try {
            val j = Journal.create(f, header())
            for (x in fixes(3)) j.append(x)
            j.append(Beat(t0 + 30, 150.0))
            j.event(RecorderEvent(t0 + 50, "suspended", "app didn't run for 40 s & <more>"))
            for (x in fixes(3, from = t0 + 60)) j.append(x)
            j.close()

            val rec = RunRecord.read(f.readBytes())!!
            assertEquals(listOf(RecorderEvent(t0 + 50, "suspended", "app didn't run for 40 s & <more>")), rec.events)
            assertEquals(listOf((t0 + 2) to (t0 + 60)), rec.gaps())
            assertEquals(t0 + 62, rec.lastAlive, 0.0)
            val data = rec.gpx()
            val text = String(data)
            assertTrue(text.contains("kind=\"suspended\">app didn't run for 40 s"))
            assertTrue(text.contains("&amp; &lt;more&gt;</dwp:event>"))
            assertTrue(text.contains("<dwp:gap from=\"2025-12-02T18:26:42.000Z\" to=\"2025-12-02T18:27:40.000Z\" seconds=\"58\" beats=\"1\"/>"))
            assertEquals(6, GPXSummary.read(data)!!.points)
            // Events survive the trim at the last movement.
            assertEquals(1, rec.trimmed().events.size)
            // No events, no gaps: no extensions at all.
            val quiet = RunRecord(header(), fixes = fixes(5))
            assertFalse(String(quiet.gpx()).contains("dwp:recorder"))
            assertFalse(String(quiet.gpx()).contains("<extensions>\n"))
        } finally {
            f.delete()
        }
    }

    @Test
    fun aliveOnlyWhenTheFixesStop() {
        val fx = fixes(10)
        val beats = listOf(Beat(t0 + 9, 150.0))
        assertNull(Live.alive(fx, beats, t0, now = t0 + 20))
        assertEquals(LiveAlive((t0 + 50).toLong(), 150), Live.alive(fx, beats, t0, now = t0 + 50))
        assertEquals(LiveAlive((t0 + 200).toLong(), null), Live.alive(fx, beats, t0, now = t0 + 200))
        // No fix at all yet: counted from the start.
        assertNull(Live.alive(emptyList(), emptyList(), t0, now = t0 + 10))
        assertEquals(LiveAlive((t0 + 40).toLong(), null), Live.alive(emptyList(), emptyList(), t0, now = t0 + 40))
        val body = liveJson.encodeToString(
            LiveBody.serializer(),
            Live.body("k", header(), emptyList(), ended = false, alive = LiveAlive(5, null)),
        )
        assertTrue(body, body.contains("\"alive\":{\"t\":5,\"hr\":null}"))
    }
}
