package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// The site's published files (fixtures shared with the Apple package).
// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RunListTests.swift.
class RunListTest {
    private fun fixture(name: String) = javaClass.classLoader!!.getResource(name)!!.readText()

    @Test
    fun runsCsv() {
        val runs = RunList.fromCsv(fixture("site-runs.csv"))
        assertEquals(2, runs.size)
        val r = runs[0] // newest first
        assertEquals("919757cb-899e-49de-afa8-300280171ef9", r.id)
        assertEquals("Maliko", r.startBeach)
        assertEquals(18.1, r.distanceKm, 0.1)
        assertTrue(r.downwind)
        assertTrue(r.hasTrack)
        assertEquals(28.25, r.bestKmKmh!!, 0.01)
        assertEquals("Kalama Barracuda 7'10\"", runs[1].board)
        assertNull(runs[1].paddleUps)
        assertEquals(listOf("December 2026", "July 2024"), RunList.byMonth(runs).map { it.first })
    }

    @Test
    fun track() {
        val points = Track.fromCsv(fixture("site-track.csv"))
        assertEquals(5, points.size)
        assertFalse(points[0].synthetic)
        assertEquals(87.0, points[0].hr!!, 0.0)
        assertEquals(points[2].t, Track.at(points[2].t + 0.5, points)!!.t, 0.0)
        assertEquals(points[0].t, Track.at(0.0, points)!!.t, 0.0)
        assertEquals(20.9364916, points[0].landLat!!, 0.0)
        assertNotNull(Track.furthestFromLand(points))
    }

    @Test
    fun runJson() {
        val d = RunDetail.fromJson(fixture("site-run.json"))
        assertNotNull(d)
        d!!
        assertEquals(1, d.v)
        assertTrue(d.show.foilDownwind)
        assertEquals(5, d.zones!!.seconds.size)
        assertEquals(19, d.splits.size)
        assertEquals("Paddle out", d.segments.first().label)
        assertEquals("out", d.segments.first().paddle)
        assertEquals(228.0, d.segments.first().landAvg!!, 0.0)
        assertEquals(28.25, d.fastestKm!!.kmh, 0.01)
        assertEquals("🚀", d.callouts.first().icon)
        val trim = d.trim!!
        assertTrue(trim.auto && trim.trimmed)
        assertEquals(3.0, trim.seconds, 0.0)
        assertEquals(3, trim.head.points.size)
        assertTrue(trim.tail.points.isEmpty())
    }

    @Test
    fun togetherAndBuoy() {
        val t = Together.fromCsv("id,other_rider,other_id,overlap_sec\na,walter,x,10\na,jeff,y,30\n")
        assertEquals(listOf("jeff", "walter"), t["a"]!!.map { it.rider })
        val b = RunBuoys.fromCsv("dwid,freq,primary_ts,primary_period,primary_direction,primary_height\n" +
            "a,0.03,2026-07-30 13:56:00-10,7.0,60.0,1.5\na,0.04,2026-07-30 13:56:00-10,7.0,60.0,1.5\nb,0.03,,,,\n")
        assertEquals(1.5, b["a"]!!.heightFt, 0.0)
        assertNull(b["b"])
    }

    /** A straight line drops to its ends; a turn keeps its corner. */
    @Test
    fun simplifyKeepsTurns() {
        val m = 1 / 111_320.0
        val line = (0 until 100).map { TrackPoint(it.toDouble(), it * m, 0.0) }
        assertEquals(2, Track.simplify(line).size)
        val corner = line + (1 until 100).map { TrackPoint(100.0 + it, 99 * m, it * m) }
        assertEquals(listOf(0.0, 99.0, 199.0), Track.simplify(corner).map { it.t })
    }
}
