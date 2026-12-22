package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.Course
import pro.downwind.wear.feed.Courses

// Courses on the You page and a course's own page (dwp #138), as on iPhone
// (apps/apple/Phone/RunsTab.swift CoursesSection, CourseView).

private val Best = Color(0xFFF5A524)

/** Each start → finish with a time: best, median and count. Nothing when there's none. */
@Composable
fun CoursesPanel(open: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val courses = Courses.from(st.runs)
    if (courses.isEmpty()) return
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(14.dp)).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("COURSES", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
        courses.forEach { c ->
            Row(Modifier.fillMaxWidth().clickable { open(c.name) }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(c.name, fontWeight = FontWeight.SemiBold)
                    Text(listOfNotNull(if (c.runs.size == 1) "1 run" else "${c.runs.size} runs",
                        c.last?.let { "last ${RunText.day(it)}" }).joinToString(" · "), color = Secondary, fontSize = 12.sp)
                }
                Column(horizontalAlignment = Alignment.End) {
                    Text(RunText.duration(c.best), color = Best, fontWeight = FontWeight.SemiBold)
                    Text("best · median ${RunText.duration(c.median)}", color = Secondary, fontSize = 11.sp)
                }
            }
        }
    }
}

/** One course: best, median and count, a bar a run oldest to newest (taller is faster), its runs fastest first. */
@Composable
fun CourseScreen(name: String, openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val c = Courses.from(st.runs).firstOrNull { it.name == name }
    if (c == null) {
        Text("No course times.", color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            GlanceGrid(listOf("Best" to RunText.duration(c.best), "Median" to RunText.duration(c.median), "Runs" to "${c.runs.size}"))
        }
        if (c.runs.size > 1) item { Bars(c) }
        item { SectionHeading("Fastest") }
        itemsIndexed(c.runs, key = { _, r -> r.id }) { i, r ->
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openRun(r.id) }
                .padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("${i + 1}. ${RunText.day(r.start)}", fontWeight = FontWeight.SemiBold)
                    Text(listOfNotNull(r.foil ?: r.board, RunText.wind(r)).joinToString(" · "), color = Secondary, fontSize = 12.sp)
                }
                Text(RunText.duration(r.courseSec ?: 0.0), fontWeight = FontWeight.SemiBold,
                    color = if (i == 0) Best else Color.White)
            }
        }
    }
}

@Composable
private fun Bars(c: Course) {
    val runs = c.runs.sortedBy { it.start }
    val secs = runs.mapNotNull { it.courseSec }
    val lo = secs.minOrNull() ?: 0.0
    val hi = secs.maxOrNull() ?: 1.0
    Column(Modifier.padding(vertical = 6.dp)) {
        Row(Modifier.fillMaxWidth().height(60.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.Bottom) {
            runs.forEach { r ->
                val s = r.courseSec ?: hi
                val f = (0.25 + 0.75 * (if (hi > lo) (hi - s) / (hi - lo) else 1.0)).toFloat()
                Box(Modifier.weight(1f).fillMaxHeight(f)
                    .background(if (s == lo) Best else Color(0xFF3B6E2C), RoundedCornerShape(topStart = 2.dp, topEnd = 2.dp)))
            }
        }
        Text("Every run, oldest to newest. Taller is faster.", color = Secondary, fontSize = 11.sp)
    }
}
