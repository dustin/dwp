package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Test

class CoursesTest {
    private fun run(id: String, start: Double, from: String, to: String, course: Double?) =
        RunList.fromCsv("id,ts,start_beach,end_beach,course_sec\n$id,$start,$from,$to,${course ?: ""}\n")[0]

    @Test
    fun coursesAndBests() {
        val runs = listOf(
            run("a", 100.0, "Maliko", "Kahului Harbor", 2700.0),
            run("b", 200.0, "Maliko", "Kahului Harbor", 2900.0),
            run("c", 300.0, "Maliko", "Kahului Harbor", 2400.0),
            run("d", 400.0, "Ulua", "Sugar Beach", 1500.0),
            run("e", 500.0, "Maliko", "Kanaha", null),
        )
        val cs = Courses.from(runs)
        assertEquals(listOf("Maliko → Kahului Harbor", "Ulua → Sugar Beach"), cs.map { it.name })
        assertEquals(listOf("c", "a", "b"), cs[0].runs.map { it.id })
        assertEquals(2400.0, cs[0].best, 0.0)
        assertEquals(2700.0, cs[0].median, 0.0)
        assertEquals(setOf("a", "c", "d"), Courses.bests(runs))
    }

    @Test
    fun graphAxisAndTrend() {
        val c = Courses.from(listOf(2092.0, 2674.0, 9000.0).mapIndexed { i, s -> run("r$i", i.toDouble(), "Maliko", "Kahului Harbor", s) })[0]
        assertEquals(Course.Axis(1800.0, 3600.0, 600.0), c.axis)
        assertEquals(0, c.rollingMedian.size)
        val t = Courses.from((1..10).map { run("t$it", it.toDouble(), "A", "B", it * 100.0) })[0]
        assertEquals(listOf("t8", "t9", "t10"), t.rollingMedian.map { it.first.id })
        assertEquals(listOf(450.0, 500.0, 550.0), t.rollingMedian.map { it.second })
        assertEquals(60.0, t.axis.step, 0.0)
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
