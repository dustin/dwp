package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// The start screen's activity and gear (#100). Mirrors
// apps/apple/DwpFeed/Tests/DwpFeedTests/ActivitiesTests.swift.
class ActivitiesTest {
    private val activitiesCsv = """
        slug,name,health,kinds
        wing,Wing,sail,"board,foil,wing"
        sup_foil,SUP foil,paddle,"board,foil"
        sup,SUP,paddle,board
    """.trimIndent() + "\n"

    private val gearCsv = """
        kind,name,retired,runs,last_ts,activities
        wing,Duotone 5m,false,3,2025-12-02 18:00:00,wing
        foil,Orca 685,false,40,2025-12-01 20:00:00,sup_foil
        board,Gator 95,false,40,2025-12-01 20:00:00,sup_foil
        foil,ART 999,false,10,2025-11-30 19:00:00,"sup_foil,wing"
        board,Kalama 105,true,9,2025-11-01 19:00:00,sup_foil
        foil,unspecified,false,2,2025-10-01 19:00:00,sup_foil
    """.trimIndent() + "\n"

    @Test
    fun activitiesFromCsvPutSupFoilFirst() {
        val list = Activity.fromCsv(activitiesCsv)
        assertEquals(listOf("sup_foil", "wing", "sup"), list.map { it.slug })
        assertEquals(listOf("board", "foil", "wing"), list[1].kinds)
        assertEquals(Activity.builtIn, Activity.fromCsv(""))
        assertEquals("Kite", Activity.find("kite", list).name)
        assertEquals("Hydro Bike", Activity.find("hydro_bike", list).name)
        assertEquals(listOf("wing", "foil", "board"), Activity.find("wing", list).shownKinds)
    }

    @Test
    fun choiceLabelFoldsInDownwind() {
        assertEquals("SUP foil downwind", ActivityChoice().label(Activity.builtIn))
        assertEquals("Wing", ActivityChoice("wing", false).label(Activity.builtIn))
    }

    @Test
    fun gearForActivities() {
        // dwp #117: gear tagged with what it's for is offered only for those.
        val g = GearList.fromCsv("kind,name,retired,runs,last_ts,activities,for\n" +
            "board,Gator 95,false,3,30,sup_foil,\"sup_foil,prone\"\n" +
            "board,Starboard 12,false,2,20,sup,sup\n" +
            "board,Spare,false,0,,,\n")
        assertEquals(listOf("Gator 95", "Spare"), g.names("board", "sup_foil"))
        assertEquals(listOf("Gator 95", "Spare"), g.names("board", "prone"))
        assertEquals(listOf("Starboard 12", "Spare"), g.names("board", "sup"))
        assertEquals(listOf("Spare"), g.names("board", "wing"))
    }

    @Test
    fun gearListFromCsv() {
        val g = GearList.fromCsv(gearCsv)
        assertEquals(5, g.items.size)
        assertEquals(listOf("ART 999", "Orca 685"), g.names("foil", "wing"))
        assertEquals(listOf("Orca 685", "ART 999"), g.names("foil", "sup_foil"))
        assertEquals(listOf("Gator 95"), g.names("board", "sup_foil"))
        assertEquals(listOf("Gator 95"), g.names("board", "wing"))
        assertTrue(GearList.fromCsv("").isEmpty())
        val old = GearList.fromGear(Gear(listOf("Orca 685"), listOf("Gator 95")))
        assertEquals(listOf("Orca 685"), old.names("foil", "sup_foil"))
    }

    @Test
    fun guessAndSummary() {
        val g = GearList.fromCsv(gearCsv)
        val wing = Activity.find("wing", Activity.builtIn)
        var picks = GearPicks.guess(wing, "kihei", g) { null }
        assertEquals(mapOf("wing" to "Duotone 5m", "foil" to "ART 999"), picks)
        assertEquals("Duotone 5m · ART 999", GearPicks.summary(picks, wing))
        val mem = mapOf(GearMemory.key("wing", "board", "kihei") to "Gator 95", GearMemory.key("wing", "foil", null) to "Orca 685")
        picks = GearPicks.guess(wing, "kihei", g) { mem[it] }
        assertEquals(mapOf("wing" to "Duotone 5m", "foil" to "Orca 685", "board" to "Gator 95"), picks)
        val sup = Activity.find("sup", Activity.builtIn)
        assertEquals(emptyMap<String, String>(), GearPicks.guess(sup, null, g) { null })
        assertNull(GearPicks.summary(mapOf("board" to GearName.UNSPECIFIED), sup))
        assertEquals("Gator 85", GearPicks.summary(mapOf("board" to "new Gator 85"), sup))
        assertEquals(mapOf("foil" to GearName.UNSPECIFIED, "tail" to GearName.UNSPECIFIED, "board" to GearName.UNSPECIFIED, "wing" to "Duotone 5m"),
            GearPicks.final(mapOf("foil" to "new ", "wing" to "Duotone 5m", "kite" to "x"), wing))
        val saves = GearMemory.saves(mapOf("foil" to "ART 999", "board" to GearName.UNSPECIFIED), "wing", "kihei")
        assertEquals(listOf("gear-wing-foil-kihei" to "ART 999", "gear-wing-foil-any" to "ART 999"), saves)
    }

    @Test
    fun gpxSaysWhatTheRunIs() {
        val h = RunHeader(started = 1_764_700_000.0, spot = Spot.KIHEI, foil = "ART 999", board = "Gator 95",
            live = false, app = "wear/1.0")
        val plain = String(RunRecord(h).gpx())
        assertFalse(plain.contains("dwp:run"))
        assertTrue(plain.contains("<type>sup</type>"))
        val w = h.withChoice(ActivityChoice("wing", false),
            mapOf("foil" to "ART 999", "wing" to "Duotone 5m & co", "kite" to GearName.UNSPECIFIED))
        assertEquals("ART 999", w.foil)
        assertNull(w.board)
        val text = String(RunRecord(w).gpx())
        assertTrue(text.contains("<type>wing</type>"))
        assertTrue(text.contains("<extensions><dwp:run activity=\"wing\" downwind=\"false\">"))
        assertTrue(text.contains("<dwp:gear kind=\"wing\">Duotone 5m &amp; co</dwp:gear>"))
        assertFalse(text.contains("kind=\"kite\""))
    }
}
