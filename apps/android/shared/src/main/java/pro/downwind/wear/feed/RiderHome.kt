package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import java.time.Instant
import java.time.LocalDate

// The rider home on the phone's You page (dwp #106): totals for a year or
// all time, a calendar of km a day, km by month (or by year), and the
// rider's achievements. Totals, calendar and months are sums over runs.csv
// (downwinds only, as everywhere on the site, dwp #98), Hawaii days; the
// achievements are summary.json's (db/app-json.mjs, from the site's
// achievements.js). Mirrors apps/apple/DwpFeed/Sources/DwpFeed/RiderHome.swift.

/** A year's (or every year's) downwinds added up. */
data class HomeTotals(
    val runs: Int = 0,
    val km: Double = 0.0,
    val hours: Double = 0.0,
    val foilKm: Double = 0.0,
    val foilHours: Double = 0.0,
    /** Hawaii days with at least one downwind. */
    val days: Int = 0,
)

/** One Hawaii day's downwinds. */
data class HomeDay(val runs: Int = 0, val km: Double = 0.0)

/** One calendar cell: a Hawaii day (yyyy-MM-dd), its km and shade 0 (no run) to 4. */
data class HomeCell(val day: String, val km: Double, val level: Int)

object RiderHome {
    fun downwinds(runs: List<RunSummary>): List<RunSummary> = runs.filter { it.downwind }

    fun date(t: Double): LocalDate = Instant.ofEpochMilli((t * 1000).toLong()).atZone(FeedTime.hawaii).toLocalDate()

    /** yyyy-MM-dd in Hawaii. */
    fun day(t: Double): String = date(t).toString()

    fun year(t: Double): Int = date(t).year

    /** The years with a downwind, newest first. */
    fun years(runs: List<RunSummary>): List<Int> = downwinds(runs).map { year(it.start) }.distinct().sortedDescending()

    /** One year's totals, or every year's (null). */
    fun totals(runs: List<RunSummary>, year: Int? = null): HomeTotals {
        val rs = downwinds(runs).filter { year == null || year(it.start) == year }
        return HomeTotals(
            runs = rs.size,
            km = rs.sumOf { it.distanceKm },
            hours = rs.sumOf { it.durationSec } / 3600,
            foilKm = rs.sumOf { it.distanceOnFoil ?: 0.0 } / 1000,
            foilHours = rs.sumOf { it.durationOnFoil ?: 0.0 } / 3600,
            days = rs.map { day(it.start) }.distinct().size,
        )
    }

    /** Each Hawaii day's downwinds, by yyyy-MM-dd. */
    fun days(runs: List<RunSummary>): Map<String, HomeDay> =
        downwinds(runs).groupBy { day(it.start) }.mapValues { (_, rs) -> HomeDay(rs.size, rs.sumOf { it.distanceKm }) }

    /** A day's shade: none, then up to 10 km, 18, 30 and past. */
    fun level(km: Double): Int = when {
        km <= 0 -> 0
        km < 10 -> 1
        km < 18 -> 2
        km < 30 -> 3
        else -> 4
    }

    /**
     * A calendar's columns, a week each (Sunday first), from the week holding
     * [from] through the one holding [through]. Days outside the range are
     * null, so a half year's first and last weeks show only its own days.
     */
    fun weeks(from: LocalDate, through: LocalDate, days: Map<String, HomeDay>): List<List<HomeCell?>> {
        if (from > through) return emptyList()
        var d = from.minusDays((from.dayOfWeek.value % 7).toLong())  // Sunday is 7
        val out = ArrayList<List<HomeCell?>>()
        while (d <= through) {
            out += (0 until 7).map {
                val cell = if (d < from || d > through) null else {
                    val k = d.toString()
                    val km = days[k]?.km ?: 0.0
                    HomeCell(k, km, level(km))
                }
                d = d.plusDays(1)
                cell
            }
        }
        return out
    }

    /** The last [count] weeks to today (Hawaii), for the You page. */
    fun recentWeeks(count: Int, days: Map<String, HomeDay>, now: Instant = Instant.now()): List<List<HomeCell?>> {
        val today = now.atZone(FeedTime.hawaii).toLocalDate()
        val sunday = today.minusDays((today.dayOfWeek.value % 7).toLong())
        return weeks(sunday.minusWeeks((count - 1).toLong()), today, days)
    }

    /** A year in two halves, January–June and July–December, each a calendar. */
    fun halves(year: Int, days: Map<String, HomeDay>): List<List<List<HomeCell?>>> = listOf(
        weeks(LocalDate.of(year, 1, 1), LocalDate.of(year, 6, 30), days),
        weeks(LocalDate.of(year, 7, 1), LocalDate.of(year, 12, 31), days),
    )

    /** km a month in one Hawaii year, January first (12 of them). */
    fun monthKm(runs: List<RunSummary>, year: Int): List<Double> {
        val out = DoubleArray(12)
        for (r in downwinds(runs)) {
            val d = date(r.start)
            if (d.year == year) out[d.monthValue - 1] += r.distanceKm
        }
        return out.toList()
    }

    /** km a year, oldest first. */
    fun yearKm(runs: List<RunSummary>): List<Pair<Int, Double>> =
        downwinds(runs).groupBy { year(it.start) }.map { (y, rs) -> y to rs.sumOf { it.distanceKm } }.sortedBy { it.first }

    /** A day's downwinds, earliest first. */
    fun runsOn(runs: List<RunSummary>, day: String): List<RunSummary> =
        downwinds(runs).filter { day(it.start) == day }.sortedBy { it.start }
}

// summary.json's achievements

/** A run that set, matched or marked something (achievements.js). */
data class AchievementRun(val runId: String, val start: Double, val records: List<Achievement>)

data class Achievement(
    val category: String,
    val label: String,
    /** A per-place or per-course record's place ("Kihei", "Maliko → Kahului Harbor"). */
    val group: String?,
    /** As the site shows it ("24.10 km", "1:58"); empty for some milestones. */
    val display: String,
    val matched: Boolean,
    /** A first, an anniversary, a streak or a milestone, not a best. */
    val event: Boolean,
    val note: String?,
    /** The mark it beat or matched. */
    val prev: String?,
    /** The run that beat it since; null while it holds. */
    val beatenBy: String?,
) {
    /** Its name, with its place: "Fastest course (Maliko → Kahului Harbor)". */
    val title: String get() = group?.let { "$label ($it)" } ?: label
    /** Still the best (a best, not beaten since). */
    val holds: Boolean get() = !event && beatenBy == null
    /** What it replaced: "was 22.80 km", "matched", or null. */
    val was: String? get() = when {
        event -> null
        matched -> "matched"
        else -> prev?.let { "was $it" }
    }
    /** The value as one line: a milestone's note when it has no value. */
    val value: String get() = display.ifEmpty { note ?: "" }
}

object Achievements {
    private fun JsonObject.str(k: String): String? = (this[k] as? JsonPrimitive)?.contentOrNull

    /** summary.json's achievements, newest first. Unreadable: empty. */
    fun fromJson(text: String): List<AchievementRun> = runCatching {
        val list = FeedClient.json.parseToJsonElement(text).jsonObject["achievements"] as? JsonArray ?: return emptyList()
        list.mapNotNull { e ->
            val a = e as? JsonObject ?: return@mapNotNull null
            val id = a.str("run_id") ?: return@mapNotNull null
            val ts = a.str("ts")?.let { runCatching { Instant.parse(it) }.getOrNull() } ?: return@mapNotNull null
            val recs = (a["records"] as? JsonArray ?: JsonArray(emptyList())).mapNotNull { re ->
                val r = re as? JsonObject ?: return@mapNotNull null
                Achievement(
                    category = r.str("category") ?: "",
                    label = r.str("label") ?: return@mapNotNull null,
                    group = r.str("group"),
                    display = r.str("display") ?: "",
                    matched = (r["matched"] as? JsonPrimitive)?.booleanOrNull ?: false,
                    event = (r["event"] as? JsonPrimitive)?.booleanOrNull ?: false,
                    note = r.str("note"),
                    prev = (r["prev"] as? JsonObject)?.str("display"),
                    beatenBy = (r["beaten_by"] as? JsonObject)?.str("run_id"),
                )
            }
            if (recs.isEmpty()) null else AchievementRun(id, ts.toEpochMilli() / 1000.0, recs)
        }.sortedByDescending { it.start }
    }.getOrDefault(emptyList())
}
