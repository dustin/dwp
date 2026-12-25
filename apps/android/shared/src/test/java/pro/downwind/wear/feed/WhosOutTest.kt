package pro.downwind.wear.feed

import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        // From West Maui, Molokai across the Pailolo after West Maui's own (no routes needed).
        val names = Beach.destinations(21.0237 to -156.6511, all, routes = null).map { it.name }
        assertEquals(listOf("Honolua", "DT Fleming"), names.take(2))
        assertTrue("Kaunakakai" in names)
    }

    @Test
    fun places() {
        // Just off Ka'a heading west (downwind on the north shore).
        val p = Beach.describe(20.9005, -156.4500, 270.0, true, beaches)
        assertEquals("passing Ka'a", p.first)
        assertEquals("Kahului Harbor", p.second)
        assertEquals("at Ka'a", Beach.describe(20.9005, -156.4500, null, false, beaches).first)
        assertEquals("2.6 km NNW of Ka'a", Beach.describe(20.92, -156.46, null, true, beaches).first)
        assertEquals("Landed at Ka'a", Beach.finished(20.9005, -156.4500, false, beaches))
        assertEquals("Last seen 2.6 km NNW of Ka'a", Beach.finished(20.92, -156.46, true, beaches))
        assertEquals("Ended 2.6 km NNW of Ka'a", Beach.finished(20.92, -156.46, false, beaches))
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
    fun finishedRunsAndEta() {
        val feed = """
        {"now": 5000, "riders": [
          {"rider": "walter", "session": "S1", "started": 400, "last": 1000, "ended": null, "state": "quiet",
           "points": [[1000, 20.92, -156.46, 0, null]]},
          {"rider": "jeff", "session": "S2", "started": 4000, "last": 4990, "ended": null, "state": "live",
           "foil": "Orca 685", "destination": {"name": "Kanaha", "lat": 20.90152, "lon": -156.44048},
           "eta": {"km": 3.2, "kmh": 7.7, "minutes": 25},
           "points": [[4990, 20.93, -156.47, 2, null]]}]}
        """
        val rows = OutBoard().take(recJson.decodeFromString(LiveFeed.serializer(), feed)).rows(null, 5000.0, null, beaches)
        assertEquals(listOf("jeff", "walter"), rows.map { it.rider })
        assertEquals("→ Kanaha · 3.2 km · 25 min", rows[0].heading)
        assertEquals("Orca 685", rows[0].foil)
        assertTrue(rows[1].ended)
        assertEquals("Last seen 2.6 km NNW of Ka'a", rows[1].place)
        assertEquals(null, rows[1].heading)
        assertEquals("NNE", Geo.compass(22.5))
    }

    @Test
    fun gearAndDestinationInTheBatch() {
        val h = RunHeader(started = 1000.0, foil = "ART 999", app = "wear/1", destination = Destination("Kanaha", 20.9, -156.44))
        val body = liveJson.encodeToString(LiveBody.serializer(), Live.body("K", h, emptyList(), ended = false))
        assertTrue(body.contains("\"foil\":\"ART 999\""))
        assertTrue(body.contains("\"board\":null"))
        assertTrue(body.contains("\"destination\":{\"name\":\"Kanaha\""))
        val none = liveJson.encodeToString(LiveBody.serializer(), Live.body("K", h.copy(destination = null), emptyList(), ended = false))
        assertTrue(none.contains("\"destination\":null")) // taken back: cleared on the server
    }

    @Test
    fun routeInTheBatch() {
        val h = RunHeader(started = 1000.0, app = "wear/1", destination = Destination("Kaunakakai", 21.08, -157.03, route = "pailolo"))
        val off = RouteNow("Pailolo Channel", Guidance(Guidance.State.OFF, Guidance.Side.LEFT, 230.44, -1.2, 0.3, 90.0))
        fun sent(h: RunHeader, r: RouteNow?) = liveJson.encodeToString(LiveBody.serializer(), Live.body("K", h, emptyList(), ended = false, route = r))
        assertTrue(sent(h, off).contains("\"route\":{\"id\":\"pailolo\",\"name\":\"Pailolo Channel\",\"state\":\"off\",\"side\":\"left\",\"edge_m\":230.4}"))
        assertTrue(sent(h.copy(destination = null), off).contains("\"route\":null")) // none picked: cleared
        // no guidance yet: left out (the destination has a route of its own)
        assertFalse(kotlinx.serialization.json.Json.parseToJsonElement(sent(h, null)).jsonObject.containsKey("route"))
    }

    @Test
    fun distanceText() {
        assertEquals("640" to "m", Geo.distance(642.0))
        assertEquals("1.8" to "km", Geo.distance(1834.0))
        assertEquals(0.0, Geo.bearing(20.0, -156.0, 21.0, -156.0), 0.01)
    }

    @Test
    fun downwindPick() {
        // Heading west along the shore east of Kanaha: Kanaha is the one ahead.
        val fixes = (0..60).map { Fix(t = it.toDouble(), lat = 20.905, lon = -156.415 - it * 1e-4) }
        val c = Beach.course(fixes)!!
        assertEquals(270.0, c, 2.0)
        assertEquals("Kanaha", Beach.downwind(20.905 to -156.421, c, beaches)?.name)
        assertEquals("Ka'a", Beach.downwind(20.9 to -156.444, c, beaches)?.name)
        assertEquals(null, Beach.course(fixes.take(3)))
        assertEquals(250.0, Beach.toward(null, 70))
        assertEquals("Kanaha", Beach.startOf(Fix(t = 0.0, lat = 20.905, lon = -156.43), listOf(kaa, kanaha)))
        assertEquals(null, Beach.startOf(fixes[0], listOf(kaa, kanaha)))
    }

    @Test
    fun escortsKeptApart() {
        val json = """
        {"now": 1000, "riders": [], "escorts": [{"name": "swift-honu", "session": "E1", "icon": "🚤",
          "label": null, "for": ["dustin"], "last": 990, "points": [[980, 20.9, -156.45, 2.0], [990, 20.901, -156.45, 2.0]]}]}
        """
        val feed = recJson.decodeFromString(LiveFeed.serializer(), json)
        val b = OutBoard().take(feed)
        assertEquals(0, b.riders.size)
        assertEquals(listOf(990.0), b.escorts.map { it.at.t })
        assertEquals(990.0, b.after, 0.0)
        val row = b.escortRows(20.9 to -156.45, 1000.0).first()
        assertEquals("Escort · swift-honu", row.escort.title)
        assertEquals("with Dustin", row.escort.with)
        assertEquals("🚤", row.escort.icon)
        assertEquals(10.0, row.age, 0.0)
        // Nothing new for it in the next poll: kept where it was.
        val b2 = b.take(LiveFeed(1010.0, emptyList(), listOf(feed.escorts!![0].copy(points = emptyList()))))
        assertEquals(listOf(990.0), b2.escorts.map { it.at.t })
        val t = LiveTrails().take(feed, full = true)
        assertEquals(2, t.escortsShown.first().points.size)
        assertTrue(t.take(LiveFeed(1010.0, emptyList(), emptyList()), full = false).escortsShown.isEmpty())
    }

    @Test
    fun speedSeriesAveragesAndDropsJumps() {
        val t = LiveTrails.Trail(
            "walter", "S",
            points = listOf(
                OutRider.Pt(100.0, 20.9, -156.4, 4.0, null),
                OutRider.Pt(105.0, 20.9, -156.4, 6.0, null),
                OutRider.Pt(111.0, 20.9, -156.4, 8.0, null),
                OutRider.Pt(115.0, 20.9, -156.4, 90.0, null),
            ),
        )
        assertEquals(listOf(100.0 to 5.0, 110.0 to 8.0), t.speedSeries(10.0))
    }

    @Test
    fun latestMessageKept() {
        val json = """
        {"now": 1000, "riders": [{"rider": "jeff", "session": "S1", "started": 400, "points": [[990, 20.9, -156.45, 7.2, 152]],
          "message": {"id": "m1", "t": 980, "text": "Going to be a while", "urgent": false}}]}
        """
        val t = LiveTrails().take(recJson.decodeFromString(LiveFeed.serializer(), json), full = true)
        assertEquals("Going to be a while", t.shown.first().message?.text)
    }
}
