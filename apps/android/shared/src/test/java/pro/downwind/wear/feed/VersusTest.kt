package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Same cases as DwpFeedTests/VersusTests.swift.
class VersusTest {
    @Test
    fun ridersAndTheirOptOuts() {
        val rs = SiteRider.list("rider,name,hub,versus,compare,together,runs\ndustin,Dustin,,,,,10\nwalter,Walter,,false,,true,5\nmarie,,,,false,false,0\n")
        assertEquals(listOf("dustin", "walter", "marie"), rs.map { it.rider })
        assertTrue(rs[0].versus && rs[0].compare && rs[0].together)
        assertFalse(rs[1].versus)
        assertTrue(rs[1].together)
        assertFalse(rs[2].compare || rs[2].together)
        assertEquals("no name: the username as it is (dwp #213)", "marie", rs[2].name)
        assertNull(rs[2].named)
    }

    @Test
    fun versusSideFromSummary() {
        val json = """
            {"versus": {"year": 2026, "first": 100, "latest": 200, "total": {"n": 98, "km": 1490.5, "onFoil": null},
              "this_year": {"n": 22}, "recent": {}, "avg": {"hr": 131}, "spot_count": 4,
              "months": [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
              "records": [{"key": "max_speed", "label": "Top speed", "lower": false, "value": 33.9, "display": "33.9 km/h",
                           "id": "r1", "ts": 150, "route": "Maliko → Kahului Harbor"},
                          {"key": "avg_hr", "label": "Lowest avg foiling HR", "lower": true, "value": null}]}}
        """.trimIndent()
        val v = RiderSummary.fromJson(json).versus!!
        assertEquals(2026, v.year)
        assertEquals(1490.5, v.value("total", "km")!!, 1e-9)
        assertNull(v.value("total", "onFoil"))
        assertEquals(12, v.months.size)
        assertEquals("r1", v.records[0].runId)
        assertNull(v.records[1].value)
        assertTrue(v.records[1].lower)
        assertNull(RiderSummary.fromJson("{}").versus)
    }

    @Test
    fun winners() {
        assertEquals(-1, VersusRow.winner(5.0, 3.0, lower = false))
        assertEquals(1, VersusRow.winner(5.0, 3.0, lower = true))
        assertEquals(0, VersusRow.winner(5.0, 5.0, lower = false))
        assertEquals(0, VersusRow.winner(null, 5.0, lower = false))
        assertEquals(0, VersusRow.winner(5.0, 3.0, lower = false, neutral = true))
        assertEquals("1,466 km", VersusRow("", "", "", VersusRow.Unit.KM).text(1466.0))
    }

    private fun p(t: Double, d: Double) = TrackPoint(t, 20 + d / 110540, -156.0, distance = d)

    @Test
    fun runsOnOneClock() {
        // Together: on the time of day. A started 10 s earlier and goes 10 m/s; B 12 m/s.
        val a = listOf(p(1000.0, 0.0), p(1100.0, 1000.0))
        val b = listOf(p(1010.0, 0.0), p(1110.0, 1200.0))
        val together = RunsOnOneClock(listOf(a, b), together = true)
        assertEquals(1000.0, together.start, 0.0)
        assertEquals(1110.0, together.end, 0.0)
        assertEquals(500.0, together.at(0, 1050.0)!!.distance, 1e-9)
        assertEquals(0.0, together.at(1, 1005.0)!!.distance, 0.0) // not started: its first point
        assertEquals(500.0 - 480.0, together.ahead(1050.0)!!, 1e-6)
        // Compared: from each one's start.
        val compared = RunsOnOneClock(listOf(a, b), together = false)
        assertEquals(0.0, compared.start, 0.0)
        assertEquals(100.0, compared.end, 0.0)
        assertEquals(500.0 - 600.0, compared.ahead(compared.clock(0.5))!!, 1e-6)
    }

    @Test
    fun sideBySideRows() {
        val r1 = RunSummary("a", 0.0, 3520.0, 17.9, paddleUps = 3)
        val r2 = RunSummary("b", 0.0, 3672.0, 18.2, paddleUps = 5)
        val rows = RunsSideBySide.rows(listOf(r1, r2))
        assertEquals(listOf("Time", "Distance", "Paddle ups"), rows.map { it.label })
        assertEquals(0, rows[0].winner(listOf(r1, r2)))
        assertNull(rows[1].winner(listOf(r1, r2)))
        assertEquals(0, rows[2].winner(listOf(r1, r2)))
    }

    @Test
    fun comparedGear() {
        val r1 = RunSummary("a", 0.0, 3520.0, 17.9, gear = mapOf("foil" to "Orca 685", "board" to "Gator 95"))
        val r2 = RunSummary("b", 0.0, 3672.0, 18.2, foil = "Orca 685", board = "Kalama 105", tail = "S 185")
        val rows = ComparedGear.rows(listOf(r1, r2))
        assertEquals(listOf("board", "foil"), rows[0].map { it.kind })
        assertEquals(listOf("board", "foil", "tail"), rows[1].map { it.kind })
        assertEquals(listOf(false, true, false), rows[1].map { it.same })
        assertEquals("Tail", rows[1][2].label)
        assertEquals(listOf(false, false), ComparedGear.rows(listOf(r1))[0].map { it.same })
    }
}
