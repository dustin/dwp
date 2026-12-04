package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/WhosOutTests.swift.
class WhosOutTest {
    private val kaa = Beach("Ka'a", "Maui North Shore", 20.89891, -156.44946)
    private val kanaha = Beach("Kanaha", "Maui North Shore", 20.90152, -156.44048)
    private val harbor = Beach("Kahului Harbor", "Maui North Shore", 20.89897, -156.47459)
    private val beaches = listOf(kaa, kanaha, harbor)

    @Test
    fun beachesShipWithTheApp() {
        val all = Beach.decode(javaClass.classLoader!!.getResource("beaches.json")!!.readText())
        assertTrue(all.any { it.name == "Maliko" })
    }

    @Test
    fun places() {
        // Just off Ka'a heading west (downwind on the north shore).
        val p = Beach.describe(20.9005, -156.4500, 270.0, true, beaches)
        assertEquals("passing Ka'a", p.first)
        assertEquals("Kahului Harbor", p.second)
        assertEquals("at Ka'a", Beach.describe(20.9005, -156.4500, null, false, beaches).first)
        assertEquals("off Ka'a", Beach.describe(20.92, -156.46, null, true, beaches).first)
    }

    @Test
    fun boardMergesPollsAndDropsRidersGone() {
        val first = """
        {"now": 1000, "riders": [
          {"rider": "walter", "session": "S1", "spot": "maliko", "started": 400, "last": 990, "ended": null,
           "points": [[970, 20.9005, -156.4480, null, 140], [980, 20.9005, -156.4490, 7.0, 150],
                      [990, 20.9005, -156.4500, 7.2, 152]]},
          {"rider": "dustin", "session": "S2", "spot": null, "started": 500, "last": 995, "ended": null,
           "points": [[995, 20.95, -156.40, 3.0, null]]}]}
        """
        var b = OutBoard().take(recJson.decodeFromString(LiveFeed.serializer(), first))
        assertEquals(995.0, b.after, 0.0)
        val rows = b.rows(20.91 to -156.44, 1000.0, "dustin", beaches)
        assertEquals(listOf("walter"), rows.map { it.rider })
        val w = rows[0]
        assertEquals("passing Ka'a", w.place)
        assertEquals("Kahului Harbor", w.toward)
        assertEquals(152, w.hr)
        assertEquals(10.0, w.age, 0.0)
        assertEquals(9, w.minutesOut)
        assertEquals(225.0, w.bearing!!, 25.0) // south-west of here
        assertEquals(1500.0, w.meters!!, 300.0)

        val second = """
        {"now": 1010, "riders": [
          {"rider": "walter", "session": "S1", "started": 400, "last": 1000, "ended": 1009,
           "points": [[1000, 20.9005, -156.4510, 6.0, 150]]}]}
        """
        b = b.take(recJson.decodeFromString(LiveFeed.serializer(), second))
        assertEquals(1, b.riders.size)
        assertEquals(4, b.riders[0].recent.size)
        assertTrue(b.rows(null, 1010.0, null, beaches)[0].ended)
    }

    @Test
    fun replaysAreMarkedAndListedLast() {
        val feed = """
        {"now": 1000, "riders": [
          {"rider": "dustin", "session": "R1", "started": 900, "last": 990, "ended": null,
           "replay": {"of": "S0", "started": 500}, "points": [[990, 20.9, -156.45, 5.0, null]]},
          {"rider": "walter", "session": "S1", "started": 900, "last": 990, "ended": null,
           "points": [[990, 20.95, -156.5, 5.0, null]]}]}
        """
        val b = OutBoard().take(recJson.decodeFromString(LiveFeed.serializer(), feed))
        val rows = b.rows(20.9 to -156.45, 1000.0, null, emptyList())
        assertEquals(listOf("walter", "dustin"), rows.map { it.rider }) // dustin is nearer, but a replay
        assertEquals(null, rows[0].replayOf)
        assertEquals(500.0, rows[1].replayOf!!, 0.0)
        assertTrue(rows[1].faded)
        // The same rider live and replayed at once: two rows, distinct ids (list keys).
        val both = OutBoard().take(recJson.decodeFromString(LiveFeed.serializer(), feed.replace("\"walter\"", "\"dustin\""))).rows(null, 1000.0, null, emptyList())
        assertEquals(2, both.map { it.id }.toSet().size)
        assertEquals("Replay of 1970-01-01 00:08", rows[1].replay(java.time.ZoneOffset.UTC))
    }

    @Test
    fun distanceText() {
        assertEquals("640" to "m", Geo.distance(642.0))
        assertEquals("1.8" to "km", Geo.distance(1834.0))
        assertEquals(0.0, Geo.bearing(20.0, -156.0, 21.0, -156.0), 0.01)
    }
}
