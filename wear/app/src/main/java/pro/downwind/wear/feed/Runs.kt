package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.time.Duration
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale

// Going / went / ratings: the app keeps its own state and an outbox of signed
// events for dwp-api (live/run_events.py), and the feed carries everyone's
// counts back (`people` in live/watch/*.json). This file is the part that
// needs no network or keys, so the JVM tests cover it; the sending lives in
// pro.downwind.wear.Runs. Mirrors watch/DwpFeed/Sources/DwpFeed/Runs.swift.
//
// A run is "YYYY-MM-DD/<spot>/HH": the Hawaii day, the spot and the hour the
// run starts. One state per (run, kind) per device; the highest seq wins.

// The feed's counts

@Serializable
data class People(val runs: List<PeopleRun> = emptyList())

@Serializable
data class PeopleRun(
    val run: String,
    val hour: Int,
    val going: List<GoingAt> = emptyList(),
    val went: Int = 0,
    val didntGo: Int = 0,
    val rated: Rated? = null,
)

@Serializable
data class GoingAt(val at: String, val n: Int)

@Serializable
data class Rated(val n: Int, val avg: Double)

// Events

@Serializable
enum class RunCmd(val kind: Kind) {
    @SerialName("going") GOING(Kind.PLAN),
    @SerialName("not-going") NOT_GOING(Kind.PLAN),
    @SerialName("went") WENT(Kind.OUTCOME),
    @SerialName("didnt-go") DIDNT_GO(Kind.OUTCOME),
    @SerialName("rate") RATE(Kind.RATE);

    enum class Kind { PLAN, OUTCOME, RATE }
}

@Serializable
data class RunEvent(
    val seq: Int,
    val ts: String,
    val cmd: RunCmd,
    val run: String,
    val at: String? = null,
    val score: Int? = null,
)

/** What dwp-api takes: the device's public key and its events, signed whole. */
@Serializable
data class RunBatch(val key: String, val events: List<RunEvent>)

@Serializable
data class Ack(val acked: Int)

/** No nulls on the wire (the server checks at and score by cmd). */
val runJson = Json {
    explicitNulls = false
    ignoreUnknownKeys = true
}

// Hawaii clock

object RunClock {
    private val stampFormat: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ssXXX").withZone(FeedTime.hawaii)

    /** "2026-12-01", the Hawaii day. */
    fun day(t: Instant): String = t.atZone(FeedTime.hawaii).toLocalDate().toString()

    /** Minutes since Hawaii midnight. */
    fun minutes(t: Instant): Int = t.atZone(FeedTime.hawaii).let { it.hour * 60 + it.minute }

    /** "HH:MM" for minutes since midnight. */
    fun clock(m: Int): String = String.format(Locale.US, "%02d:%02d", m / 60, m % 60)

    /** Minutes since midnight for "HH:MM". */
    fun minutes(clock: String): Int? {
        val p = clock.split(":").mapNotNull { it.toIntOrNull() }
        return if (p.size == 2) p[0] * 60 + p[1] else null
    }

    /** An event's ts: ISO 8601 with the Hawaii offset. */
    fun stamp(t: Instant): String = stampFormat.format(t)

    /** Quarter hours from `from` to `to` (minutes since midnight), as "HH:MM". */
    fun quarters(from: Int, to: Int): List<String> {
        val start = (maxOf(0, from) + 14) / 15 * 15
        val end = minOf(to, 23 * 60 + 45)
        if (start > end) return emptyList()
        return (start..end step 15).map { clock(it) }
    }

    /** The run a start at "HH:MM" on `day` belongs to. */
    fun run(day: String, spot: Spot, at: String): String = "$day/${spot.file}/${at.take(2)}"
}

// Local state and outbox

/** One of my runs, as the app shows it before the feed catches up. */
@Serializable
data class MyRun(
    val run: String,
    /** The start I said, while I'm going. */
    val at: String? = null,
    val outcome: RunCmd? = null,
    val score: Int? = null,
) {
    val day: String get() = run.split("/").first()
    val spot: Spot? get() = run.split("/").getOrNull(1)?.let { f -> Spot.entries.firstOrNull { it.file == f } }
    val hour: Int get() = run.split("/").lastOrNull()?.toIntOrNull() ?: 0
    val empty: Boolean get() = at == null && outcome == null && score == null
}

/**
 * The app's run state, saved as one file: my runs and the events not yet
 * acked. Only the latest event per (run, kind) waits in the outbox; the
 * server settles by seq, so dropping a superseded one changes nothing.
 */
@Serializable
data class RunLog(
    val pending: List<RunEvent> = emptyList(),
    val mine: Map<String, MyRun> = emptyMap(),
) {
    companion object {
        const val MAX_BATCH = 100

        /** The server refuses events older than 2 days; give up a little before. */
        val MAX_AGE: Duration = Duration.ofHours(47)
    }

    /**
     * Record a change with the next seq (the caller keeps the counter with
     * the key, so the two stay together).
     */
    fun record(cmd: RunCmd, run: String, at: String? = null, score: Int? = null, seq: Int, now: Instant): RunLog {
        val e = RunEvent(
            seq = seq, ts = RunClock.stamp(now), cmd = cmd, run = run,
            at = if (cmd == RunCmd.GOING) at else null,
            score = if (cmd == RunCmd.RATE) score else null,
        )
        val m0 = mine[run] ?: MyRun(run)
        val m = when (cmd) {
            RunCmd.GOING -> m0.copy(at = at)
            RunCmd.NOT_GOING -> m0.copy(at = null)
            RunCmd.WENT, RunCmd.DIDNT_GO -> m0.copy(outcome = cmd)
            RunCmd.RATE -> m0.copy(score = score)
        }
        return RunLog(
            pending = pending.filterNot { it.run == run && it.cmd.kind == cmd.kind } + e,
            mine = if (m.empty) mine - run else mine + (run to m),
        )
    }

    /** The next batch to send. */
    val batch: List<RunEvent> get() = pending.take(MAX_BATCH)

    /**
     * The server holds everything up to `acked` for this key. `issued` is the
     * highest seq this device has handed out; if the server holds more, the
     * counter was lost and the events sent were taken as repeats, so they're
     * renumbered from past the server's and kept for the next send. Returns
     * the new log and highest seq.
     */
    fun acked(acked: Int, issued: Int): Pair<RunLog, Int> {
        if (acked > issued) {
            val renumbered = pending.sortedBy { it.seq }.mapIndexed { i, e -> e.copy(seq = acked + 1 + i) }
            return copy(pending = renumbered) to acked + pending.size
        }
        return copy(pending = pending.filter { it.seq > acked }) to issued
    }

    /** The server refused this batch as wrong in itself: drop it. */
    fun refused(batch: List<RunEvent>): RunLog {
        val seqs = batch.map { it.seq }.toSet()
        return copy(pending = pending.filterNot { it.seq in seqs })
    }

    /** Drop events too old to be taken and runs from before yesterday. */
    fun prune(now: Instant): RunLog {
        val keep = setOf(RunClock.day(now), RunClock.day(now.minus(Duration.ofDays(1))))
        return RunLog(
            pending = pending.filter { e ->
                val t = FeedTime.instant(e.ts) ?: return@filter false
                Duration.between(t, now) <= MAX_AGE
            },
            mine = mine.filterValues { it.day in keep },
        )
    }

    /** My runs at a spot on a day, by start hour. */
    fun mine(spot: Spot, day: String): List<MyRun> =
        mine.values.filter { it.spot == spot && it.day == day }.sortedBy { it.hour }
}

/** "10:00 · going 10:30 ×2, 11:00 · went 1 · 7.5/10 (2)" */
fun PeopleRun.line(): String {
    val parts = mutableListOf(String.format(Locale.US, "%02d:00", hour))
    if (going.isNotEmpty()) parts += "going " + going.joinToString(", ") { if (it.n > 1) "${it.at} ×${it.n}" else it.at }
    if (went > 0) parts += "went $went"
    rated?.let { parts += String.format(Locale.US, "%.1f/10 (%d)", it.avg, it.n) }
    return parts.joinToString(" · ")
}
