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
        }
    }
}
