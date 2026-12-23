package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DownwindReplayTest {
    @Test
    fun runsFromTheReplayFile() {
        val csv = "run,rider,start,t,dx,dy\n1,dustin,1719880361,0,-15646131,2077915\n1,,,6,-8,0\n1,,,9,-4,2\n" +
            "2,walter,1719880400,0,-15646000,2077900\n3,walter,1719880500,0,-15646000,2077900\n3,,,20,100,0\n"
        val runs = DownwindReplay.runs(csv)
        assertEquals(listOf(1, 3), runs.map { it.id })
        assertEquals("dustin", runs[0].rider)
        assertEquals(-156.46139, runs[0].lon[1], 1e-9)
        assertEquals(20.77917, runs[0].lat[2], 1e-9)
        assertEquals(9.0, runs[0].duration, 0.0)
        val p = runs[1].at(10.0)!!
        assertEquals(-156.46 + 0.0005, p.lon, 1e-9)
        assertNull(runs[1].at(20.0))
        assertEquals(14.5, DownwindReplay.median(runs), 0.0)
        assertEquals(listOf("dustin", "walter"), DownwindReplay.riders(runs))
        assertEquals(0, DownwindReplay.speedStep(0.0))
        assertEquals(7, DownwindReplay.speedStep(10.0))
    }

    @Test
    fun heatCellsFromTheHeatmapFile() {
        val cells = TrailHeatmap.cells("i,j,runs\n117760,553200,1\n117761,553200,100\n117762,553201,10\n")
        assertEquals(3, cells.size)
        assertEquals(117760 * 0.0002 - 180, cells[0].lon, 1e-9)
        assertEquals(553200 * 0.0002 - 90, cells[0].lat, 1e-9)
        assertEquals(listOf(2, 15, 8), cells.map { it.level })
        assertEquals("heatmap/region=maui-north-shore/data.csv", TrailHeatmap.path(Spot.MALIKO))
        assertEquals(1.0, TrailHeatmap.alpha(15), 0.0)
        val (r, _, b) = TrailHeatmap.rgb(15)
        assertTrue(r > b)
    }
}
