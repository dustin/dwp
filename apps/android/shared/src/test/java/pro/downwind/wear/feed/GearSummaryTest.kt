package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

// Same cases as DwpFeedTests/GearSummaryTests.swift.
class GearSummaryTest {
    private val json = """
        {"gear": [{"activity": "sup_foil", "downwind_only": true, "runs": 3,
          "totals": {"sessions": 3, "time": 7200, "dist": 40.5, "paddle_ups": 6, "foil_dist": 35.2,
                     "max_speed": {"v": 33.9, "id": "r2"}, "min_hr": {"v": 104, "id": "r1"}, "first": 100, "last": 300},
          "foils": [{"name": "Orca 685", "sessions": 2, "dist": 30, "max_speed": {"v": 33.9, "id": "r2"},
                     "min_hr": {"v": 110, "id": "r3"}, "months": {"2026-12": 2}},
                    {"name": "ART 999", "sessions": 1, "dist": 10.5, "max_speed": {"v": 30.1, "id": "r1"},
                     "min_hr": {"v": 104, "id": "r1"}, "months": {"2026-11": 1}}],
          "boards": [{"name": "Gator 95", "sessions": 3, "dist": 40.5, "months": {}}],
          "board_foils": [{"board": "Gator 95", "foil": "ART 999", "km": 10.5}, {"board": "Gator 95", "foil": "Orca 685", "km": 30}],
          "board_miles": {"Gator 95": [[100, 10.5], [200, 25], [300, 40.5]]}}]}
    """.trimIndent()

    @Test
    fun gearFromSummaryJson() {
        val s = RiderSummary.fromJson(json)
        assertEquals(1, s.gear.size)
        val g = s.gear[0]
        assertEquals("sup_foil", g.activity)
        assertTrue(g.downwindOnly)
        assertEquals(GearBest(33.9, "r2"), g.totals.bests["max_speed"])
        assertEquals(listOf("Orca 685", "ART 999"), g.foils.map { it.name })
        assertEquals(mapOf("2026-12" to 2), g.foils[0].months)
        assertEquals(listOf("Orca 685", "ART 999"), g.foilsOnBoard("Gator 95").map { it.first })
        assertEquals(listOf("Gator 95"), g.boardsUnderFoil("ART 999").map { it.first })
        assertEquals(40.5, g.boardMiles["Gator 95"]!!.last().second, 1e-9)
        assertTrue(RiderSummary.fromJson("{}").gear.isEmpty())
    }

    @Test
    fun cardsApplyAndSort() {
        val g = RiderSummary.fromJson(json).gear[0]
        val foilCards = GearCard.cards(GearKind.FOIL, foil = true, downwind = true)
        assertEquals(16, foilCards.size)
        assertEquals(13, GearCard.cards(GearKind.BOARD, foil = true, downwind = true).size)
        assertFalse(GearCard.cards(GearKind.BOARD, foil = false, downwind = false).any { it.title == "Paddle ups" })
        val max = foilCards.first { it.title == "Max speed" }
        assertEquals(listOf("Orca 685", "ART 999"), max.rows(g.foils).map { it.first.name })
        assertEquals("r1", max.run(g.foils[1].stats))
        // Lower is better for heart rate.
        val hr = foilCards.first { it.title == "Lowest foiling HR" }
        assertEquals(listOf("ART 999", "Orca 685"), hr.rows(g.foils).map { it.first.name })
        assertEquals("1,466 km", GearCard.text(1466.0, GearUnit.KM))
        assertEquals("2:12", GearCard.text(27.27, GearUnit.PACE))
        assertEquals("90%", GearCard.text(0.9, GearUnit.PERCENT))
    }

    @Test
    fun editsShowUntilTheListHasThem() {
        val list = GearList(listOf(GearItem("foil", "Orca 685"), GearItem("board", "Gator 95")))
        val now = 1_000_000_000L
        val edits = listOf(
            GearEdit("foil", "orca 685", to = "Orca 685 v2", retired = true, asked = now),
            GearEdit("foil", "Spitfire 1180", activities = listOf("wing"), asked = now),
            GearEdit("board", "Gator 95", retired = true, asked = now - GearEdit.KEEP - 1),
        )
        val shown = GearEdit.apply(edits, list, now)
        assertEquals(listOf("Orca 685 v2", "Gator 95", "Spitfire 1180"), shown.items.map { it.name })
        assertEquals(listOf(true, false, false), shown.items.map { it.retired }) // the old edit is dropped
        assertEquals(listOf("wing"), shown.items[2].only)
        // Once the list has the rename, the edit changes nothing.
        val later = GearList(listOf(GearItem("foil", "Orca 685 v2", retired = true)))
        assertEquals(listOf("Orca 685 v2"), GearEdit.apply(edits.take(1), later, now).items.map { it.name })
    }

    @Test
    fun gearCsvRunsAndLast() {
        val l = GearList.fromCsv("kind,name,retired,runs,last_ts,activities,for\nfoil,Orca 685,false,12,1766000000,sup_foil,\n")
        assertEquals(12, l.items[0].runs)
        assertEquals(1766000000.0, l.items[0].last!!, 1e-9)
    }

    @Test
    fun statsFromRuns() {
        // 2026-12-20 and 2026-11-20, noon Hawaii.
        val a = RunSummary(id = "a", start = 1797804000.0, durationSec = 3600.0, distanceKm = 10.0, maxSpeedKmh = 30.0,
            bestKmKmh = 20.0, foil = "Orca 685 1200.0 cm2", board = "Gator 95", distanceOnFoil = 8000.0,
            durationOnFoil = 1800.0, paddleUps = 2, minFoilingHr = 110.0, avgFoilingHr = 140.0)
        val b = RunSummary(id = "b", start = 1795212000.0, durationSec = 1800.0, distanceKm = 5.0, maxSpeedKmh = 32.0,
            bestKmKmh = 18.0, board = "Gator 95", distanceOnFoil = 4000.0, durationOnFoil = 1200.0, paddleUps = 1,
            minFoilingHr = 0.0, avgFoilingHr = 130.0)
        val s = gearStatsOf(listOf(a, b))
        assertEquals(2, s.sessions)
        assertEquals(15.0, s.dist, 1e-9)
        assertEquals(3, s.paddleUps)
        assertEquals(12.0, s.foilDist, 1e-9)
        assertEquals(3.6 * 12000 / 3000, s.foilSpeed!!, 1e-9)
        assertEquals(GearBest(32.0, "b"), s.bests["max_speed"])
        assertEquals(GearBest(20.0, "a"), s.bests["best_km"])
        assertEquals(GearBest(110.0, "a"), s.bests["min_hr"])
        assertEquals(GearBest(130.0, "b"), s.bests["min_avg_hr"])
        assertEquals(mapOf("2026-12" to 1, "2026-11" to 1), gearMonthsOf(listOf(a, b)))
        assertTrue(GearOf.uses(a, GearKind.FOIL, "Orca 685"))
        assertTrue(GearOf.uses(b, GearKind.FOIL, "unknown foil"))
        assertFalse(GearOf.uses(a, GearKind.FOIL, "unknown"))
    }
    /** dwp #187: summary.json's kinds, activities.csv's tab order and names. */
    @Test
    fun everyKindFromSummaryJson() {
        val g = RiderSummary.fromJson("""
            {"gear": [{"activity": "wing", "runs": 2, "totals": {"sessions": 2},
              "foils": [{"name": "HA980", "sessions": 2}], "boards": [{"name": "SuperK", "sessions": 2}],
              "kinds": {"foil": [{"name": "HA980", "sessions": 2}], "board": [{"name": "SuperK", "sessions": 2}],
                        "wing": [{"name": "Unit 5.5", "sessions": 2}], "pump": [{"name": "P1", "sessions": 1}]}}]}
        """.trimIndent()).gear[0]
        val acts = Activity.fromCsv("slug,name,health,kinds,kind_names\n" +
            "wing,Wing,sail,\"foil,tail,board,wing\",\"Foils,Tails,Boards,Wings\"\nsup,SUP,paddle,board,Boards\n")
        assertEquals(listOf("foil", "board", "wing", "pump"), g.kinds(acts).map { it.slug })
        assertEquals(listOf("Unit 5.5"), g.items(GearKind("wing")).map { it.name })
        assertTrue(g.items(GearKind.TAIL).isEmpty())
        assertEquals("Wings", GearKind("wing").plural(acts))
        assertEquals("Pumps", GearKind("pump").plural(acts))
        assertEquals(listOf("foil", "tail", "board", "wing", "pump"), GearKind.all(acts, listOf("pump", "board")).map { it.slug })
        assertEquals(listOf("foil", "tail", "board", "wing"), GearKind.all(acts.reversed()).map { it.slug })
        val tail = GearCard.cards(GearKind.TAIL, foil = true, downwind = true).map { it.title }
        assertTrue("Avg foiling speed" in tail)
        assertFalse("Longest run" in tail)
        assertFalse("Avg % on foil" in tail)
        assertEquals(listOf("foil", "board"), RiderSummary.fromJson(json).gear[0].kinds(acts).map { it.slug })
    }

    @Test
    fun gearOfReadsTheGearColumn() {
        val rows = RunList.fromCsv("id,ts,foil,board,tail,gear\n" +
            "a,1797804000,Orca 685,Gator,125XS,\"{\"\"foil\"\":\"\"Orca 685\"\",\"\"wing\"\":\"\"Unit 5.5\"\"}\"\n" +
            "b,1797800000,Orca 685,Gator,,\n")
        val a = rows.first { it.id == "a" }
        val b = rows.first { it.id == "b" }
        assertEquals("Unit 5.5", GearOf.name(a, GearKind("wing")))
        assertEquals("125XS", GearOf.name(a, GearKind.TAIL))
        assertEquals("Gator", GearOf.name(b, GearKind.BOARD))
        assertEquals(null, GearOf.name(b, GearKind("wing")))
    }
}
