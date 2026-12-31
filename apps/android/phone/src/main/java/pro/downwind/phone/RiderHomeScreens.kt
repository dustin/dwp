package pro.downwind.phone

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.AchievementRun
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.HomeCell
import pro.downwind.wear.feed.RiderHome
import pro.downwind.wear.feed.RiderSummary
import java.text.NumberFormat
import java.time.Instant
import java.time.LocalDate
import java.util.Locale
import kotlin.math.roundToLong
import pro.downwind.wear.feed.Units

// The rider home at the top of the You page (dwp #106): totals for a year or
// all time, the last six months as a calendar, km by month, the latest
// achievements, and the calendar's and achievements' own pages. All from
// RiderRuns (runs.csv and summary.json, cached), so it draws at once.
// Mirrors apps/apple/Phone/RiderHomeViews.swift.

private val Trophy = Color(0xFFF5A524)
private val Bar = Color(0xFF4C9BFF)
private val Shades = listOf(
    Color(0xFF2A2A2C), Color(0xFF1F4D2A), Color(0xFF2E7D3E), Color(0xFF4FBF5F), Color(0xFF9BE98A),
)

internal object HomeText {
    private val number = NumberFormat.getIntegerInstance(Locale.US)

    /** 1,490 */
    fun count(v: Double): String = number.format(v.roundToLong())
    fun count(v: Int): String = number.format(v)
    /** A total given in km, whole, in the person's distance unit: "1,466 km", "911 mi". */
    fun km(v: Double): String = "${count(Units.current.distanceOf(v * 1000))} ${Units.current.distanceLabel}"

    /** "Thu 2026-11-19" for "2026-11-19". */
    fun day(key: String): String = runCatching {
        RunText.day(LocalDate.parse(key).atTime(12, 0).atZone(FeedTime.hawaii).toEpochSecond().toDouble())
    }.getOrDefault(key)
}

@Composable
private fun Label(text: String) = Text(text.uppercase(), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.Bold)

/** The You page's home: nothing until summary.json is cached. */
@Composable
fun RiderHomePanel(openCalendar: () -> Unit, openAchievements: () -> Unit, openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val years = RiderHome.years(st.summary)
    val latest = years.firstOrNull() ?: return
    // The year shown; 0 for all time.
    var picked by rememberSaveable { mutableStateOf<Int?>(null) }
    val year = (picked ?: latest).takeIf { it != 0 }
    val t = RiderHome.totals(st.summary, year)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp)).padding(2.dp)) {
            listOf(latest to "$latest", 0 to "All time").forEach { (v, label) ->
                val on = (year ?: 0) == v
                Text(
                    label, textAlign = TextAlign.Center, fontSize = 13.sp,
                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (on) Color.White else Secondary,
                    modifier = Modifier.weight(1f).background(if (on) CardHigh else Color.Transparent, RoundedCornerShape(8.dp))
                        .clickable { picked = v }.padding(vertical = 6.dp),
                )
            }
        }
        GlanceRows(
            listOf(
                listOf("Runs" to HomeText.count(t.runs), "Distance" to HomeText.km(t.km), "Time" to "${HomeText.count(t.hours)} h"),
                listOf("On foil" to HomeText.km(t.foilKm), "Foil time" to "${HomeText.count(t.foilHours)} h", "Days out" to HomeText.count(t.days)),
            ),
        )
        Label("Calendar")
        Box(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openCalendar() }.padding(10.dp)) {
            HeatGrid(remember(st.summary) { RiderHome.recentWeeks(26, st.summary.days) })
        }
        Label(if (year == null) "Distance by year" else "Distance by month")
        Box(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
            DistanceBars(st.summary, year)
        }
        val records = st.achievements.flatMap { a -> a.records.map { a to it } }.take(2)
        if (records.isNotEmpty()) {
            Label("Latest achievements")
            records.forEach { (a, r) ->
                Row(
                    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openRun(a.runId) }
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            (if (r.holds) "🏆 " else "") + listOf(r.title, r.value).filter { it.isNotEmpty() }.joinToString(" · "),
                            fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text(listOfNotNull(RunText.day(a.start), r.was).joinToString(" · "), color = Secondary, fontSize = 12.sp)
                    }
                    Text("›", color = Secondary, fontSize = 18.sp)
                }
            }
            Text(
                "All achievements", color = androidx.compose.material3.MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                modifier = Modifier.fillMaxWidth().clickable { openAchievements() }.padding(vertical = 4.dp),
            )
        }
    }
}

/** Weeks as columns, Sunday at the top, brighter green for more km; tapping a day calls [tap] when given. */
@Composable
private fun HeatGrid(weeks: List<List<HomeCell?>>, selected: String? = null, tap: ((String) -> Unit)? = null) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        weeks.forEach { week ->
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                week.forEach { c ->
                    var m = Modifier.fillMaxWidth().aspectRatio(1f)
                    if (c != null) {
                        m = m.background(Shades[c.level.coerceIn(0, 4)], RoundedCornerShape(2.dp))
                        if (c.day == selected) m = m.border(1.5.dp, Color.White, RoundedCornerShape(2.dp))
                        if (tap != null) m = m.clickable { tap(c.day) }
                    }
                    Box(m)
                }
            }
        }
    }
}

/** km a month in one year (this month lighter), or km a year for all time. */
@Composable
private fun DistanceBars(summary: RiderSummary, year: Int?) {
    val now = Instant.now().atZone(FeedTime.hawaii).toLocalDate()
    val bars: List<Triple<String, Double, Boolean>> = if (year != null) {
        val letters = "JFMAMJJASOND"
        RiderHome.monthKm(summary, year).mapIndexed { i, km -> Triple(letters[i].toString(), km, now.year == year && now.monthValue == i + 1) }
    } else {
        RiderHome.yearKm(summary).map { (y, km) -> Triple("$y", km, false) }
    }
    val top = bars.maxOfOrNull { it.second }?.takeIf { it > 0 } ?: 1.0
    Column {
        Canvas(Modifier.fillMaxWidth().height(70.dp)) {
            val gap = 4.dp.toPx()
            val w = (size.width - gap * (bars.size - 1)) / bars.size
            bars.forEachIndexed { i, (_, km, cur) ->
                val h = (km / top * size.height).toFloat()
                drawRoundRect(
                    if (cur) Bar.copy(alpha = 0.55f) else Bar,
                    topLeft = Offset(i * (w + gap), size.height - h), size = Size(w, h), cornerRadius = CornerRadius(2.dp.toPx()),
                )
            }
        }
        Row(Modifier.fillMaxWidth().padding(top = 3.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            bars.forEach { (label, _, _) ->
                Text(label, color = Secondary, fontSize = 9.sp, textAlign = TextAlign.Center, modifier = Modifier.weight(1f), maxLines = 1)
            }
        }
    }
}

/** Every year a card, newest first, in two halves; tap a day for its runs. */
@Composable
fun CalendarScreen(openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val days = st.summary.days
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        selected?.let { day ->
            val runs = RiderHome.runsOn(st.runs, day)
            item { Label(HomeText.day(day)) }
            if (runs.isEmpty()) item { Text("No downwinds that day.", color = Secondary, fontSize = 13.sp) }
            items(runs, key = { "run-${it.id}" }) { r ->
                Row(
                    Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openRun(r.id) }
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("${r.startBeach} → ${r.endBeach}", fontWeight = FontWeight.SemiBold)
                        Text(
                            listOf(RunText.clock(r.start), Units.current.distanceKm(r.distanceKm, 1), RunText.duration(r.durationSec))
                                .joinToString(" · "),
                            color = Secondary, fontSize = 12.sp,
                        )
                    }
                    Text("›", color = Secondary, fontSize = 18.sp)
                }
            }
        }
        items(RiderHome.years(st.summary), key = { "year-$it" }) { y ->
            val t = RiderHome.totals(st.summary, y)
            Column(
                Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row {
                    Text("$y", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    Text("${HomeText.count(t.runs)} runs · ${HomeText.km(t.km)}", color = Secondary, fontSize = 12.sp)
                }
                RiderHome.halves(y, days).forEach { half ->
                    HeatGrid(half, selected) { d -> selected = if (selected == d) null else d }
                }
            }
        }
    }
}

/** A card a run, newest first, with what it set and the old mark; chips for the activity when there's more than one. */
@Composable
fun AchievementsScreen(openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val byId = remember(st.runs) { st.runs.associateBy { it.id } }
    fun slug(a: AchievementRun) = byId[a.runId]?.activity ?: Activity.DEFAULT
    val rank = { s: String -> Activity.builtIn.indexOfFirst { it.slug == s }.let { if (it < 0) Activity.builtIn.size else it } }
    val slugs = st.achievements.map(::slug).distinct().sortedWith(compareBy({ rank(it) }, { it }))
    var picked by rememberSaveable { mutableStateOf<String?>(null) }
    val shown = picked ?: slugs.firstOrNull()
    val list = st.achievements.filter { slugs.size <= 1 || slug(it) == shown }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (slugs.size > 1) item {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                slugs.forEach { s ->
                    val on = s == shown
                    Text(
                        Activity.builtIn.firstOrNull { it.slug == s }?.name ?: s, fontSize = 13.sp,
                        color = if (on) Color.White else Secondary,
                        modifier = Modifier.background(if (on) Bar else Card, RoundedCornerShape(14.dp)).clickable { picked = s }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    )
                }
            }
        }
        if (list.isEmpty()) item { Text("No achievements yet.", color = Secondary, fontSize = 14.sp) }
        items(list, key = { it.runId }) { a ->
            Column(
                Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openRun(a.runId) }.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        listOfNotNull(RunText.day(a.start), byId[a.runId]?.let { "${it.startBeach} → ${it.endBeach}" }).joinToString(" · "),
                        fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Text("›", color = Secondary, fontSize = 16.sp)
                }
                a.records.forEach { r ->
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text((if (r.holds) "🏆 " else "") + r.title, fontSize = 13.sp, modifier = Modifier.weight(1f))
                        Text(r.display, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (r.holds) Trophy else Color.White)
                        r.was?.let {
                            Spacer(Modifier.padding(start = 4.dp))
                            Text(it, fontSize = 11.sp, color = Secondary)
                        }
                    }
                    if (r.event && !r.note.isNullOrEmpty()) Text(r.note!!, fontSize = 11.sp, color = Secondary)
                }
            }
        }
    }
}
