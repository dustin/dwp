package pro.downwind.wear.feed

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import java.text.NumberFormat
import java.util.Locale
import kotlin.math.roundToInt
import kotlin.math.roundToLong

// The Equipment pages on the phone (dwp #107): the site's foils and boards
// pages, from summary.json's gear (db/app-json.mjs with the web's
// gear-stats.js), shown as publish worked them out. Which cards apply,
// their order and how a value reads are here; the sums are publish's.
// Adding, renaming and retiring gear goes to dwp-api (/app/gear) and
// shows at once (GearEdit) until gear.csv has it.
// Mirrors apps/apple/DwpFeed/Sources/DwpFeed/GearSummary.swift.

/** A best-of number and the run that set it. */
data class GearBest(val value: Double, val runId: String)

/** One set of runs' numbers: the page's totals, or one foil's or board's. */
data class GearStats(
    val sessions: Int = 0,
    val time: Double = 0.0,
    val dist: Double = 0.0,
    val paddleUps: Int = 0,
    val avgSpeed: Double? = null,
    val pctOnFoil: Double? = null,
    val foilTime: Double = 0.0,
    val foilDist: Double = 0.0,
    val foilSpeed: Double? = null,
    val avgHr: Double? = null,
    /** Keyed by summary.json's names: best_foil_speed, min_hr, min_avg_hr, max_speed, best_km, longest_seg, longest_run, max_dist. */
    val bests: Map<String, GearBest> = emptyMap(),
    /** Epoch seconds. */
    val first: Double? = null,
    val last: Double? = null,
) {
    companion object {
        internal fun from(o: JsonObject?): GearStats {
            if (o == null) return GearStats()
            fun num(k: String): Double? = (o[k] as? JsonPrimitive)?.doubleOrNull
            return GearStats(
                sessions = num("sessions")?.toInt() ?: 0,
                time = num("time") ?: 0.0,
                dist = num("dist") ?: 0.0,
                paddleUps = num("paddle_ups")?.toInt() ?: 0,
                avgSpeed = num("avg_speed"),
                pctOnFoil = num("pct_on_foil"),
                foilTime = num("foil_time") ?: 0.0,
                foilDist = num("foil_dist") ?: 0.0,
                foilSpeed = num("foil_speed"),
                avgHr = num("avg_hr"),
                bests = GearCard.bestKeys.mapNotNull { k ->
                    val b = o[k] as? JsonObject ?: return@mapNotNull null
                    val v = (b["v"] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                    val id = (b["id"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                    k to GearBest(v, id)
                }.toMap(),
                first = num("first"),
                last = num("last"),
            )
        }
    }
}

/**
 * The same numbers worked out on the phone from runs.csv rows (web
 * gear-stats.js statsOf): a foil's or board's page narrowed to some of what
 * it went with, which summary.json has no totals for.
 */
fun gearStatsOf(runs: List<RunSummary>): GearStats {
    fun mean(v: List<Double>): Double? = if (v.isEmpty()) null else v.sum() / v.size
    fun hr(v: Double?): Double? = v?.takeIf { it > 0 }
    fun foiling(r: RunSummary): Double? {
        val t = r.durationOnFoil?.takeIf { it > 0 } ?: return null
        return 3.6 * (r.distanceOnFoil ?: 0.0) / t
    }
    val bests = mutableMapOf<String, GearBest>()
    fun best(key: String, lowest: Boolean = false, f: (RunSummary) -> Double?) {
        var b: GearBest? = null
        for (r in runs) {
            val v = f(r) ?: continue
            val cur = b
            if (cur == null || (if (lowest) v < cur.value else v > cur.value)) b = GearBest(v, r.id)
        }
        b?.let { bests[key] = it }
    }
    best("best_foil_speed") { foiling(it) }
    best("min_hr", lowest = true) { hr(it.minFoilingHr) }
    best("min_avg_hr", lowest = true) { hr(it.avgFoilingHr) }
    best("max_speed") { it.maxSpeedKmh }
    best("best_km") { it.bestKmKmh }
    best("longest_seg") { it.longestSegment }
    best("longest_run") { it.distanceKm }
    best("max_dist") { it.maxDistanceFromLand }
    val foilMeters = runs.sumOf { it.distanceOnFoil ?: 0.0 }
    val foilTime = runs.sumOf { it.durationOnFoil ?: 0.0 }
    return GearStats(
        sessions = runs.size,
        time = runs.sumOf { it.durationSec },
        dist = runs.sumOf { it.distanceKm },
        paddleUps = runs.sumOf { it.paddleUps ?: 0 },
        pctOnFoil = mean(runs.mapNotNull { it.onFoilFraction }),
        foilTime = foilTime,
        foilDist = foilMeters / 1000,
        foilSpeed = if (foilTime > 0) 3.6 * foilMeters / foilTime else null,
        avgHr = mean(runs.mapNotNull { hr(it.avgFoilingHr) }),
        bests = bests,
        first = runs.minOfOrNull { it.start },
        last = runs.maxOfOrNull { it.start },
    )
}

/** Runs a Hawaii month ("YYYY-MM"), as summary.json's months. */
fun gearMonthsOf(runs: List<RunSummary>): Map<String, Int> {
    val zone = java.time.ZoneId.of("Pacific/Honolulu")
    return runs.groupingBy {
        val d = java.time.Instant.ofEpochMilli((it.start * 1000).toLong()).atZone(zone)
        String.format(Locale.US, "%04d-%02d", d.year, d.monthValue)
    }.eachCount()
}

/** Which foil or board a runs.csv row went with, by summary.json's names. */
object GearOf {
    private val area = Regex("""\s+\d+\.\d+ cm2""")

    /** The site's foil name (data.js normalizeFoil drops the area). */
    fun foil(r: RunSummary): String? = r.foil?.replace(area, "")

    /** r's gear of kind, or null with none: runs.csv's gear JSON (dwp #187), else its board and tail columns (an older export). */
    fun name(r: RunSummary, kind: GearKind): String? = when (kind) {
        GearKind.FOIL -> foil(r)
        GearKind.BOARD -> r.gear?.get("board") ?: r.board
        GearKind.TAIL -> r.gear?.get("tail") ?: r.tail
        else -> r.gear?.get(kind.slug)
    }

    /** Whether r went with name; "unknown" (or "unknown foil") is none. */
    fun uses(r: RunSummary, kind: GearKind, name: String): Boolean =
        name(r, kind)?.let { it == name } ?: name.startsWith("unknown")
}

/** One foil or board: its name, numbers and runs a month ("YYYY-MM"). */
data class GearItemStats(val name: String, val stats: GearStats, val months: Map<String, Int> = emptyMap())

/** One board's km on one foil ("unknown" for none). */
data class BoardFoil(val board: String, val foil: String, val km: Double)

/** One activity's gear of every kind, as its pages open. */
data class GearScope(
    val activity: String,
    val downwindOnly: Boolean = false,
    val runs: Int = 0,
    val totals: GearStats = GearStats(),
    /** Most runs first. */
    val foils: List<GearItemStats> = emptyList(),
    val boards: List<GearItemStats> = emptyList(),
    /** Every kind's, kind -> most runs first (summary.json's kinds, dwp #187); empty from an older summary.json. */
    val byKind: Map<String, List<GearItemStats>> = emptyMap(),
    val boardFoils: List<BoardFoil> = emptyList(),
    /** Each board's km so far after each run: (epoch seconds, km), oldest first. */
    val boardMiles: Map<String, List<Pair<Double, Double>>> = emptyMap(),
) {
    fun items(kind: GearKind): List<GearItemStats> =
        byKind[kind.slug] ?: when (kind) { GearKind.FOIL -> foils; GearKind.BOARD -> boards; else -> emptyList() }

    /** The kinds with gear, as the Equipment page's tabs: in the activity's order (activities.csv, gear_kinds.rank), then any it doesn't list. */
    fun kinds(activities: List<Activity>): List<GearKind> {
        val listed = Activity.find(activity, activities).kinds
        val all = if (byKind.isEmpty()) listOf("foil", "board") else listed + byKind.keys.filter { it !in listed }.sorted()
        return all.map { GearKind(it) }.filter { items(it).isNotEmpty() }
    }

    /** A board's km by foil, most first. */
    fun foilsOnBoard(b: String): List<Pair<String, Double>> =
        boardFoils.filter { it.board == b }.map { it.foil to it.km }.sortedByDescending { it.second }

    /** The boards a foil went on, by km, most first. */
    fun boardsUnderFoil(f: String): List<Pair<String, Double>> =
        boardFoils.filter { it.foil == f }.map { it.board to it.km }.sortedByDescending { it.second }

    companion object {
        /** summary.json's gear, most runs first; empty without one. */
        fun list(e: JsonElement?): List<GearScope> = (e as? JsonArray)?.mapNotNull { el ->
            val o = el as? JsonObject ?: return@mapNotNull null
            val activity = (o["activity"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
            fun list(v: JsonElement?): List<GearItemStats> = (v as? JsonArray)?.mapNotNull { ie ->
                val i = ie as? JsonObject ?: return@mapNotNull null
                val name = (i["name"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                val months = (i["months"] as? JsonObject)?.entries
                    ?.mapNotNull { (m, n) -> (n as? JsonPrimitive)?.doubleOrNull?.let { m to it.toInt() } }?.toMap() ?: emptyMap()
                GearItemStats(name, GearStats.from(i), months)
            } ?: emptyList()
            fun items(k: String) = list(o[k])
            GearScope(
                activity = activity,
                downwindOnly = (o["downwind_only"] as? JsonPrimitive)?.booleanOrNull ?: false,
                runs = (o["runs"] as? JsonPrimitive)?.doubleOrNull?.toInt() ?: 0,
                totals = GearStats.from(o["totals"] as? JsonObject),
                foils = items("foils"),
                boards = items("boards"),
                byKind = (o["kinds"] as? JsonObject)?.mapValues { (_, v) -> list(v) } ?: emptyMap(),
                boardFoils = (o["board_foils"] as? JsonArray)?.mapNotNull { de ->
                    val d = de as? JsonObject ?: return@mapNotNull null
                    val b = (d["board"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                    val f = (d["foil"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                    val km = (d["km"] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                    BoardFoil(b, f, km)
                } ?: emptyList(),
                boardMiles = (o["board_miles"] as? JsonObject)?.entries?.associate { (b, pts) ->
                    b to ((pts as? JsonArray)?.mapNotNull { pe ->
                        val p = pe as? JsonArray ?: return@mapNotNull null
                        if (p.size != 2) return@mapNotNull null
                        val t = (p[0] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                        val km = (p[1] as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                        t to km
                    } ?: emptyList())
                } ?: emptyMap(),
            )
        } ?: emptyList()
    }
}

/** A kind of gear, as gear_kinds has them (dwp #187): foil, tail, board, wing, ... A new kind on the server shows with no change here. */
data class GearKind(val slug: String) {
    /** "Foils": what activities.csv's kind_names call it, else made up. */
    fun plural(activities: List<Activity> = emptyList()): String =
        activities.firstNotNullOfOrNull { it.kindNames?.get(slug) }
            ?: slug.replace("_", " ").replaceFirstChar { it.uppercase() } + "s"

    companion object {
        val FOIL = GearKind("foil")
        val BOARD = GearKind("board")
        val TAIL = GearKind("tail")

        /** Every kind the activities take, each after every kind some activity puts before it (gear_kinds.rank), then those of also. */
        fun all(activities: List<Activity>, also: List<String> = emptyList()): List<GearKind> {
            val seen = mutableListOf<String>()
            val before = mutableMapOf<String, MutableSet<String>>()
            for (a in activities) a.kinds.forEachIndexed { i, k ->
                if (k !in seen) seen += k
                before.getOrPut(k) { mutableSetOf() }.addAll(a.kinds.take(i))
            }
            val out = mutableListOf<String>()
            val left = seen.toMutableList()
            while (left.isNotEmpty()) {
                val i = left.indexOfFirst { out.containsAll(before[it] ?: emptySet()) }.coerceAtLeast(0)
                out += left.removeAt(i)
            }
            out += also.filter { it !in out }.distinct().sorted()
            return out.map { GearKind(it) }
        }
    }
}

/** What a card's numbers mean for showing them. */
enum class GearUnit { COUNT, DURATION, KM, METERS, KMH, PACE, PERCENT, BPM }

/**
 * One of the pages' cards (web/rider/foils.md, boards.md): its title, which
 * number, how it reads, and when it applies. Bigger is better unless lower.
 */
data class GearCard(
    val title: String,
    val unit: GearUnit,
    /** Only with a foil / only on foiling downwinds. */
    val foil: Boolean = false,
    val foilDownwind: Boolean = false,
    val lower: Boolean = false,
    /** The best-of key (summary.json), for a card that links to its run. */
    val best: String? = null,
    /** The kinds it's for; null: every kind. */
    val kinds: Set<GearKind>? = null,
    private val pick: (GearStats) -> Double? = { null },
) {
    fun value(s: GearStats): Double? = if (best != null) s.bests[best]?.value else pick(s)

    fun run(s: GearStats): String? = best?.let { s.bests[it]?.runId }

    /** A card's rows: each item with a value, best first. */
    fun rows(items: List<GearItemStats>): List<Pair<GearItemStats, Double>> {
        val r = items.mapNotNull { i -> value(i.stats)?.let { i to it } }
        return if (lower) r.sortedBy { it.second } else r.sortedByDescending { it.second }
    }

    companion object {
        val bestKeys = listOf("best_foil_speed", "min_hr", "min_avg_hr", "max_speed", "best_km", "longest_seg", "longest_run", "max_dist")

        private val FOILS = setOf(GearKind.FOIL)

        private fun record(
            title: String, key: String, unit: GearUnit, foil: Boolean = false, foilDownwind: Boolean = false,
            lower: Boolean = false, kinds: Set<GearKind>? = null,
        ) = GearCard(title, unit, foil, foilDownwind, lower, key, kinds)

        /** Every card in the pages' order; cards(...) picks the ones that apply. */
        val all: List<GearCard> = listOf(
            GearCard("Sessions", GearUnit.COUNT) { it.sessions.toDouble() },
            GearCard("Paddle ups", GearUnit.COUNT, foilDownwind = true) { it.paddleUps.toDouble() },
            GearCard("Total time", GearUnit.DURATION) { it.time },
            GearCard("Time on foil", GearUnit.DURATION, foil = true) { it.foilTime },
            GearCard("Distance", GearUnit.KM) { it.dist },
            GearCard("Distance on foil", GearUnit.KM, foil = true) { it.foilDist },
            record("Longest foiling segment", "longest_seg", GearUnit.METERS, foil = true),
            record("Longest run", "longest_run", GearUnit.KM, kinds = setOf(GearKind.BOARD)),
            record("Furthest from land", "max_dist", GearUnit.METERS),
            record("Max speed", "max_speed", GearUnit.KMH),
            GearCard("Avg foiling speed", GearUnit.KMH, foil = true) { it.foilSpeed },
            record("Best avg foiling speed", "best_foil_speed", GearUnit.KMH, foil = true),
            record("Best km", "best_km", GearUnit.PACE),
            GearCard("Avg % on foil", GearUnit.PERCENT, foil = true, kinds = FOILS) { it.pctOnFoil },
            GearCard("Avg foiling HR", GearUnit.BPM, foilDownwind = true, lower = true, kinds = FOILS) { it.avgHr },
            record("Lowest foiling HR", "min_hr", GearUnit.BPM, foilDownwind = true, lower = true, kinds = FOILS),
            record("Lowest avg foiling HR", "min_avg_hr", GearUnit.BPM, foilDownwind = true, lower = true, kinds = FOILS),
        )

        /** The cards for kind's page: foil cards when its activity rides a foil, downwind foil cards when it's foiling downwinds. */
        fun cards(kind: GearKind, foil: Boolean, downwind: Boolean): List<GearCard> =
            all.filter { (it.kinds?.contains(kind) ?: true) && (!it.foil || foil) && (!it.foilDownwind || (foil && downwind)) }

        /** "1,466 km", "74 h", "2:12", "36.4 km/h", "90%", "131". */
        fun text(v: Double, unit: GearUnit): String = when (unit) {
            GearUnit.COUNT -> grouped(v)
            GearUnit.DURATION -> if (v >= 36000) "${grouped(v / 3600)} h" else clock(v)
            GearUnit.KM -> Units.current.let { u ->
                val d = u.distanceOf(v * 1000)
                if (d >= 100) "${grouped(d)} ${u.distanceLabel}" else u.distanceKm(v, 1)
            }
            GearUnit.METERS -> Units.current.distance(v)
            GearUnit.KMH -> Units.current.speed(v)
            GearUnit.PACE -> if (v <= 0) "—" else (3600 / v).roundToInt().let { String.format(Locale.US, "%d:%02d", it / 60, it % 60) }
            GearUnit.PERCENT -> String.format(Locale.US, "%.0f%%", v * 100)
            GearUnit.BPM -> "${v.roundToInt()}"
        }

        private fun grouped(v: Double): String = NumberFormat.getIntegerInstance(Locale.US).format(v.roundToLong())

        /** 54:47, or 3:02:05 past an hour. */
        private fun clock(s: Double): String {
            val t = s.roundToInt()
            return if (t >= 3600) String.format(Locale.US, "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
            else String.format(Locale.US, "%d:%02d", t / 60, t % 60)
        }
    }
}

/** The site's colors for gear (foils.js: Observable 10 by sorted name). */
object GearColors {
    val palette = listOf("#4269d0", "#efb118", "#ff725c", "#6cc5b0", "#3ca951", "#ff8ab7", "#a463f2", "#97bbf5", "#9c6b4e", "#9498a0")

    /** name → hex, every name sorted. */
    fun of(names: List<String>): Map<String, String> =
        names.toSet().sorted().mapIndexed { i, n -> n to palette[i % palette.size] }.toMap()
}

/**
 * A change to the rider's gear asked for from the phone, shown on top of
 * gear.csv until it has it (or a quarter hour passes): the server takes a
 * minute or two to publish, and the screen shouldn't wait.
 */
@Serializable
data class GearEdit(
    val kind: String,
    /** The name now, or the new gear's. */
    val name: String,
    val to: String? = null,
    val retired: Boolean? = null,
    val activities: List<String>? = null,
    /** Epoch ms. */
    val asked: Long = System.currentTimeMillis(),
    /** The queued Edit's id (Edits.kt): not shown once that comes to nothing. */
    val id: String? = null,
) {
    companion object {
        /** How long a change is shown without gear.csv having it, ms. */
        const val KEEP: Long = 15 * 60 * 1000

        /**
         * list with edits (oldest first) on top: renamed, retired, set for
         * activities, or added. Edits the list already shows do nothing.
         */
        fun apply(edits: List<GearEdit>, list: GearList, now: Long = System.currentTimeMillis()): GearList {
            val items = list.items.toMutableList()
            for (e in edits) {
                if (now - e.asked >= KEEP) continue
                val newName = e.to ?: e.name
                val i = items.indexOfFirst { it.kind == e.kind && it.name.lowercase() == e.name.lowercase() }
                if (i >= 0) {
                    val g = items[i]
                    items[i] = g.copy(name = newName, retired = e.retired ?: g.retired, only = e.activities ?: g.only)
                } else if (items.none { it.kind == e.kind && it.name.lowercase() == newName.lowercase() }) {
                    items.add(GearItem(e.kind, newName, e.retired ?: false, only = e.activities ?: emptyList()))
                }
            }
            return GearList(items)
        }
    }
}
