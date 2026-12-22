package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BeachLandTest {
    // A straight coast along latitude 20.9, its edge running west, so the land (on its left) is to the south.
    private val land = BeachLand(
        beaches = listOf(BeachLand.Beach("Ka'a", listOf(20.89, -156.46, 20.91, -156.44), listOf(20.9, -156.43, 20.9, -156.47))),
    )

    @Test
    fun places() {
        assertEquals(BeachLand.Place.Land("Ka'a"), land.place(20.899, -156.45))
        assertEquals(BeachLand.Place.Water("Ka'a"), land.place(20.901, -156.45))
        assertEquals(BeachLand.Place.Shore("Ka'a"), land.place(20.9001, -156.45))
        assertEquals(BeachLand.Place.Away, land.place(20.95, -156.45))
    }

    @Test
    fun decodesPublishedShape() {
        val json = """{"v":1,"margin_m":300,"beaches":[{"name":"Ka'a","box":[20.89,-156.46,20.91,-156.44],"edges":[20.9,-156.43,20.9,-156.47]}]}"""
        assertEquals(land, BeachLand.decode(json))
    }

    @Test
    fun asksOnceAfterWaterThenLand() {
        val a = LandAsk()
        for (t in 0 until 120) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Land("Ka'a")))
        for (t in 120 until 200) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Water("Ka'a")))
        for (t in 200 until 2000) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Away))
        val asked = (2000 until 2200).mapNotNull { a.take(it.toDouble(), 5.0, BeachLand.Place.Land("Kanaha")) }
        assertEquals(listOf("Kanaha"), asked)
        a.take(2300.0, 5.0, BeachLand.Place.Water("Kanaha"))
        val again = (2400..2460).mapNotNull { a.take(it.toDouble(), 5.0, BeachLand.Place.Land("Kanaha")) }
        assertEquals(listOf("Kanaha"), again)
    }

    @Test
    fun shoreAndRoughFixesDontCount() {
        val a = LandAsk()
        a.take(0.0, 5.0, BeachLand.Place.Water("Ka'a"))
        for (t in 1 until 100) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Shore("Ka'a")))
        for (t in 100 until 200) assertNull(a.take(t.toDouble(), 60.0, BeachLand.Place.Land("Ka'a")))
        for (t in 200 until 250) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Land("Ka'a")))
        assertNull(a.take(250.0, 5.0, BeachLand.Place.Shore("Ka'a")))
        for (t in 251 until 300) assertNull(a.take(t.toDouble(), 5.0, BeachLand.Place.Land("Ka'a")))
        assertEquals("Ka'a", a.take(311.0, 5.0, BeachLand.Place.Land("Ka'a")))
    }

    @Test
    fun awayLongEnoughArms() {
        val a = LandAsk()
        for (t in 0..300) a.take(t.toDouble(), 5.0, BeachLand.Place.Away)
        assertTrue(a.armed)
    }
}
