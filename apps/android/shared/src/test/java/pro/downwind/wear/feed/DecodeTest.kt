package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Duration

// The same sample feed files the Apple Watch package tests against
// (apps/apple/DwpFeed/Tests/DwpFeedTests/Fixtures), so both apps read one shape.
class DecodeTest {
    private fun fixture(name: String): SpotFeed =
        FeedClient.decode(javaClass.classLoader!!.getResource("$name.json")!!.readText())

    @Test
    fun kihei() {
        val f = fixture("kihei")
        assertEquals(Spot.KIHEI, f.spot)
        assertEquals("kihei", f.lead?.site)
        assertEquals(WindClass.MAGIC, f.lead?.windClass)
        assertEquals(2, f.stations.size)
        assertNull(f.stations[1].gust) // Wailea sends no gust at times
        assertEquals(1.5, f.tide?.enough)
        assertEquals(4, f.tide?.next?.size)
        assertEquals(3, f.forecast?.days?.size)
        assertEquals(true, f.water?.motion?.carries)
        assertEquals("choppy", f.water?.read?.sea)
        assertEquals(7, f.rating?.score)
    }

    @Test
    fun surfAlertLine() {
        val a = FeedClient.json.decodeFromString(
            SurfAlert.serializer(),
            """{"event": "High Surf Advisory", "warning": false, "shores": ["north facing shores"], "ends": "2026-12-03T18:00:00-10:00"}""",
        )
        val morning = FeedTime.instant("2026-12-03T08:00:00-10:00")!!
        assertEquals("⚠ High Surf Advisory · north facing shores · until 18:00", a.line(morning))
        val dayBefore = FeedTime.instant("2026-12-02T19:00:00-10:00")!!
        assertEquals("⚠ High Surf Advisory · north facing shores · until 12-03 18:00", a.line(dayBefore))
        val f = SpotFeed(Spot.MALIKO, "Maliko", "2026-12-03T08:00:00-10:00", emptyList(), alerts = listOf(a))
        assertEquals(1, f.alerts(morning).size)
        assertEquals(0, f.alerts(FeedTime.instant("2026-12-03T19:00:00-10:00")!!).size)
    }

    @Test
    fun maliko() {
        val f = fixture("maliko")
        assertEquals("hookipa", f.lead?.site)
        assertEquals(listOf("pauwela", "waimea"), f.buoys?.map { it.site })
        assertEquals(true, f.buoys?.first()?.offline)
        assertEquals(3, f.buoys?.last()?.swells?.size)
        assertNull(f.tide?.enough)
        assertNull(f.buoys?.last()?.kj) // an older feed: no kJ, no trend
        assertNull(f.buoys?.last()?.swellTrend)
    }

    /** maliko.json's swell part from watch_feed.swell_forecast on the 2026-12-23 model run. */
    @Test
    fun swellForecast() {
        val s = FeedClient.json.decodeFromString(SwellForecast.serializer(),
            javaClass.classLoader!!.getResource("swell.json")!!.readText())
        assertEquals(9.0, s.big)
        assertEquals(7, s.days.size)
        assertEquals(8, s.hours.size)
        assertEquals("Big NNW swell · Mon 15 ft @ 18 s", s.headsUp?.short)
        assertEquals("15 ft @ 18 s", s.headsUp?.peak?.line)
        assertNotNull(s.headsUp(FeedTime.instant("2026-12-24T08:00:00-10:00")!!))
        assertNull(s.headsUp(FeedTime.instant("2026-12-30T08:00:00-10:00")!!))
    }

    /** buoys.json from live-wind's run on real buoy CSVs, 2026-12-17 (three buoys of nine kept). */
    @Test
    fun buoys() {
        val f = FeedClient.decodeBuoys(javaClass.classLoader!!.getResource("buoys.json")!!.readText())
        assertEquals(listOf("pauwela", "waimea", "nw_hawaii"), f.buoys.map { it.site })
        val now = FeedTime.instant("2026-12-17T12:00:00-10:00")!!
        assertEquals(true, f.buoys[0].isOffline(now))
        val w = f.buoy("waimea")!!
        assertEquals(false, w.isOffline(now))
        assertEquals(8.9, w.heightFt)
        assertEquals(2172, w.kj)
        assertEquals(3364, w.kjThen)
        assertEquals(SwellTrend.DOWN, w.swellTrend)
        assertEquals("off Oʻahu's North Shore", w.where)
        assertEquals(21.671, w.lat)
        assertEquals(-158.118, w.lon)
        assertEquals(2, w.otherSwells.size)
        assertEquals(1709, w.otherSwells.first().kj)
        assertEquals(2172, w.kjHistory?.last()?.kj)
        val bins = w.spectrum!!.parsed
        assertEquals(true, bins.isNotEmpty())
        assertEquals(true, bins.all { it.freq in Spectrum.FREQ_LO..Spectrum.FREQ_HI })
        assertNull(f.buoys[2].period) // no period in nw_hawaii's report
        assertNull(f.buoys[2].kj)
        // nw_hawaii's forecast (the global model, 2027-01-02): no "big", no heads-up.
        assertNull(w.forecast)
        val fc = f.buoys[2].forecast!!
        assertEquals("at the buoy", fc.where)
        assertNull(fc.big)
        assertNull(fc.headsUp)
        assertEquals(7, fc.days.size)
        assertEquals(9.6, fc.days.first().hs, 0.0)
    }

    @Test
    fun summary() {
        val s = FeedClient.decodeSummary(javaClass.classLoader!!.getResource("summary.json")!!.readText())
        assertEquals("kihei", s.best)
        assertEquals(Spot.MALIKO, s.pick?.spot)
        assertEquals(81, s.pick?.peakDir)
        assertEquals(Spot.KIHEI, s.pick?.others?.first()?.spot)
        assertEquals(true, s.pick?.isToday(FeedTime.instant("2026-12-01T15:00:00-10:00")!!))
        assertEquals(false, s.pick?.isToday(FeedTime.instant("2026-12-02T06:00:00-10:00")!!))
    }

    @Test
    fun daylight() {
        val at = { s: String -> FeedTime.instant(s)!! }
        assertEquals(true, Daylight.on(at("2026-12-01T05:30:00-10:00")))
        assertEquals(false, Daylight.on(at("2026-12-01T19:31:00-10:00")))
        assertEquals(at("2026-12-02T05:30:00-10:00"), Daylight.nextStart(at("2026-12-01T20:00:00-10:00")))
        assertEquals(at("2026-12-01T05:30:00-10:00"), Daylight.nextStart(at("2026-12-01T03:00:00-10:00")))
        assertEquals(Duration.ofMinutes(15), Daylight.wait(at("2026-12-01T12:00:00-10:00"), Duration.ofMinutes(15)))
    }

    @Test
    fun tideHeight() {
        val t = fixture("kihei").tide!!
        val prev = FeedTime.instant(t.prev!!.ts)!!
        val next = FeedTime.instant(t.next[0].ts)!!
        assertEquals(t.prev!!.ft, t.height(prev)!!.ft, 0.01)
        assertEquals(t.next[0].ft, t.height(next)!!.ft, 0.01)
        val mid = prev.plus(Duration.between(prev, next).dividedBy(2))
        assertEquals((t.prev!!.ft + t.next[0].ft) / 2, t.height(mid)!!.ft, 0.01)
        assertEquals(3, t.upcoming(next).size)
    }

    @Test
    fun timesAndCompass() {
        assertEquals("14:05", FeedTime.clock("2026-11-30T14:05:00-10:00"))
        assertEquals("N", Compass.name(352))
        assertEquals("ENE", Compass.name(78))
        assertEquals("↓", Compass.downwindArrow(0))
        assertEquals("←", Compass.downwindArrow(90))
        val now = FeedTime.instant("2026-11-30T10:00:00-10:00")!!
        assertEquals(Freshness.LIVE, Freshness.of("2026-11-30T09:50:00-10:00", now))
        assertEquals(Freshness.STALE, Freshness.of("2026-11-30T09:30:00-10:00", now))
        assertEquals(Freshness.GONE, Freshness.of("2026-11-30T08:30:00-10:00", now))
        assertEquals("1 h 5 min ago", Freshness.ago("2026-11-30T08:55:00-10:00", now))
        assertNotNull(FeedTime.instant("2026-11-30T10:00:00-10:00"))
    }
}
