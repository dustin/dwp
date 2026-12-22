package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/RunFilterTests.swift.
class RunFilterTest {
    // 2026-12-19 and 2025-03-01, Hawaii time.
    private val runs = listOf(
        RunSummary(id = "a", start = 1797714000.0, durationSec = 2880.0, distanceKm = 9.6,
            startBeach = "Kalama", endBeach = "Wailea", region = "Kīhei", foil = "Code 1050R"),
        RunSummary(id = "b", start = 1797636000.0, durationSec = 3720.0, distanceKm = 11.8,
            startBeach = "Maliko", endBeach = "Hoʻokipa", region = "North Shore", foil = "Armstrong HA 1125", board = "Kalama Gator"),
        RunSummary(id = "c", start = 1740852000.0, durationSec = 1800.0, distanceKm = 5.0,
            startBeach = "Kalama", endBeach = "Kalama", region = "Kīhei", foil = "Code 1050R", activity = "wing"),
    )

    @Test
    fun emptyKeepsAll() {
        assertTrue(RunFilter().isEmpty)
        assertEquals(runs, RunFilter().apply(runs))
    }

    @Test
    fun searchFoldsAccentsAndOkina() {
        assertEquals(listOf("a", "c"), RunFilter("kihei").apply(runs).map { it.id })
        assertEquals(listOf("b"), RunFilter("HOOKIPA").apply(runs).map { it.id })
        assertEquals(listOf("a"), RunFilter("code wailea").apply(runs).map { it.id })
        assertEquals(listOf("c"), RunFilter("march").apply(runs).map { it.id })
        assertEquals(listOf("c"), RunFilter("wing").apply(runs).map { it.id })
        assertEquals(listOf("a"), RunFilter("2026-12-19").apply(runs).map { it.id })
    }

    @Test
    fun picks() {
        val f = RunFilter(picks = mapOf(RunFacet.BEACH to "Kalama", RunFacet.YEAR to "2026"))
        assertEquals(listOf("a"), f.apply(runs).map { it.id })
        assertFalse(f.matches(runs[1]))
        assertEquals(listOf("b"), RunFilter(picks = mapOf(RunFacet.FOIL to "Armstrong HA 1125")).apply(runs).map { it.id })
        assertEquals(listOf("a", "c"), RunFilter(picks = mapOf(RunFacet.BOARD to RunFilter.NONE)).apply(runs).map { it.id })
    }

    @Test
    fun optionsCountUnderOtherFilters() {
        val f = RunFilter(picks = mapOf(RunFacet.YEAR to "2026"))
        assertEquals(listOf(RunFacetOption("2026", 2), RunFacetOption("2025", 1)), f.options(RunFacet.YEAR, runs))
        assertEquals(listOf(RunFacetOption("Armstrong HA 1125", 1), RunFacetOption("Code 1050R", 1)), f.options(RunFacet.FOIL, runs))
        val picked = RunFilter(picks = mapOf(RunFacet.YEAR to "2025", RunFacet.REGION to "North Shore"))
        assertEquals(listOf(RunFacetOption("Kīhei", 1), RunFacetOption("North Shore", 0)),
            picked.options(RunFacet.REGION, runs))
    }

    @Test
    fun totals() {
        val t = RunTotals.of(runs.take(2))
        assertEquals(2, t.runs)
        assertEquals(21.4, t.km, 1e-9)
        assertEquals(6600.0, t.seconds, 1e-9)
    }
}
