package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

// Same runs and numbers as apps/apple/DwpFeed/Tests/DwpFeedTests/RiderHomeTests.swift.
class RiderHomeTest {
    // Hawaii times: 2026-12-15 13:00 and 16:00, 2025-12-31 23:30 (2026 in UTC), and a non-downwind on 2026-12-14.
    private val runs = RunList.fromCsv(
        "id,ts,distance_km,duration_sec,distance_on_foil,duration_on_foil,downwind\n" +
            "a,1797375600,18,3600,15000,3000,true\n" +
            "b,1797386400,6,1800,5000,1500,true\n" +
            "c,1767259800,10,3600,,,true\n" +
            "d,1797278400,5,1200,,,false\n",
    )

    @Test
    fun totals() {
        val y = RiderHome.totals(runs, 2026)
        assertEquals(2, y.runs)
        assertEquals(24.0, y.km, 1e-9)
        assertEquals(1.5, y.hours, 1e-9)
        assertEquals(20.0, y.foilKm, 1e-9)
        assertEquals(1.25, y.foilHours, 1e-9)
        assertEquals(1, y.days)
        val all = RiderHome.totals(runs)
        assertEquals(3, all.runs)
        assertEquals(34.0, all.km, 1e-9)
        assertEquals(2, all.days)
        assertEquals(listOf(2026, 2025), RiderHome.years(runs))
        assertEquals(24.0, RiderHome.monthKm(runs, 2026)[11], 1e-9)
        assertEquals(10.0, RiderHome.monthKm(runs, 2025)[11], 1e-9)
        assertEquals(listOf("a", "b"), RiderHome.runsOn(runs, "2026-12-15").map { it.id })
    }

    @Test
    fun calendar() {
        val days = RiderHome.days(runs)
        assertEquals(HomeDay(2, 24.0), days["2026-12-15"])
        assertNull(days["2026-12-14"])
        // Tuesday 12-15 through Monday 12-21: two weeks, Sunday first.
        val w = RiderHome.weeks(LocalDate.of(2026, 12, 15), LocalDate.of(2026, 12, 21), days)
        assertEquals(2, w.size)
        assertNull(w[0][0])
        assertEquals("2026-12-15", w[0][2]?.day)
        assertEquals(3, w[0][2]?.level)
        assertEquals(0, w[0][3]?.level)
        assertEquals("2026-12-21", w[1][1]?.day)
        assertNull(w[1][2])
        assertEquals(listOf(27, 27), RiderHome.halves(2026, days).map { it.size })
    }

    @Test
    fun achievements() {
        val json = """
            {"v":1,"rider":"r","achievements":[
             {"run_id":"a","ts":"2026-12-15T23:00:00.000Z","records":[
              {"category":"run_dist","label":"Longest run","group":null,"value":24.1,"display":"24.10 km","matched":false,"event":false,"note":null,
               "prev":{"value":22.8,"display":"22.80 km","run_id":"x","ts":"2026-11-01T23:00:00.000Z"},"beaten_by":null},
              {"category":"course","label":"Fastest course","group":"Maliko → Kahului Harbor","value":2292,"display":"38:12","matched":true,"event":false,"note":null,
               "prev":{"value":2292,"display":"38:12","run_id":"y","ts":"2026-11-02T23:00:00.000Z"},"beaten_by":{"run_id":"z","ts":"2026-12-16T23:00:00.000Z"}}]},
             {"run_id":"c","ts":"2026-01-01T09:30:00.000Z","records":[
              {"category":"odo","label":"Odometer","group":null,"value":1000,"display":"","matched":false,"event":true,"note":"1,000 km","prev":null,"beaten_by":null}]}]}
        """.trimIndent()
        val a = Achievements.fromJson(json)
        assertEquals(listOf("a", "c"), a.map { it.runId })
        assertEquals("was 22.80 km", a[0].records[0].was)
        assertTrue(a[0].records[0].holds)
        assertEquals("Fastest course (Maliko → Kahului Harbor)", a[0].records[1].title)
        assertEquals("matched", a[0].records[1].was)
        assertFalse(a[0].records[1].holds)
        assertNull(a[1].records[0].was)
        assertEquals("1,000 km", a[1].records[0].value)
        assertEquals(emptyList<AchievementRun>(), Achievements.fromJson("nope"))
    }
}
