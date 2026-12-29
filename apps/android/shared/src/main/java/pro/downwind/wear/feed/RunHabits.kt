package pro.downwind.wear.feed

import kotlinx.serialization.Serializable

// What a run starts as (2026-12-29, Dustin: "keep things configured by
// default to what's most common"): the rider's usual activity and
// downwind at the beach they're starting from, from their own runs. A
// change on the start screen is for that run only, unless the beach has no
// clear usual: then the last pick there stands until a newer run. Live
// isn't remembered at all: every run starts live. Shared cases:
// testcases/run-habits.json (RunHabits.swift is the Apple copy).

/** What a rider rides from one start beach, from their runs.csv. */
@Serializable
data class BeachHabit(
    /** What most of their latest runs from there were, if one clearly was. */
    val usual: ActivityChoice?,
    /** Their newest run from there, and when it started (epoch seconds). */
    val latest: ActivityChoice,
    val t: Double,
)

/** A pick on the start screen at a beach, and when (epoch seconds). */
@Serializable
data class HabitPick(val choice: ActivityChoice, val t: Double)

object RunHabits {
    /** How many of the latest runs from a beach count. */
    const val RECENT = 20
    /** The share of those one activity needs to be the usual. */
    const val CLEAR = 2.0 / 3.0

    data class Ran(val t: Double, val beach: String, val choice: ActivityChoice)

    /** Each start beach's habit, from the rider's runs. */
    fun habits(runs: List<Ran>): Map<String, BeachHabit> =
        runs.groupBy { it.beach }.mapValues { (_, rs) ->
            val latest = rs.sortedByDescending { it.t }.take(RECENT)
            val n = latest.groupingBy { it.choice }.eachCount()
            // Over half, so there's never a tie.
            val usual = n.entries.firstOrNull { it.value >= CLEAR * latest.size - 1e-9 }?.key
            BeachHabit(usual, latest.first().choice, latest.first().t)
        }

    /**
     * What a run from a beach starts as: its usual; else the newer of the
     * last pick there and the newest run from there; null with neither
     * (the caller keeps the last pick anywhere).
     */
    fun choice(habit: BeachHabit?, pick: HabitPick?): ActivityChoice? {
        habit?.usual?.let { return it }
        return when {
            habit != null && pick != null -> if (pick.t >= habit.t) pick.choice else habit.latest
            habit != null -> habit.latest
            else -> pick?.choice
        }
    }
}
