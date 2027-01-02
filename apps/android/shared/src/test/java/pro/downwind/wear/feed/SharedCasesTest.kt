package pro.downwind.wear.feed

import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * testcases/ at the top of the repo (dwp #151, a test resources dir in
 * build.gradle.kts): the cases db/run-stats.sql, the web and DwpFeed run
 * too, so the copies of each rule can't drift apart.
 */
class SharedCasesTest {
    private fun testcase(name: String) =
        Json.parseToJsonElement(javaClass.classLoader!!.getResource(name)!!.readText()).jsonObject

    @Test
    fun units() {
        val doc = testcase("units.json")
        val rule = doc["rule"]!!.jsonObject
        fun strings(e: JsonElement) = e.jsonObject.mapValues { it.value.jsonPrimitive.content }
        fun doubles(e: JsonElement) = e.jsonObject.mapValues { it.value.jsonPrimitive.double }
        assertEquals(Units.CHOICES, rule["choices"]!!.jsonObject.mapValues { it.value.jsonArray.map { v -> v.jsonPrimitive.content } })
        assertEquals(Units.DEFAULTS, strings(rule["defaults"]!!))
        assertEquals(Units.WIND_PER_KN, doubles(rule["wind_per_kn"]!!))
        assertEquals(Units.SPEED_PER_KMH, doubles(rule["speed_per_kmh"]!!))
        assertEquals(Units.DISTANCE_UNIT_M, doubles(rule["distance_unit_m"]!!))
        assertEquals(Units.HEIGHT_PER_FT, doubles(rule["height_per_ft"]!!))
        assertEquals(Units.LABELS, rule["labels"]!!.jsonObject.mapValues { strings(it.value) })
        val cases = doc["cases"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val u = Units.from(strings(c["prefs"]!!))
            val input = c["input"]!!.jsonArray.map { (it as? JsonPrimitive)?.doubleOrNull }
            val got = when (val fn = c["fn"]!!.jsonPrimitive.content) {
                "wind" -> u.wind(input[0]!!, input[1]!!, input[2])
                "windValue" -> u.windValue(input[0]!!)
                "speed" -> u.speed(input[0]!!)
                "distance" -> u.distance(input[0]!!)
                "distanceRough" -> u.distanceRough(input[0]!!)
                "pace" -> u.pace(input[0]!!)
                "temperature" -> u.temperature(input[0]!!)
                "height" -> u.height(input[0]!!)
                "clock" -> u.clock(input[0]!!)
                "date" -> u.date(input[0]!!)
                else -> error("$name: no $fn")
            }
            assertEquals(name, c["expect"]!!.jsonPrimitive.content, got)
        }
    }

    @Test
    fun foilIslands() {
        val doc = testcase("foil-islands.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(FoilIslands.FOILING, rule["foil_kmh"]!!.jsonPrimitive.double / 3.6, 1e-9)
        assertEquals(FoilIslands.BRIDGE, rule["bridge_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(FoilIslands.PADDLE_UP, rule["paddle_up_s"]!!.jsonPrimitive.double, 0.0)
        val cases = doc["cases"]!!.jsonArray
        assertTrue(cases.isNotEmpty())
        for (c in cases.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val expect = c["expect"]!!.jsonObject
            val f = FoilIslands()
            for (p in c["points"]!!.jsonArray.map { it.jsonArray.map { v -> v.jsonPrimitive.double } }) {
                f.add(p[0], p[1] / 3.6, p[2])
            }
            assertEquals(name, expect["foil_m"]!!.jsonPrimitive.double, f.meters, 1e-6)
            assertEquals(name, expect["paddle_ups"]!!.jsonPrimitive.int, f.paddleUps)
        }
    }

    @Test
    fun windAt() {
        val doc = testcase("wind-at.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(StationWind.MAX_GAP, rule["max_gap_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(StationWind.HELD_EXACT, rule["held_exact_s"]!!.jsonPrimitive.double, 0.0)
        fun num(e: JsonElement?): Double? = (e as? JsonPrimitive)?.doubleOrNull
        val wind = doc["readings"]!!.jsonArray.map { r ->
            val a = r.jsonArray
            WindReading(num(a[0])!!, num(a[1]), num(a[2]), num(a[3]), num(a[4]))
        }
        for (c in doc["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val got = StationWind.at(num(c["t"])!!, wind)
            val e = c["expect"] as? JsonObject
            if (e == null) {
                assertNull(name, got)
                continue
            }
            assertNotNull(name, got)
            for ((k, v) in listOf("wavg" to got!!.wavg, "wgust" to got.wgust, "wlull" to got.wlull, "wdir" to got.wdir)) {
                val x = num(e[k])
                if (x == null) assertNull("$name: $k", v) else assertEquals("$name: $k", x, v!!, 1e-6)
            }
            assertEquals(name, e["approx"]!!.jsonPrimitive.boolean, got.approx)
        }
    }

    @Test
    fun beachLand() {
        val doc = testcase("beach-land.json")
        assertEquals(BeachLand.SHORE, doc["rule"]!!.jsonObject["shore_m"]!!.jsonPrimitive.double, 0.0)
        val data = doc["data"]!!.jsonObject
        val land = BeachLand(data["v"]!!.jsonPrimitive.int, data["beaches"]!!.jsonArray.map { b ->
            val o = b.jsonObject
            BeachLand.Beach(o["name"]!!.jsonPrimitive.content,
                o["box"]!!.jsonArray.map { it.jsonPrimitive.double }, o["edges"]!!.jsonArray.map { it.jsonPrimitive.double })
        })
        for (c in doc["cases"]!!.jsonArray.map { it.jsonObject }) {
            val e = c["expect"]!!.jsonArray
            val beach = (e[1] as? JsonPrimitive)?.contentOrNull ?: ""
            val want = when (e[0].jsonPrimitive.content) {
                "land" -> BeachLand.Place.Land(beach)
                "water" -> BeachLand.Place.Water(beach)
                "shore" -> BeachLand.Place.Shore(beach)
                else -> BeachLand.Place.Away
            }
            assertEquals(c["name"]!!.jsonPrimitive.content, want,
                land.place(c["lat"]!!.jsonPrimitive.double, c["lon"]!!.jsonPrimitive.double))
        }
    }

    @Test
    fun landDistance() {
        val doc = testcase("land-distance.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(Land.KX, rule["kx_m_per_deg"]!!.jsonPrimitive.double, 0.0)
        assertEquals(Land.KY, rule["ky_m_per_deg"]!!.jsonPrimitive.double, 0.0)
        val tol = rule["tolerance_m"]!!.jsonPrimitive.double
        val land = Land(doc["rings"]!!.jsonArray.map { r -> r.jsonArray.map { p -> p.jsonArray.map { it.jsonPrimitive.double } } })
        val cases = doc["cases"]!!.jsonArray.map { it.jsonObject }
        assert(cases.isNotEmpty())
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val e = c["expect"]!!.jsonObject
            val got = land.nearest(c["lat"]!!.jsonPrimitive.double, c["lon"]!!.jsonPrimitive.double)!!
            assertEquals(name, e["meters"]!!.jsonPrimitive.double, got.meters, tol)
            val b = e["bearing"]!!.jsonPrimitive.doubleOrNull
            if (b == null) assertNull(name, got.bearing) else assertEquals(name, b, got.bearing!!, 0.1)
        }
    }

    @Test
    fun runFilters() {
        val doc = testcase("run-filters.json")
        val runs = RunList.fromCsv(doc["runs_csv"]!!.jsonPrimitive.content)
        fun filter(c: JsonObject) = RunFilter(
            c["query"]?.jsonPrimitive?.content ?: "",
            (c["picks"] as? JsonObject ?: JsonObject(emptyMap())).entries
                .associate { (k, v) -> RunFacet.valueOf(k.uppercase()) to v.jsonPrimitive.content },
        )
        for (c in doc["cases"]!!.jsonArray.map { it.jsonObject }) {
            assertEquals(c["name"]!!.jsonPrimitive.content, c["ids"]!!.jsonArray.map { it.jsonPrimitive.content },
                filter(c).apply(runs).map { it.id })
        }
        for (c in doc["options"]!!.jsonArray.map { it.jsonObject }) {
            val got = filter(c).options(RunFacet.valueOf(c["facet"]!!.jsonPrimitive.content.uppercase()), runs)
            val want = c["expect"]!!.jsonArray.map { val p = it.jsonArray; "${p[0].jsonPrimitive.content}=${p[1].jsonPrimitive.int}" }
            assertEquals(c["name"]!!.jsonPrimitive.content, want, got.map { "${it.value}=${it.count}" })
        }
    }

    @Test
    fun destinationOverride() {
        val doc = testcase("destination-override.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(DestinationOverrides.WINDOW, rule["window_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(DestinationOverrides.MIN_SPAN, rule["min_span_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(DestinationOverrides.CLOSING, rule["closing_ms"]!!.jsonPrimitive.double, 0.0)
        assertEquals(DestinationOverrides.KEEP, rule["keep_s"]!!.jsonPrimitive.double, 0.0)
        val now = doc["now"]!!.jsonPrimitive.double
        val cases = doc["cases"]!!.jsonArray
        assertTrue(cases.isNotEmpty())
        val json = Json { ignoreUnknownKeys = true }
        fun dest(e: JsonElement?) = e?.takeIf { it !is JsonNull }?.let { json.decodeFromJsonElement(Destination.serializer(), it) }
        fun eta(e: JsonElement?) = e?.takeIf { it !is JsonNull }?.let { json.decodeFromJsonElement(LiveFeed.Eta.serializer(), it) }
        for (c in cases.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val s = c["session"]!!.jsonObject
            val rider = s["rider"]!!.jsonPrimitive.content
            val t = LiveTrails.Trail(
                rider, s["session"]!!.jsonPrimitive.content,
                state = s["state"]!!.jsonPrimitive.content,
                ridersDestination = dest(s["destination"]), ridersEta = eta(s["eta"]),
                points = c["points"]!!.jsonArray.map { p ->
                    val v = p.jsonArray.map { it.jsonPrimitive.double }
                    OutRider.Pt(v[0], v[1], v[2])
                },
            )
            val overrides = json.decodeFromJsonElement(
                MapSerializer(String.serializer(), DestinationOverride.serializer()), c["overrides"]!!,
            )
            val got = LiveTrails(riders = mapOf(rider to t)).applyPicks(overrides, now).riders[rider]!!
            val expect = c["expect"]!!.jsonObject
            assertEquals(name, dest(expect["destination"]), got.destination)
            assertEquals(name, expect["overridden"]!!.jsonPrimitive.boolean, got.picked)
            assertEquals(name, eta(expect["eta"]), got.eta)
            // The watch's Who's out rows show the same (#136, from its recent points).
            val board = OutBoard(riders = listOf(OutRider(rider, t.session, recent = t.points, state = t.state, destination = t.ridersDestination, eta = t.ridersEta)))
            val row = board.rows(null, now, null, emptyList(), overrides).first()
            assertEquals(name, got.picked, row.picked)
            assertEquals(name, if (row.ended) null else LiveFeed.Eta.text(got.destination, got.eta), row.heading)
        }
    }

    @Test
    fun tideCurve() {
        val doc = testcase("tide-curve.json")
        val spots = doc["spots"]!!.jsonArray.map { it.jsonObject }
        assertEquals(TideSpot.all.map { it.name }, spots.map { it["name"]!!.jsonPrimitive.content })
        spots.zip(TideSpot.all).forEach { (s, mine) ->
            assertEquals(mine.region, s["region"]!!.jsonPrimitive.content)
            assertEquals(mine.station, s["station"]!!.jsonPrimitive.content)
            assertEquals(mine.enough, s["enough"]!!.jsonPrimitive.doubleOrNull)
        }
        val stations = doc["stations"]!!.jsonObject
        assertEquals(TideSpot.stations.keys, stations.keys)
        stations.forEach { (k, v) ->
            assertEquals(TideSpot.stations[k]!!.first, v.jsonObject["id"]!!.jsonPrimitive.content)
            assertEquals(TideSpot.stations[k]!!.second, v.jsonObject["name"]!!.jsonPrimitive.content)
        }
        val turns = doc["extremes"]!!.jsonArray.map { e ->
            val a = e.jsonArray
            TideTurn(a[0].jsonPrimitive.double, a[1].jsonPrimitive.double, a[2].jsonPrimitive.boolean)
        }
        for (h in doc["heights"]!!.jsonArray.map { it.jsonArray }) {
            val t = h[0].jsonPrimitive.double
            val want = h[1].jsonPrimitive.doubleOrNull
            val got = TideCurve.height(turns, t)
            if (want == null) assertNull("height at $t", got) else assertEquals("height at $t", want, got!!, 1e-3)
        }
        val span = doc["span"]!!.jsonArray.map { it.jsonPrimitive.double }
        for (l in doc["levels"]!!.jsonArray.map { it.jsonObject }) {
            val level = l["level"]!!.jsonPrimitive.double
            val xs = TideCurve.crossings(turns, level)
            val want = l["crossings"]!!.jsonArray.map { it.jsonArray }
            assertEquals("crossings of $level", want.size, xs.size)
            xs.zip(want).forEach { (x, w) ->
                assertEquals(w[0].jsonPrimitive.double, x.first, 1e-3)
                assertEquals(w[1].jsonPrimitive.boolean, x.second)
            }
            val spans = TideCurve.enoughSpans(turns, level, span[0], span[1])
            val wantSpans = l["spans"]!!.jsonArray.map { it.jsonArray }
            assertEquals("spans over $level", wantSpans.size, spans.size)
            spans.zip(wantSpans).forEach { (s, w) ->
                assertEquals(w[0].jsonPrimitive.double, s.first, 1e-3)
                assertEquals(w[1].jsonPrimitive.double, s.second, 1e-3)
            }
        }
    }
    @Test
    fun routeGuide() {
        val doc = testcase("route-guide.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(RouteGuide.DEFAULT_WARN, rule["warn_m"]!!.jsonPrimitive.double, 0.0)
        assertEquals(RouteGuide.DEFAULT_PICKUP, rule["pickup_m"]!!.jsonPrimitive.double, 0.0)
        assertEquals(RouteGuide.HEADING_DEG, rule["heading_deg"]!!.jsonPrimitive.double, 0.0)
        val route = runJson.decodeFromJsonElement(Routes.Route.serializer(), doc["route"]!!)
        val cases = doc["guide"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val e = c["expect"]!!.jsonObject
            val g = RouteGuide.guide(route, c["lat"]!!.jsonPrimitive.double, c["lon"]!!.jsonPrimitive.double)
            assertNotNull(name, g)
            assertEquals(name, e["state"]!!.jsonPrimitive.content, g!!.state.id)
            assertEquals(name, e["side"]!!.jsonPrimitive.content, g.side.id)
            assertEquals(name, e["edge_m"]!!.jsonPrimitive.double, g.edgeMeters, 1.0)
            assertEquals(name, e["pos"]!!.jsonPrimitive.double, g.pos, 0.01)
            assertEquals(name, e["along"]!!.jsonPrimitive.double, g.along, 0.01)
            var d = (g.back - e["back"]!!.jsonPrimitive.double) % 360
            if (d > 180) d -= 360
            if (d < -180) d += 360
            assertTrue(name, kotlin.math.abs(d) < 1)
        }
        for (c in doc["picks_up"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val course = c["course"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.double
            assertEquals(name, c["expect"]!!.jsonPrimitive.boolean,
                RouteGuide.picksUp(route, c["lat"]!!.jsonPrimitive.double, c["lon"]!!.jsonPrimitive.double, course))
        }
    }

    @Test
    fun escortHints() {
        val doc = testcase("escort-hints.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(HintTracker.SHOWN, rule["shown_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(HintTracker.SCREEN, rule["screen_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(HintTracker.ARRIVED, rule["arrived_m"]!!.jsonPrimitive.double, 0.0)
        assertEquals(HintTracker.HAZARD_NEAR, rule["hazard_near_m"]!!.jsonPrimitive.double, 0.0)
        assertEquals(rule["kinds"]!!.jsonArray.map { it.jsonPrimitive.content }, EscortHint.Kind.entries.map { it.id })
        val escorts = doc["escorts"]!!.jsonArray.map { runJson.decodeFromJsonElement(Escort.serializer(), it) }
        for (c in doc["for_me"]!!.jsonArray.map { it.jsonObject }) {
            val me = c["me"]!!.jsonPrimitive.content
            assertEquals(me, c["expect"]!!.jsonArray.map { it.jsonPrimitive.content }, HintTracker.forMe(escorts, me).map { it.id })
        }
        val tr = doc["tracker"]!!.jsonObject
        val me = tr["me"]!!.jsonPrimitive.content
        val tracker = HintTracker()
        tr["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val take = step["take"]?.jsonPrimitive?.double
            val dismiss = step["dismiss"]?.jsonPrimitive?.content
            when {
                take != null -> assertEquals("step $i", step["expect_new"]?.jsonPrimitive?.contentOrNull,
                    tracker.take(escorts, me, take)?.id)
                dismiss != null -> tracker.dismiss(dismiss)
                else -> {
                    val n = tracker.now(step["t"]!!.jsonPrimitive.double, step["lat"]!!.jsonPrimitive.double, step["lon"]!!.jsonPrimitive.double)
                    val e = step["expect"]?.takeIf { it !is JsonNull }?.jsonObject
                    if (e == null) {
                        assertNull("step $i", n)
                    } else {
                        assertNotNull("step $i", n)
                        assertEquals("step $i", e["id"]!!.jsonPrimitive.content, n!!.hint.id)
                        assertEquals("step $i", e["full"]!!.jsonPrimitive.boolean, n.full)
                        assertEquals("step $i", e["meters"]!!.jsonPrimitive.double, n.meters!!, 5.0)
                    }
                }
            }
        }
        assertEquals(HintTracker.AGAIN, rule["again_s"]!!.jsonPrimitive.double, 0.0)
        assertEquals(HintTracker.NAG, rule["nag_s"]!!.jsonPrimitive.double, 0.0)
        // messages (#171): what to cue, and acknowledgements
        val ta = doc["tracker_ack"]!!.jsonObject
        val ame = ta["me"]!!.jsonPrimitive.content
        val acking = HintTracker()
        ta["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val take = step["take"]?.jsonPrimitive?.double
            val dismiss = step["dismiss"]?.jsonPrimitive?.content
            when {
                take != null -> assertEquals("ack step $i", step["expect_new"]?.jsonPrimitive?.contentOrNull,
                    acking.take(escorts, ame, take)?.id)
                dismiss != null -> {
                    acking.dismiss(dismiss)
                    assertEquals("ack step $i", step["expect_acks"]!!.jsonArray.map { it.jsonPrimitive.content }, acking.acks)
                }
                else -> {
                    val n = acking.due(step["due"]!!.jsonPrimitive.double, step["lat"]!!.jsonPrimitive.double, step["lon"]!!.jsonPrimitive.double)
                    val e = step["expect"]?.takeIf { it !is JsonNull }?.jsonObject
                    if (e == null) {
                        assertNull("ack step $i", n)
                    } else {
                        assertEquals("ack step $i", e["id"]!!.jsonPrimitive.content, n?.hint?.id)
                        assertEquals("ack step $i", e["reminder"]!!.jsonPrimitive.boolean, n?.reminder)
                    }
                }
            }
        }
        // repeats, and what goes back to the escort
        assertEquals(EscortHint.REPEAT_WINDOW, rule["repeat_window_s"]!!.jsonPrimitive.double, 0.0)
        val tp = doc["tracker_repeat"]!!.jsonObject
        val rme = tp["me"]!!.jsonPrimitive.content
        val all = tp["hints"]!!.jsonArray.map { it.jsonObject }
        val rep = HintTracker()
        fun ids(x: kotlinx.serialization.json.JsonElement?) = x?.jsonArray?.map { it.jsonPrimitive.content }
        tp["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val take = step["take"]?.jsonPrimitive?.double
            val dismiss = step["dismiss"]?.jsonPrimitive?.content
            val told = ids(step["told"])
            when {
                take != null -> {
                    val want = ids(step["hints"])!!
                    val e = kotlinx.serialization.json.JsonObject(tp["escort"]!!.jsonObject +
                        ("hints" to kotlinx.serialization.json.JsonArray(all.filter { it["id"]!!.jsonPrimitive.content in want })))
                    val es = listOf(runJson.decodeFromJsonElement(Escort.serializer(), e))
                    assertEquals("repeat step $i", step["expect_new"]?.jsonPrimitive?.contentOrNull, rep.take(es, rme, take)?.id)
                }
                dismiss != null -> rep.dismiss(dismiss)
                told != null -> rep.told(told)
                else -> {
                    val n = rep.now(step["t"]!!.jsonPrimitive.double, step["lat"]!!.jsonPrimitive.double, step["lon"]!!.jsonPrimitive.double)
                    assertEquals("repeat step $i", step["expect"]?.jsonPrimitive?.contentOrNull, n?.hint?.id)
                }
            }
            ids(step["expect_acks"])?.let { assertEquals("repeat step $i acks", it, rep.acks) }
            ids(step["expect_got"])?.let { assertEquals("repeat step $i got", it, rep.got) }
        }
        // places on the guidance page (Dustin 2026-12-24)
        fun r(k: String) = rule[k]!!.jsonPrimitive.double
        assertEquals(r("look_ahead_m"), HintTracker.LOOK_AHEAD, 0.0)
        assertEquals(r("clearance_m"), HintTracker.CLEARANCE, 0.0)
        assertEquals(r("inside_m"), HintTracker.INSIDE, 0.0)
        assertEquals(r("straight_deg"), HintTracker.STRAIGHT, 0.0)
        assertEquals(r("turn_deg"), HintTracker.TURN_DEG, 0.0)
        assertEquals(r("turn_hold_deg"), HintTracker.TURN_HOLD, 0.0)
        assertEquals(r("go_again_s"), HintTracker.GO_AGAIN, 0.0)
        assertEquals(r("ahead_again_s"), HintTracker.AHEAD_AGAIN, 0.0)
        assertEquals(r("inside_again_s"), HintTracker.INSIDE_AGAIN, 0.0)
        assertEquals(r("quiet_s"), HintTracker.QUIET, 0.0)
        assertEquals(r("end_shows_s"), HintTracker.END_SHOWS, 0.0)
        assertEquals(r("max_accuracy_m"), RouteTracker.MAX_ACCURACY, 0.0)
        assertEquals(r("stale_s"), HintTracker.STALE, 0.0)
        doc["position_age"]!!.jsonArray.forEach { c ->
            val a = c.jsonArray[0].jsonPrimitive.double
            assertEquals("position age $a", c.jsonArray[1].jsonPrimitive.contentOrNull, HintTracker.old(a, false))
            assertEquals("position age $a", c.jsonArray[2].jsonPrimitive.contentOrNull, HintTracker.old(a, true))
        }
        val pg = doc["place_guide"]!!.jsonObject
        val pes = listOf(runJson.decodeFromJsonElement(Escort.serializer(), pg["escort"]!!))
        val places = HintTracker()
        pg["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val take = step["take"]?.jsonPrimitive?.double
            val dismiss = step["dismiss"]?.jsonPrimitive?.content
            val guide = step["guide"]?.jsonPrimitive?.double
            when {
                take != null -> assertEquals("place step $i", step["expect_new"]?.jsonPrimitive?.contentOrNull,
                    places.take(pes, pg["me"]!!.jsonPrimitive.content, take)?.id)
                dismiss != null -> places.dismiss(dismiss)
                guide != null -> {
                    val g = places.guide(guide, step["lat"]!!.jsonPrimitive.double, step["lon"]!!.jsonPrimitive.double,
                        step["course"]?.jsonPrimitive?.doubleOrNull, step["accuracy"]?.jsonPrimitive?.doubleOrNull)
                    val e = step["expect"] as? kotlinx.serialization.json.JsonObject
                    if (e == null) assertNull("place step $i", g) else {
                        assertNotNull("place step $i", g)
                        assertEquals("place step $i", e["id"]!!.jsonPrimitive.content, g!!.hint.id)
                        assertEquals("place step $i", e["state"]!!.jsonPrimitive.content, g.state.id)
                        assertEquals("place step $i", e["steer"]?.jsonPrimitive?.contentOrNull, g.steer?.id)
                        assertEquals("place step $i", e["headline"]!!.jsonPrimitive.content, g.headline)
                    }
                    val s = step["say"] as? kotlinx.serialization.json.JsonObject
                    val said = places.say
                    if (s == null) assertNull("place step $i say", said) else {
                        assertNotNull("place step $i say", said)
                        assertEquals("place step $i say", s["id"]!!.jsonPrimitive.content, said!!.hint.id)
                        assertEquals("place step $i say", s["cue"]!!.jsonPrimitive.content, said.cue?.id)
                        assertEquals("place step $i say", s["spoken"]!!.jsonPrimitive.content, said.spoken)
                    }
                }
                else -> {
                    val n = places.now(step["t"]!!.jsonPrimitive.double, step["lat"]!!.jsonPrimitive.double, step["lon"]!!.jsonPrimitive.double,
                        step["accuracy"]?.jsonPrimitive?.doubleOrNull)
                    val e = step["expect"]!!.jsonObject
                    assertEquals("place step $i", e["id"]!!.jsonPrimitive.content, n?.hint?.id)
                    assertEquals("place step $i", e["full"]!!.jsonPrimitive.boolean, n?.full)
                    assertEquals("place step $i", e["meters"]!!.jsonPrimitive.double, n!!.meters!!, 5.0)
                }
            }
        }
        doc["receipts"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, c ->
            val h = runJson.decodeFromJsonElement(EscortHint.serializer(), c["hint"]!!)
            val want = c["expect"]!!.jsonArray.map { r ->
                val a = r.jsonArray
                HintReceipt(a[0].jsonPrimitive.content, HintReceipt.State.entries.first { it.id == a[1].jsonPrimitive.content },
                    a[2].jsonPrimitive.doubleOrNull)
            }
            assertEquals("receipts $i", want, h.receipts(ids(c["targets"])!!, c["through"]!!.jsonPrimitive.boolean))
        }
    }

    @Test
    fun gearStats() {
        val doc = testcase("gear-stats.json")
        val runs = RunList.fromCsv(doc["runs_csv"]!!.jsonPrimitive.content)
        fun num(e: JsonElement?): Double? = (e as? JsonPrimitive)?.doubleOrNull
        fun same(got: Double?, want: JsonElement?, what: String) {
            val w = num(want)
            if (w == null) assertNull(what, got) else assertEquals(what, w, got ?: Double.NaN, 1e-6)
        }
        for (c in doc["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val ids = c["ids"]!!.jsonArray.map { it.jsonPrimitive.content }
            val e = c["expect"]!!.jsonObject
            val s = gearStatsOf(runs.filter { it.id in ids })
            assertEquals(name, e["sessions"]!!.jsonPrimitive.int, s.sessions)
            assertEquals(name, e["paddle_ups"]!!.jsonPrimitive.int, s.paddleUps)
            same(s.time, e["time"], "$name: time")
            same(s.dist, e["dist"], "$name: dist")
            same(s.pctOnFoil, e["pct_on_foil"], "$name: pct_on_foil")
            same(s.foilTime, e["foil_time"], "$name: foil_time")
            same(s.foilDist, e["foil_dist"], "$name: foil_dist")
            same(s.foilSpeed, e["foil_speed"], "$name: foil_speed")
            same(s.avgHr, e["avg_hr"], "$name: avg_hr")
            same(s.first, e["first"], "$name: first")
            same(s.last, e["last"], "$name: last")
            for ((k, v) in e["bests"]!!.jsonObject) {
                val got = s.bests[k]
                val w = v as? kotlinx.serialization.json.JsonArray
                if (w == null) {
                    assertNull("$name: $k", got)
                } else {
                    assertEquals("$name: $k", w[1].jsonPrimitive.content, got?.runId)
                    same(got?.value, w[0], "$name: $k")
                }
            }
        }
    }

    @Test
    fun speechQueue() {
        val doc = testcase("speech-queue.json")
        assertEquals(SpeechQueue.FRESH, doc["rule"]!!.jsonObject["fresh_s"]!!.jsonPrimitive.double, 0.0)
        val q = SpeechQueue()
        doc["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val words = step["add"]?.jsonPrimitive?.content
            val started = if (words != null) {
                val p = SpeechQueue.Priority.entries.first { it.id == step["priority"]!!.jsonPrimitive.content }
                q.add(words, p, step["t"]!!.jsonPrimitive.double)
            } else {
                q.finished(step["finished"]!!.jsonPrimitive.double)
            }
            assertEquals("speech step $i", step["start"]?.jsonPrimitive?.contentOrNull, started?.words)
        }
    }
    @Test
    fun editRows() {
        for (c in testcase("edit-rows.json")["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val rows = c["rows"]!!.jsonArray.map { it.jsonObject }.map { r ->
                val run = r["run"]?.jsonPrimitive?.contentOrNull
                val field = r["field"]!!.jsonPrimitive.content
                EditRow(Edit(EditSubject.implied(run, field), run, field, r["from"] ?: JsonNull, r["to"] ?: JsonNull,
                             r["made"]!!.jsonPrimitive.double, r["id"]!!.jsonPrimitive.content),
                        r["state"]!!.jsonPrimitive.content, r["current"], r["why"]?.jsonPrimitive?.contentOrNull, true)
            }
            val got = EditRow.marked(rows)
            for ((row, e) in got.zip(c["expect"]!!.jsonArray.map { it.jsonObject })) {
                assertEquals(name, e["outcome"]!!.jsonPrimitive.content, row.outcome)
                assertEquals(name, e["again"]!!.jsonPrimitive.boolean, row.again != null)
            }
        }
    }

    @Test
    fun pinEdits() {
        val doc = testcase("pin-edits.json")
        assertEquals(doc["rule"]!!.jsonObject["note_max"]!!.jsonPrimitive.int, PinEdits.NOTE_MAX)
        val json = Json { ignoreUnknownKeys = true }
        val track = doc["track"]!!.jsonArray.map { p -> p.jsonArray.map { it.jsonPrimitive.double }.let { PinPoint(it[0], it[1], it[2]) } }
        val pins = doc["pins"]!!.jsonArray.map { json.decodeFromJsonElement(RunPin.serializer(), it) }
        val run = "00000000-0000-0000-0000-000000000001"
        for (c in doc["make"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val change = c["change"]!!.jsonObject
            val id = c["pin"]!!.jsonPrimitive.content
            val pin = pins.firstOrNull { it.id == id }
            val edit = when {
                pin != null && "description" in change -> PinEdits.description(run, pin, change["description"]!!.jsonPrimitive.contentOrNull)
                pin != null && "icon" in change -> PinEdits.icon(run, pin, change["icon"]!!.jsonPrimitive.contentOrNull)
                pin != null && "note" in change -> PinEdits.note(run, pin, change["note"]!!.jsonPrimitive.contentOrNull)
                pin != null && "t" in change -> PinEdits.move(run, pin, change["t"]!!.jsonPrimitive.double, track)
                pin != null && "deleted" in change -> PinEdits.delete(run, pin, change["deleted"]!!.jsonPrimitive.boolean)
                else -> PinEdits.add(run, change["lat"]!!.jsonPrimitive.double, change["lon"]!!.jsonPrimitive.double,
                    change["note"]?.jsonPrimitive?.contentOrNull, track, id)
            }
            val want = c["edit"]!!.jsonObject
            assertEquals(name, want["field"]!!.jsonPrimitive.content, edit.field)
            assertEquals(name, norm(want["from"]!!), norm(edit.from!!))
            assertEquals(name, norm(want["to"]!!), norm(edit.to))
        }
        for (c in doc["shown"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val edits = c["edits"]!!.jsonArray.map { it.jsonObject["field"]!!.jsonPrimitive.content to it.jsonObject["to"]!! }
            val got = PinEdits.apply(pins, edits, track)
            val want = c["expect"]!!.jsonArray.map { it.jsonObject }
            assertEquals(name, want.map { it["id"]!!.jsonPrimitive.content }, got.map { it.id })
            for ((g, w) in got.zip(want)) {
                assertEquals(name, w["tsi"]!!.jsonPrimitive.double, g.t, 1e-9)
                assertEquals(name, w["lat"]!!.jsonPrimitive.double, g.lat, 1e-9)
                assertEquals(name, w["lon"]!!.jsonPrimitive.double, g.lon, 1e-9)
                assertEquals(name, w["note"]!!.jsonPrimitive.contentOrNull, g.note)
                if ("icon" in w) assertEquals(name, w["icon"]!!.jsonPrimitive.contentOrNull, g.icon)
                if ("description" in w) assertEquals(name, w["description"]!!.jsonPrimitive.contentOrNull, g.description)
            }
        }
        val rule = doc["rule"]!!.jsonObject
        assertEquals(rule["default_icon"]!!.jsonPrimitive.content, PinEdits.DEFAULT_ICON)
        assertEquals(rule["description_max"]!!.jsonPrimitive.int, PinEdits.DESCRIPTION_MAX)
        assertEquals(rule["icon_max_code_points"]!!.jsonPrimitive.int, PinEdits.ICON_MAX)
        for (c in doc["icons"]!!.jsonArray.map { it.jsonObject }) {
            val s = c["icon"]!!.jsonPrimitive.content
            if (c["refused"]?.jsonPrimitive?.boolean == true) {
                assertTrue(s, !PinEdits.isIcon(s))
            } else {
                assertTrue(s, PinEdits.isIcon(s))
                assertEquals(s, c["ok"]!!.jsonPrimitive.contentOrNull, PinEdits.cleanIcon(s))
            }
        }
    }

    /** JSON with every number as a double, so 1020 and 1020.0 compare equal. */
    private fun norm(e: JsonElement): JsonElement = when (e) {
        is JsonObject -> JsonObject(e.mapValues { norm(it.value) })
        is JsonPrimitive -> if (!e.isString) e.doubleOrNull?.let(::JsonPrimitive) ?: e else e
        else -> e
    }

    /** RouteTracker's cues (#210): the same fixes, the same things said, on both platforms. */
    @Test
    fun routeCues() {
        val doc = testcase("route-cues.json")
        val rule = doc["rule"]!!.jsonObject
        fun r(k: String) = rule[k]!!.jsonPrimitive.double
        assertEquals(r("max_accuracy_m"), RouteTracker.MAX_ACCURACY, 0.0)
        assertEquals(r("repeat_off_s"), RouteTracker.REPEAT_OFF, 0.0)
        assertEquals(r("quiet_s"), RouteTracker.QUIET, 0.0)
        assertEquals(r("clear_m"), RouteTracker.CLEAR, 0.0)
        assertEquals(r("leave_m"), RouteTracker.LEAVE, 0.0)
        assertEquals(r("moving_ms"), RouteTracker.MOVING, 0.0)
        assertEquals(r("closing_min_ms"), RouteTracker.CLOSING_MIN, 0.0)
        assertEquals(r("closing_share"), RouteTracker.CLOSING_SHARE, 0.0)
        assertEquals(r("returning_max_s"), RouteTracker.RETURNING_MAX, 0.0)
        assertEquals(r("repeat_returning_s"), RouteTracker.REPEAT_RETURNING, 0.0)
        assertEquals(r("closing_over_s"), RouteTracker.CLOSING_OVER, 0.0)
        assertEquals(r("closing_span_s"), RouteTracker.CLOSING_SPAN, 0.0)
        assertEquals(r("closing_hold"), RouteTracker.CLOSING_HOLD, 0.0)
        val routes = Routes(routes = listOf(runJson.decodeFromJsonElement(Routes.Route.serializer(), doc["route"]!!)))
        for (sc in doc["scenarios"]!!.jsonArray.map { it.jsonObject }) {
            val name = sc["name"]!!.jsonPrimitive.content
            val t = RouteTracker()
            sc["quiet_s"]?.jsonPrimitive?.doubleOrNull?.let { t.quiet = it }
            for (f in sc["fixes"]!!.jsonArray.map { it.jsonObject }) {
                fun n(k: String) = f[k]?.jsonPrimitive?.doubleOrNull
                val label = "$name @${n("t")}"
                val cue = t.take(n("t")!!, n("lat")!!, n("lon")!!, n("accuracy"), n("speed"), n("course"), routes)
                val e = f["cue"] as? JsonObject
                if (e == null) {
                    assertNull(label, cue)
                } else {
                    val side = e["side"]?.jsonPrimitive?.content?.let { s -> Guidance.Side.entries.first { it.id == s } }
                    val nm = e["name"]?.jsonPrimitive?.content
                    when (e["kind"]!!.jsonPrimitive.content) {
                        "picked" -> assertEquals(label, RouteTracker.Cue.Picked(nm!!), cue)
                        "finished" -> assertEquals(label, RouteTracker.Cue.Finished(nm!!), cue)
                        "warn" -> assertEquals(label, RouteTracker.Cue.Warn(side!!), cue)
                        "off" -> assertEquals(label, RouteTracker.Cue.Off(side!!), cue)
                        "back" -> assertEquals(label, RouteTracker.Cue.Back, cue)
                        "returning" -> {
                            val c = cue as? RouteTracker.Cue.Returning
                            assertNotNull(label, c)
                            assertEquals(label, e["seconds"]!!.jsonPrimitive.double, c!!.seconds,
                                e["within"]?.jsonPrimitive?.doubleOrNull ?: 0.0)
                        }
                        else -> throw AssertionError("$label: unknown cue $e")
                    }
                }
                if ("route" in f) assertEquals(label, f["route"]?.jsonPrimitive?.contentOrNull, t.route?.route)
                if ("back_at" in f) assertEquals(label, n("back_at"), t.backAt)
                if ("back_in" in f) assertEquals(label, f["back_in"]?.jsonPrimitive?.contentOrNull != null, t.backIn != null)
            }
        }
    }

    /** Who's ahead on one clock: the site's whos-ahead.js on real runs. */
    @Test
    fun whosAhead() {
        val doc = testcase("whos-ahead.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(RunsOnOneClock.LOOP_M, rule["loop_m"]!!.jsonPrimitive.double, 0.0)
        val tol = rule["tolerance_m"]!!.jsonPrimitive.double
        fun near(got: Double?, want: JsonElement?, label: String) {
            val w = (want as? JsonPrimitive)?.doubleOrNull
            if (w == null) assertNull(label, got) else {
                assertNotNull(label, got)
                assertEquals(label, w, got!!, tol)
            }
        }
        var n = 0
        for (g in doc["groups"]!!.jsonArray.map { it.jsonObject }) {
            val name = g["name"]!!.jsonPrimitive.content
            val tracks = g["tracks"]!!.jsonArray.map { t ->
                t.jsonObject["points"]!!.jsonArray.map { p ->
                    val v = p.jsonArray.map { it.jsonPrimitive.double }
                    TrackPoint(v[0], v[1], v[2], distance = v[3])
                }
            }
            val clock = RunsOnOneClock(tracks, together = g["together"]!!.jsonPrimitive.boolean)
            assertEquals(name, g["loop"]!!.jsonPrimitive.boolean, clock.loop)
            for (c in g["cases"]!!.jsonArray.map { it.jsonObject }) {
                val at = c["c"]!!.jsonPrimitive.double
                val label = "$name at $at"
                c["progress"]!!.jsonArray.forEachIndexed { i, p -> near(clock.progress(i, at), p, "$label: progress $i") }
                near(clock.ahead(at), c["ahead"], "$label: ahead")
                val l = clock.leader(at)
                assertEquals(label, (c["leader"] as? JsonPrimitive)?.contentOrNull?.toInt(), l?.first)
                near(l?.second, c["by"], "$label: by")
                n++
            }
        }
        assertTrue(n > 0)
    }

    /** What a run starts as at a beach (run-defaults): the usual there, else the newer of pick and run. */
    @Test
    fun runHabits() {
        val doc = testcase("run-habits.json")
        val rule = doc["rule"]!!.jsonObject
        assertEquals(RunHabits.RECENT, rule["recent"]!!.jsonPrimitive.int)
        assertEquals(RunHabits.CLEAR, rule["clear"]!!.jsonPrimitive.double, 1e-12)
        fun choice(a: List<JsonElement>) = ActivityChoice(a[0].jsonPrimitive.content, a[1].jsonPrimitive.boolean)
        for (c in doc["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c["name"]!!.jsonPrimitive.content
            val runs = c["runs"]!!.jsonArray.map { it.jsonArray }.map {
                RunHabits.Ran(it[0].jsonPrimitive.double, it[1].jsonPrimitive.content, choice(it.drop(2)))
            }
            val habits = RunHabits.habits(runs)
            val picks = c["picks"]!!.jsonObject.mapValues { (_, v) -> HabitPick(choice(v.jsonArray), v.jsonArray[2].jsonPrimitive.double) }
            for ((beach, want) in c["expect"]!!.jsonObject) {
                val expected = (want as? kotlinx.serialization.json.JsonArray)?.let { choice(it) }
                assertEquals("$name: $beach", expected, RunHabits.choice(habits[beach], picks[beach]))
            }
        }
    }
}
