package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Same cases as DwpFeedTests/CamsWindTidesTests.swift.
class CamsWindTidesTest {
    @Test
    fun camDayJoinsReadingsAndPictures() {
        val motion = "ts,dx,dy,left,right,pairs,seconds,whitecaps,skipped\n2026-12-22 08:00:00-10,-2.5,0,0.7,0.3,90,12,3,\n2026-12-22 18:50:18-10,,,,,,,,dark\n"
        val images = "ts,kind,key,bytes\n2026-12-22 08:00:00-10,flow,cams/site=wailea/day=2026-12-22/a-flow.jpg,1\n2026-12-22 08:00:00-10,frame,cams/site=wailea/day=2026-12-22/a-frame.jpg,1\n2026-12-22 09:00:00-10,kihei,cams/site=wailea_pano/day=2026-12-22/b-kihei.jpg,1\n"
        val shots = CamShot.day(motion, images)
        assertEquals(3, shots.size)
        assertEquals(-2.5, shots[0].dx!!, 0.0)
        assertEquals(0.7, shots[0].share!!, 0.0)
        assertEquals(3, shots[0].whitecaps)
        assertEquals("https://d2qwe1xndvncw9.cloudfront.net/cams/site=wailea/day=2026-12-22/a-flow.jpg", shots[0].images["flow"])
        assertEquals(listOf("kihei"), shots[1].images.keys.sorted())
        assertEquals("dark", shots[2].skipped)
        assertNull(shots[2].dx)
        assertEquals(2, CamShot.day("", images).size)
    }

    @Test
    fun windQualityClasses() {
        val q = WindQuality.fromJson("""{"classes": {"good": {"color": "#3ca951"}}, "stations": {"kihei": {"floor": 12, "ranges": [{"from": 328, "to": 347, "class": "magic"}, {"from": 348, "to": 12, "class": "good"}]}}}""")!!
        assertEquals(12.0, q.stations["kihei"]!!.floor!!, 0.0)
        assertEquals("magic", q.cls("kihei", 340.0))
        assertEquals("good", q.cls("kihei", 5.0))
        assertEquals("good", q.cls("kihei", 360.0))
        assertEquals("nogo", q.cls("kihei", 90.0))
        assertNull(q.cls("wailea", 90.0))
        assertEquals("#3ca951", q.colors["good"])
    }

    @Test
    fun windWindows() {
        val now = 1_797_000_000.0
        val w6 = WindHistory.window(WindHistory.Span.SIX_HOURS, now)
        assertEquals(6 * 3600.0, w6.to - w6.from, 0.0)
        val w3 = WindHistory.window(WindHistory.Span.THREE_DAYS, now)
        assertEquals(3, w3.days.size)
        assertEquals(StationWind.day(now), w3.days.last())
        assertEquals(listOf(StationWind.day(now)), WindHistory.window(WindHistory.Span.TODAY, now).days)
    }

    @Test
    fun noaaTurns() {
        val turns = TideTurn.noaa("""{"predictions": [{"t": "2026-12-22 03:12", "v": "1.234", "type": "H"}, {"t": "2026-12-22 09:40", "v": "-0.1", "type": "L"}]}""")
        assertEquals(2, turns.size)
        assertTrue(turns[0].high)
        assertEquals(-0.1, turns[1].ft, 0.0)
        assertEquals(6 * 3600.0 + 28 * 60, turns[1].t - turns[0].t, 0.0)
        assertTrue(TideTurn.noaa("{}").isEmpty())
    }
}
