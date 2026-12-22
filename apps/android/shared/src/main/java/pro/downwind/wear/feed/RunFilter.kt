package pro.downwind.wear.feed

import java.text.Normalizer
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale

// The Runs tab's filters and search (dwp #105): pick a year, region,
// beach, foil or board, and type words to match. All on the phone over
// the cached runs list. Mirrors apps/apple/DwpFeed/Sources/DwpFeed/RunFilter.swift;
// keep them in step.

/** What a runs list can be filtered by. */
enum class RunFacet(val title: String) {
    YEAR("Year"), REGION("Region"), BEACH("Beach"), FOIL("Foil"), BOARD("Board");

    /** A run's values for this facet. Beach is both ends; a missing foil or board is "None". */
    fun values(r: RunSummary): List<String> = when (this) {
        YEAR -> listOf(Instant.ofEpochMilli((r.start * 1000).toLong()).atZone(FeedTime.hawaii).year.toString())
        REGION -> listOf(r.region)
        BEACH -> if (r.startBeach == r.endBeach) listOf(r.startBeach) else listOf(r.startBeach, r.endBeach)
        FOIL -> listOf(r.foil ?: RunFilter.NONE)
        BOARD -> listOf(r.board ?: RunFilter.NONE)
    }
}

/** One value a facet can take, with how many runs it would show. */
data class RunFacetOption(val value: String, val count: Int)

data class RunFilter(val query: String = "", val picks: Map<RunFacet, String> = emptyMap()) {
    val isEmpty: Boolean get() = picks.isEmpty() && words.isEmpty()

    /** Search words: every one has to be found in the run's beaches, region, foil, board, activity, month or date. */
    val words: List<String> get() = fold(query).split(' ').filter { it.isNotEmpty() }

    fun matches(r: RunSummary): Boolean = matches(r, null)

    fun apply(runs: List<RunSummary>): List<RunSummary> = if (isEmpty) runs else runs.filter { matches(it) }

    /**
     * A facet's values with run counts under the other filters and the
     * search, most runs first (years newest first). The picked value stays
     * listed even at 0.
     */
    fun options(facet: RunFacet, runs: List<RunSummary>): List<RunFacetOption> {
        val counts = HashMap<String, Int>()
        for (r in runs) if (matches(r, facet)) for (v in facet.values(r)) counts[v] = (counts[v] ?: 0) + 1
        picks[facet]?.let { if (it !in counts) counts[it] = 0 }
        val opts = counts.map { RunFacetOption(it.key, it.value) }
        return if (facet == RunFacet.YEAR) opts.sortedByDescending { it.value }
        else opts.sortedWith(compareByDescending<RunFacetOption> { it.count }.thenBy { it.value })
    }

    private fun matches(r: RunSummary, except: RunFacet?): Boolean {
        for ((f, v) in picks) if (f != except && v !in f.values(r)) return false
        val w = words
        if (w.isEmpty()) return true
        val hay = haystack(r)
        return w.all { it in hay }
    }

    companion object {
        /** The value a run without a foil or board has. */
        const val NONE = "None"

        private val monthFormat = DateTimeFormatter.ofPattern("MMMM yyyy yyyy-MM-dd", Locale.US).withZone(FeedTime.hawaii)

        internal fun haystack(r: RunSummary): String = fold(
            listOfNotNull(r.startBeach, r.endBeach, r.region, r.foil, r.board, r.activity,
                monthFormat.format(Instant.ofEpochMilli((r.start * 1000).toLong()))).joinToString(" | "),
        )

        private val marks = Regex("\\p{Mn}+")

        /** Lowercase, no accents or ʻokina: "Kīhei" and "Hoʻokipa" match "kihei" and "hookipa". */
        internal fun fold(s: String): String =
            marks.replace(Normalizer.normalize(s, Normalizer.Form.NFD), "")
                .replace("ʻ", "").replace("'", "").replace("’", "")
                .lowercase(Locale.ROOT)
    }
}

/** What a filtered list adds up to: runs, km and time. */
data class RunTotals(val runs: Int, val km: Double, val seconds: Double) {
    companion object {
        fun of(list: List<RunSummary>) = RunTotals(list.size, list.sumOf { it.distanceKm }, list.sumOf { it.durationSec })
    }
}
