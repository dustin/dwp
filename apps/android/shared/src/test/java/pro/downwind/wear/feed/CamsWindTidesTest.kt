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
    fun windForecastAhead() {
        val now = 1_797_027_000.0  // 2026-12-11 12:10 HST
        fun h(ts: String, c: WindClass) = ForecastHour(ts, 20.0, 10, c)
        val fc = Forecast(sunrise = "2026-12-11T06:58:00-10:00", sunset = "2026-12-11T17:50:00-10:00", typicalError = 2.7,
            hours = listOf(h("2026-12-11T12:00:00-10:00", WindClass.GOOD), h("2026-12-11T13:00:00-10:00", WindClass.HARD)),
            days = listOf(ForecastDay("2026-12-12", "2026-12-12T06:59:00-10:00", "2026-12-12T17:51:00-10:00",
                listOf(h("2026-12-12T07:00:00-10:00", WindClass.GOOD), h("2026-12-12T08:00:00-10:00", WindClass.MAGIC)))))
        val sunset = FeedTime.instant(fc.sunset)!!.epochSecond.toDouble()
        assertEquals(now + 6 * 3600, WindHistory.ahead(WindHistory.Span.SIX_HOURS, now, sunset), 0.0)
        assertEquals(1_797_049_200.0, WindHistory.ahead(WindHistory.Span.TODAY, now, sunset), 0.0)
        assertEquals(now, WindHistory.ahead(WindHistory.Span.TODAY, now, now - 7200), 0.0)
        assertEquals(1_797_328_800.0, WindHistory.ahead(WindHistory.Span.THREE_DAYS, now, sunset), 0.0)
        val all = WindHistory.forecastPoints(fc, now, 1_797_328_800.0)
        assertEquals(4, all.size)
        assertEquals(listOf(2, 2), WindHistory.segments(all).map { it.size })
        assertEquals(2, WindHistory.forecastPoints(fc, now, 1_797_049_200.0).size)
        assertTrue(WindHistory.forecastPoints(null, now, now + 3600).isEmpty())
        val arrows = WindHistory.arrows(emptyList(), all, now - 3600, now + 3 * 3600, now, 1)
        assertEquals(4, arrows.size)
        assertNull(arrows[0])
        assertEquals(WindHistory.Arrow(1_797_030_000.0, 10.0, WindClass.HARD, true), arrows[1])
        assertNull(arrows[2])
    }

    @Test
    fun windTicks() {
        val now = 1_797_027_000.0  // 2026-12-11 12:10 HST
        assertEquals(listOf("09", "12", "15", "18"), WindHistory.ticks(now - 6 * 3600, now + 6 * 3600).map { it.second })
        val days = WindHistory.ticks(1_796_810_400.0, 1_797_328_800.0)
        assertEquals(listOf("Thu", "Fri", "Sat", "Sun", "Mon", "Tue"), days.map { it.second })
        assertEquals(1_796_896_800.0, days[0].first, 0.0)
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

    @Test fun windAge() {
        assertEquals("8 min", WindHistory.age(8 * 60 + 59.0))
        assertEquals("1 h 21 min", WindHistory.age(81 * 60.0))
        assertEquals("3 h", WindHistory.age(3 * 3600.0))
        assertEquals("0 min", WindHistory.age(-5.0))
        assertEquals("09:26", WindHistory.clock(1_798_572_360.0))
    }
}
