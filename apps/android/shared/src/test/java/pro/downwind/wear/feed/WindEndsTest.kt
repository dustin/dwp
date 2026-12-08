package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WindEndsTest {
    private fun ends(spot: Spot, start: Pair<Double, Double>?, dest: Pair<Double, Double>? = null) =
        WindEnds.of(spot, start, dest)!!.let { it.first.site to it.second.site }

    private val ohukai = 20.744 to -156.455
    private val kalama = 20.722 to -156.449
    private val wailea = 20.682 to -156.443
    private val sugarBeach = 20.786 to -156.468
    private val maliko = 20.94 to -156.34
    private val kanaha = 20.90 to -156.44

    @Test
    fun kiheiNormalAndReverse() {
        assertEquals("kihei" to "wailea", ends(Spot.KIHEI, ohukai))
        assertEquals("kihei" to "wailea", ends(Spot.KIHEI, null))
        assertEquals("wailea" to "kihei", ends(Spot.KIHEI, wailea))
        // From Kalama (nearer Wailea) to Wailea is still a normal run, by the destination.
        assertEquals("kihei" to "wailea", ends(Spot.KIHEI, kalama, wailea))
        assertEquals("wailea" to "kihei", ends(Spot.KIHEI, kalama, sugarBeach))
    }

    @Test
    fun maliko() {
        assertEquals("hookipa" to "kanaha", ends(Spot.MALIKO, maliko, kanaha))
        assertEquals("kanaha" to "hookipa", ends(Spot.MALIKO, kanaha))
    }

    @Test
    fun readingsComeFromTheFeedBySite() {
        val feed = SpotFeed(
            spot = Spot.KIHEI, label = "Kīhei", updated = "2026-12-08T10:00:00-10:00",
            stations = listOf(Station("kihei", "Kīhei", "2026-12-08T10:00:00-10:00", avg = 18.4, dir = 345)),
        )
        val now = FeedTime.instant("2026-12-08T10:05:00-10:00")!!.epochSecond.toDouble()
        val (top, end) = WindEnds.winds(Spot.KIHEI, feed, ohukai, wailea, now)
        assertEquals(WindAt("Kīhei", 18.4, 345, 300.0), top)
        assertEquals(WindAt("Wailea", null, null, null), end)
        assertEquals(FieldShown("18", "kn", arrow = 165.0, label = "KĪHEI"), Slot(Field.WIND_TOP).shown(RunNow(now, now, windTop = top, windEnd = end)))
        assertEquals(FieldShown("--", "kn", dim = true, label = "WAILEA"), Slot(Field.WIND_END).shown(RunNow(now, now, windTop = top, windEnd = end)))
        assertNull(WindEnds.winds(null, feed, null, null, now).first)
    }
}
