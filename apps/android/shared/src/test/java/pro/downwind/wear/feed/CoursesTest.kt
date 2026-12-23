package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Test

class CoursesTest {
    // summary.json as publish makes it (see RiderHomeTest).
    private fun fixture(name: String) = javaClass.classLoader!!.getResource(name)!!.readText()
    private val summary = RiderSummary.fromJson(fixture("rider-summary.json"))
    private val runs = RunList.fromCsv(fixture("rider-runs.csv"))

    @Test
    fun coursesAndBests() {
        val cs = Courses.from(summary, runs)
        assertEquals(listOf("A → B", "Maliko → Kahului Harbor", "Ulua → Sugar Beach"), cs.map { it.name })
        assertEquals(listOf("m3", "m1", "m2"), cs[1].runs.map { it.id })
        assertEquals(2400.0, cs[1].best, 0.0)
        assertEquals(2700.0, cs[1].median, 0.0)
        assertEquals(setOf("t1", "m1", "m3", "u1"), summary.courseBests)
        // A course whose runs aren't in runs.csv (yet) isn't shown.
        assertEquals(listOf("A → B"), Courses.from(summary, runs.filter { it.id.startsWith("t") }).map { it.name })
    }

    @Test
    fun graphAxisAndTrend() {
        val cs = Courses.from(summary, runs)
        assertEquals(Course.Axis(2400.0, 3000.0, 600.0), cs[1].axis)
        assertEquals(0, cs[1].rollingMedian.size)
        val t = cs[0]
        assertEquals(listOf("t8", "t9", "t10"), t.rollingMedian.map { it.first.id })
        assertEquals(listOf(450.0, 500.0, 550.0), t.rollingMedian.map { it.second })
        assertEquals(Course.Axis(60.0, 1080.0, 60.0), t.axis)
    }

    @Test
    fun courseStartAndLines() {
        val r = RunList.fromCsv("id,ts,start_beach,end_beach,course_sec,course_start\nx,1,Maliko,Kahului Harbor,2400,2026-12-15 13:40:00-10\n")[0]
        assertEquals(1797378000.0, r.courseStart!!, 0.0)
        val json = """
        {"type":"FeatureCollection","features":[
          {"type":"Feature","properties":{"beach":"Maliko","kind":"start","name":"start: Maliko"},"geometry":{"type":"LineString","coordinates":[[-156.3,20.9],[-156.31,20.91]]}},
          {"type":"Feature","properties":{"beach":"Kahului Harbor","kind":"finish"},"geometry":{"type":"LineString","coordinates":[[-156.47,20.89],[-156.48,20.9]]}},
          {"type":"Feature","properties":{"beach":"Kahului Harbor","kind":"start"},"geometry":{"type":"LineString","coordinates":[[-156.47,20.89],[-156.48,20.9]]}}]}
        """
        val lines = BeachLines.fromJson(json)
        assertEquals(3, lines.size)
        assertEquals(listOf("start", "finish"), BeachLines.forRun(lines, r).map { it.kind })
    }
}
