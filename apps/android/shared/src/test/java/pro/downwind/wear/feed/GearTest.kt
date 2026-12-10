package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

// Changing an upload's foil and board in any state, and the "unspecified"
// placeholder. Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/UploadTests.swift
// (testGearChangesInAnyState, testGearNames).
class GearTest {
    private fun upload(id: String, state: UploadState = UploadState.ACCEPTED) =
        Upload(id, "$id.gpx", GearName.UNSPECIFIED, GearName.UNSPECIFIED, created = 0.0, state = state)

    @Test
    fun gearChangesInAnyState() {
        var log = UploadLog().accept(upload("a"))
        // Changed while it's being sent with the old gear: it goes again once it's in.
        log = log.setGear("a", "new Axis 1180", "Gator")
        assertTrue(log.gearUnsent.isEmpty()) // not on the server yet
        log = log.sentWith("a", GearName.UNSPECIFIED, GearName.UNSPECIFIED)
        log = log.heard(UploadStatus("a", UploadState.QUEUED, foil = GearName.UNSPECIFIED, board = GearName.UNSPECIFIED, gearPending = false), 1.0)
        assertEquals("new Axis 1180", log["a"]!!.foil) // ours stands until the server has it
        assertEquals(listOf("a"), log.gearUnsent.map { it.id })
        log = log.gearSent(UploadStatus("a", UploadState.QUEUED, foil = "new Axis 1180", board = "Gator", gearPending = false), "new Axis 1180", "Gator", 2.0)
        assertTrue(log.gearUnsent.isEmpty())
        // Imported, then changed: waiting until the run has it.
        log = log.heard(UploadStatus("a", UploadState.DONE), 3.0)
        log = log.setGear("a", "585", null)
        log = log.gearSent(UploadStatus("a", UploadState.DONE, foil = "585", gearPending = true), "585", null, 4.0)
        assertEquals(listOf("a"), log.waiting.map { it.id })
        assertTrue(log["a"]!!.gearBusy)
        log = log.heard(UploadStatus("a", UploadState.DONE, foil = "585", gearPending = false, gearError = "no foil matches '585'"), 5.0)
        assertTrue(log.waiting.isEmpty())
        assertEquals("no foil matches '585'", log["a"]!!.gearError)
        // Held runs never went to the server: nothing to send.
        log = log.accept(upload("h", UploadState.HELD)).setGear("h", "585", null)
        assertFalse(log["h"]!!.gearChanged)
    }

    @Test
    fun gearNames() {
        assertEquals("Axis 1180", GearName.shown("new Axis 1180"))
        assertEquals("Unspecified", GearName.shown("Unspecified"))
        assertEquals("Unspecified", GearName.shown(null))
        assertEquals("F4 585", GearName.shown("F4 585"))
    }

    @Test
    fun unspecifiedIsNotGear() {
        val g = Gear.fromCsv("ts,foil,board\n100,F4 585,unspecified\n200,unspecified,Gator\n")
        assertEquals(listOf("F4 585"), g.foils)
        assertEquals(listOf("Gator"), g.boards)
    }

    @Test
    fun lastTripFromEachBeach() {
        val g = Gear.fromCsv(
            "ts,foil,board,start_beach,end_beach,end_lat,end_lon\n" +
                "100,F4,Gator,Ohukai Rd,Wailea,20.68,-156.44\n" +
                "300,F4,Gator,Ohukai Rd,Maluaka,20.64,-156.44\n" +
                "200,F4,Gator,Ohukai Rd,Keawakapu,20.70,-156.44\n" +
                "400,F4,Gator,,Kanaha,20.9,-156.44\n",
        )
        assertEquals(Trip(Destination("Maluaka", 20.64, -156.44), 300.0), g.trips["Ohukai Rd"])
        assertEquals(1, g.trips.size)
    }

    @Test
    fun runWindows() {
        val w = RunWindows.fromCsv(
            "id,ts,duration_sec,start_beach,end_beach,health_source\na,1000,3600,Green Church,Maluaka,Workout\nb,\"x\",10,,,\nc,20000,600,,,\n",
        )
        assertEquals(listOf(RunSpan(1000.0, 4600.0, "Green Church → Maluaka", true), RunSpan(20000.0, 20600.0)), w.runs)
        assertTrue(w.covers(1200.0, 4000.0))
        assertTrue(w.covers(4600.0 + 500, 9000.0))
        assertFalse(w.covers(4600.0 + 700, 9000.0))
        assertEquals(20000.0, w.run(19900.0, 20500.0)?.start)
        assertEquals(emptyList<RunSpan>(), RunWindows.fromCsv("id,foil\n").runs)
    }

    @Test
    fun healthLog() {
        fun item(id: String, t: Double, wanted: Boolean = true, hash: String = "h") =
            HealthLog.Item(id, t, t + 3000, "Workout", emptyList(), hash, null, wanted)
        val runs = RunWindows(listOf(RunSpan(1000.0, 4600.0, "A → B", true), RunSpan(100_000.0, 103_000.0)))
        var log = HealthLog().take(item("on", 1000.0)).markSent("on", "h")
            .take(item("wait", 100_000.0)).markSent("wait", "h")
            .take(item("send", 100_000.0, hash = "new"))
            .take(item("none", 50_000.0, wanted = false, hash = ""))
        assertEquals(HealthLog.State.ON_RUN, HealthLog.state(log.items["on"]!!, runs))
        assertEquals(HealthLog.State.WAITING_FOR_SITE, HealthLog.state(log.items["wait"]!!, runs))
        assertEquals(HealthLog.State.TO_SEND, HealthLog.state(log.items["send"]!!, runs))
        assertEquals(HealthLog.State.NO_RUN, HealthLog.state(log.items["none"]!!, runs))
        log = log.take(item("on", 1000.0, hash = "h2"))
        assertEquals("h", log.items["on"]?.sent)
        assertEquals(2, log.counts(runs)[HealthLog.State.TO_SEND])
        val months = HealthLog()
            .take(item("dec", 1_796_868_000.0)).take(item("nov", 1_795_000_000.0)).take(item("nov2", 1_794_900_000.0))
            .months(RunWindows(), java.time.ZoneId.of("Pacific/Honolulu"))
        assertEquals(listOf("2026-12", "2026-11"), months.map { it.month })
        assertEquals(listOf("nov", "nov2"), months[1].items.map { it.id })
    }
}
