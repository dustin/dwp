package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import java.time.Instant
import java.time.LocalDate

// The rider home on the phone's You page (dwp #106): totals for a year or
// all time, a calendar of km a day, km by month (or by year), and the
// rider's achievements. All of it is summary.json's (db/app-json.mjs, from
// the site's code: downwinds only, Hawaii days), shown as it is (dwp #155):
// the sums live only in publish. Laying out the calendar is done here.
// Mirrors apps/apple/DwpFeed/Sources/DwpFeed/RiderHome.swift.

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

/** One Hawaii year's downwinds: its totals and km a month, January first. */
data class HomeYear(val totals: HomeTotals = HomeTotals(), val months: List<Double> = List(12) { 0.0 })

/**
 * The rider's summary.json (db/app-json.mjs): totals, years, days,
 * achievements and courses, as publish worked them out. Unreadable or not
 * fetched yet: empty.
 */
data class RiderSummary(
    val totals: HomeTotals = HomeTotals(),
    val years: Map<Int, HomeYear> = emptyMap(),
    val days: Map<String, HomeDay> = emptyMap(),
    /** Newest first. */
    val achievements: List<AchievementRun> = emptyList(),
    /** Most ridden first. */
    val courses: List<CourseSummary> = emptyList(),
    /** The runs that were their course's best when ridden (🏆). */
    val courseBests: Set<String> = emptySet(),
    /** Foils and boards per activity, most runs first (dwp #107). */
    val gear: List<GearScope> = emptyList(),
    /** This rider's side of the versus page (dwp #108). */
    val versus: VersusSide? = null,
) {
    companion object {
        private fun JsonObject.num(k: String): Double = (this[k] as? JsonPrimitive)?.doubleOrNull ?: 0.0
        private fun totals(o: JsonObject?): HomeTotals = if (o == null) HomeTotals() else HomeTotals(
            runs = o.num("runs").toInt(), km = o.num("km"), hours = o.num("hours"),
            foilKm = o.num("foil_km"), foilHours = o.num("foil_hours"), days = o.num("days").toInt(),
        )
        private fun strings(e: JsonElement?): List<String> =
            (e as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull } ?: emptyList()

        fun fromJson(text: String): RiderSummary = runCatching {
            val o = FeedClient.json.parseToJsonElement(text).jsonObject
            RiderSummary(
                totals = totals(o["totals"] as? JsonObject),
                years = (o["years"] as? JsonObject)?.entries?.mapNotNull { (k, v) ->
                    val y = k.toIntOrNull() ?: return@mapNotNull null
                    val yo = v as? JsonObject ?: return@mapNotNull null
                    val months = (yo["months"] as? JsonArray)?.map { (it as? JsonPrimitive)?.doubleOrNull ?: 0.0 }
                    y to HomeYear(totals(yo), months?.takeIf { it.size == 12 } ?: List(12) { 0.0 })
                }?.toMap() ?: emptyMap(),
                days = (o["days"] as? JsonObject)?.entries?.mapNotNull { (k, v) ->
                    val d = v as? JsonObject ?: return@mapNotNull null
                    k to HomeDay(d.num("runs").toInt(), d.num("km"))
                }?.toMap() ?: emptyMap(),
                achievements = Achievements.fromJson(text),
                courses = (o["courses"] as? JsonArray)?.mapNotNull { e ->
                    val c = e as? JsonObject ?: return@mapNotNull null
                    val ax = c["axis"] as? JsonObject ?: return@mapNotNull null
                    CourseSummary(
                        start = (c["start"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null,
                        end = (c["end"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null,
                        best = c.num("best"), median = c.num("median"),
                        axis = Course.Axis(ax.num("lo"), ax.num("hi"), ax.num("step")),
                        runs = strings(c["runs"]),
                        trend = (c["trend"] as? JsonArray)?.mapNotNull { t ->
                            val p = t as? JsonArray ?: return@mapNotNull null
                            val id = (p.getOrNull(0) as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                            val sec = (p.getOrNull(1) as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
                            id to sec
                        } ?: emptyList(),
                    )
                } ?: emptyList(),
                courseBests = strings(o["course_bests"]).toSet(),
                gear = GearScope.list(o["gear"]),
                versus = VersusSide.from(o["versus"]),
            )
        }.getOrDefault(RiderSummary())
    }
}

object RiderHome {
    fun downwinds(runs: List<RunSummary>): List<RunSummary> = runs.filter { it.downwind }

    fun date(t: Double): LocalDate = Instant.ofEpochMilli((t * 1000).toLong()).atZone(FeedTime.hawaii).toLocalDate()

    /** yyyy-MM-dd in Hawaii. */
    fun day(t: Double): String = date(t).toString()

    /** The years with a downwind, newest first. */
    fun years(s: RiderSummary): List<Int> = s.years.keys.sortedDescending()

    /** One year's totals, or every year's (null). */
    fun totals(s: RiderSummary, year: Int? = null): HomeTotals =
        if (year == null) s.totals else s.years[year]?.totals ?: HomeTotals()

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
    fun monthKm(s: RiderSummary, year: Int): List<Double> = s.years[year]?.months ?: List(12) { 0.0 }

    /** km a year, oldest first. */
    fun yearKm(s: RiderSummary): List<Pair<Int, Double>> = s.years.entries.sortedBy { it.key }.map { it.key to it.value.totals.km }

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
