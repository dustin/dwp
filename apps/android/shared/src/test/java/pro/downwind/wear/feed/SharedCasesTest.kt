package pro.downwind.wear.feed

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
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
}
