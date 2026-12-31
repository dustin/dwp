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
// counts back (`counts` in live/watch/*.json). This file is the part that
// needs no network or keys, so the JVM tests cover it; the sending lives in
// pro.downwind.wear.Runs. Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Runs.swift.
//
// A run is "YYYY-MM-DD/<spot>/HH": the Hawaii day, the spot and the hour the
// run starts. One state per (run, kind) per device; the highest seq wins.

// The feed's counts

@Serializable
data class Counts(val runs: List<RunCount> = emptyList())

@Serializable
data class RunCount(
    val run: String,
    val hour: Int,
    val going: List<GoingAt> = emptyList(),
    val went: Int = 0,
    val didntGo: Int = 0,
    val rated: Rated? = null,
    /** The linked riders going and gone, by name (#95); null from an older server. */
    val who: Who? = null,
    /** The same counts for devices nobody has linked to a rider yet; the top level is known riders. */
    val unknown: Tally? = null,
)

/** Which linked riders are going and which went, by name. */
@Serializable
data class Who(val going: List<String> = emptyList(), val went: List<String> = emptyList())

/** A piece of a run's line: crew pieces are drawn in the crew color. */
data class RunPart(val text: String, val crew: Boolean = false) {
    companion object {
        /** Each rider's initial, or the first two letters where two share one. */
        fun initials(names: List<String>): List<String> {
            val firsts = names.map { it.take(1).uppercase() }
            return names.zip(firsts) { name, first ->
                if (firsts.count { it == first } > 1) first + name.drop(1).take(1).lowercase() else first
            }
        }
    }
}

@Serializable
data class Tally(
    val going: List<GoingAt> = emptyList(),
    val went: Int = 0,
    val didntGo: Int = 0,
    val rated: Rated? = null,
) {
    /** "going 10:30 ×2, 11:00 · went 1 · 7.5/10 (2)", or "" when there's nothing. */
    val summary: String
        get() {
            val parts = mutableListOf<String>()
            if (going.isNotEmpty()) parts += "going " + going.joinToString(", ") { if (it.n > 1) "${it.at} ×${it.n}" else it.at }
            if (went > 0) parts += "went $went"
            rated?.let { parts += String.format(Locale.US, "%.1f/10 (%d)", it.avg, it.n) }
            return parts.joinToString(" · ")
        }
}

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
    @SerialName("rate") RATE(Kind.RATE),
    /** Take back went / didn't (a mis-tap). */
    @SerialName("clear-outcome") CLEAR_OUTCOME(Kind.OUTCOME),
    /** Take back a rating. */
    @SerialName("clear-rate") CLEAR_RATE(Kind.RATE);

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

/**
 * What dwp-api takes: the device's public key and its events, signed whole,
 * and a name to be known by while one is waiting to be heard.
 */
@Serializable
data class RunBatch(
    val key: String,
    val events: List<RunEvent>,
    val claim: String? = null,
    /** Devices this one vouches for (the phone's paired watch): they follow its link. */
    val devices: List<String>? = null,
    /**
     * What this app says about itself with a claim, so a room admin can see
     * who is turning up and on what. All optional: an older server ignores
     * them and an older app doesn't send them.
     */
    val via: String? = null,
    val model: String? = null,
    val os: String? = null,
    val ver: String? = null,
)

/**
 * Where this device's name stands, from every ack: pending until a room
 * admin links it to that rider, then linked (or refused, with why).
 */
@Serializable
data class Account(val name: String? = null, val status: String? = null, val why: String? = null)

@Serializable
data class Ack(val acked: Int, val state: Mine = Mine()) {
    /** The parts of the reply's `state` (live/API.md) runs care about. */
    @Serializable
    data class Mine(val account: Account? = null, val mine: List<RunState>? = null, val admin: Boolean? = null,
                    val units: Map<String, String>? = null)
}

/**
 * One of the rider's states from an ack's `mine` (#75): what any of their
 * devices said, or a went the server inferred from a recorded run (#71).
 */
@Serializable
data class RunState(val run: String, val cmd: String, val at: String? = null, val score: Int? = null)

private val WIRE = mapOf(
    "going" to RunCmd.GOING, "not-going" to RunCmd.NOT_GOING, "went" to RunCmd.WENT, "didnt-go" to RunCmd.DIDNT_GO,
    "rate" to RunCmd.RATE, "clear-outcome" to RunCmd.CLEAR_OUTCOME, "clear-rate" to RunCmd.CLEAR_RATE,
)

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
    /** A name I asked for that the server hasn't answered yet. */
    val claim: String? = null,
    /** How I heard about downwind.pro, sent with the claim. */
    val via: String? = null,
    /** The server's last word on my name. */
    val account: Account? = null,
    /** My paired watch's id, waiting to be vouched for (sent once, then null). Phone app only. */
    val vouch: String? = null,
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
        return copy(
            pending = pending.filterNot { it.run == run && it.cmd.kind == cmd.kind } + e,
            mine = apply(mine, cmd, run, at, score),
        )
    }

    private fun apply(runs: Map<String, MyRun>, cmd: RunCmd, run: String, at: String?, score: Int?): Map<String, MyRun> {
        val m0 = runs[run] ?: MyRun(run)
        val m = when (cmd) {
            RunCmd.GOING -> m0.copy(at = at)
            RunCmd.NOT_GOING -> m0.copy(at = null)
            RunCmd.WENT, RunCmd.DIDNT_GO -> m0.copy(outcome = cmd)
            RunCmd.RATE -> m0.copy(score = score)
            RunCmd.CLEAR_OUTCOME -> m0.copy(outcome = null)
            RunCmd.CLEAR_RATE -> m0.copy(score = null)
        }
        return if (m.empty) runs - run else runs + (run to m)
    }

    /**
     * What the rider's devices said, from an ack (#75): it becomes my runs,
     * with what's still waiting to go on top. null (an older server) keeps
     * my own.
     */
    fun synced(states: List<RunState>?): RunLog {
        if (states == null) return this
        var fresh = emptyMap<String, MyRun>()
        for (s in states) {
            val cmd = WIRE[s.cmd] ?: continue
            fresh = apply(fresh, cmd, s.run, s.at, s.score)
        }
        for (e in pending.sortedBy { it.seq }) fresh = apply(fresh, e.cmd, e.run, e.at, e.score)
        return copy(mine = fresh)
    }

    /**
     * The run a recording at `spot` that started at `start` counts as, as the
     * server works it out (live/run_events.went): the run I said I was going
     * to that day there, the one nearest the start, or else the run of the
     * hour it started.
     */
    fun run(spot: Spot, start: Instant): String {
        val day = RunClock.day(start)
        val m = RunClock.minutes(start)
        val best = mine.values.filter { it.spot == spot && it.day == day }
            .mapNotNull { r -> r.at?.let { RunClock.minutes(it) }?.let { kotlin.math.abs(it - m) to r.run } }
            .minWithOrNull(compareBy({ it.first }, { it.second }))
        return best?.second ?: RunClock.run(day, spot, RunClock.clock(m))
    }

    /** The run I went to nearest `start` that day, for the run log's rating. */
    fun went(near: Instant): MyRun? {
        val day = RunClock.day(near)
        val h = RunClock.minutes(near) / 60
        return mine.values.filter { it.day == day && it.outcome == RunCmd.WENT }.minByOrNull { kotlin.math.abs(it.hour - h) }
    }

    /** The next batch to send. */
    val batch: List<RunEvent> get() = pending.take(MAX_BATCH)

    /**
     * Ask to be known as `name`, saying how I heard about it: both go with
     * the next send, events or not.
     */
    fun claimName(name: String, via: String? = null): RunLog {
        val n = name.trim().lowercase()
        // The same name again only when it was refused or nobody answered (expired).
        if (n.isEmpty() || (n == account?.name && account?.status != "refused" && account?.status != "expired")) return this
        val how = via?.trim()?.takeIf { it.isNotEmpty() }
        return copy(claim = n, via = how)
    }

    /** The name I'm known as or waiting on, and where it stands. */
    val shownAccount: Account?
        get() = if (claim != null && claim != account?.name) Account(claim, "sending") else account

    /** Whether a send is worth making with no events: a claim to deliver, or a pending one to hear back about. */
    val wantsWord: Boolean get() = claim != null || vouch != null || account?.status == "pending"

    /** What to vouch for with the next send. */
    val devices: List<String>? get() = vouch?.let { listOf(it) }

    /** The vouch went with an acked send. */
    fun vouched(device: String?): RunLog = if (vouch == device) copy(vouch = null) else this

    /**
     * What the server said about my name with an ack (nothing from an older
     * server). Once it names my claim, the claim has been heard.
     */
    fun heard(a: Account?): RunLog {
        if (a == null) return this
        return copy(
            account = if (a.name == null) null else a,
            claim = if (claim != null && a.name == claim) null else claim,
        )
    }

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
        return copy(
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

/**
 * "10:00 · W A +3 going · went W +2 · 7.3/10" (#95): riders from my crews
 * by initial (the crew parts), everyone else, unknown devices too, a number.
 * Mirrors RunCount.parts in apps/apple/DwpFeed.
 */
fun RunCount.parts(crew: Set<String>): List<RunPart> {
    val out = mutableListOf(RunPart(String.format(Locale.US, "%02d:00", hour)))
    fun add(s: String, isCrew: Boolean = false) {
        val last = out.last()
        if (!isCrew && !last.crew) out[out.size - 1] = last.copy(text = last.text + s) else out += RunPart(s, isCrew)
    }
    fun mine(names: List<String>?) = (names ?: emptyList()).filter { it.lowercase() in crew }
    val going = going.sumOf { it.n } + (unknown?.going?.sumOf { it.n } ?: 0)
    if (going > 0) {
        val c = mine(who?.going)
        add(" · ")
        if (c.isEmpty()) add("$going going") else {
            add(RunPart.initials(c).joinToString(" "), true)
            add(if (going > c.size) " +${going - c.size} going" else " going")
        }
    }
    val went = went + (unknown?.went ?: 0)
    if (went > 0) {
        val c = mine(who?.went)
        add(" · went ")
        if (c.isEmpty()) add("$went") else {
            add(RunPart.initials(c).joinToString(" "), true)
            if (went > c.size) add(" +${went - c.size}")
        }
    }
    val rates = listOfNotNull(rated, unknown?.rated)
    val n = rates.sumOf { it.n }
    if (n > 0) add(String.format(Locale.US, " · %.1f/10", rates.sumOf { it.avg * it.n } / n))
    return out
}

/** [parts] as plain text, for a screen that doesn't know the crews. */
fun RunCount.line(crew: Set<String> = emptySet()): String = parts(crew).joinToString("") { it.text }
