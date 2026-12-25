package pro.downwind.phone

import android.graphics.Paint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import java.time.Instant
import java.time.ZoneId
import java.time.format.TextStyle
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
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

// Courses, opened from the You page, and a course's own page (dwp #138), as
// on iPhone (apps/apple/Phone/RunsTab.swift CoursesView, CourseView).

private val Best = Color(0xFFF5A524)

/** Each start → finish with a time: best, median and count. */
@Composable
fun CoursesScreen(open: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val courses = Courses.from(st.summary, st.runs)
    if (courses.isEmpty()) {
        Text("No course times yet.", color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        itemsIndexed(courses, key = { _, c -> c.name }) { _, c ->
            Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { open(c.name) }
                .padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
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

/** One course: best, median and count, a graph of every run by date, its runs fastest first. */
@Composable
fun CourseScreen(name: String, openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val c = Courses.from(st.summary, st.runs).firstOrNull { it.name == name }
    if (c == null) {
        Text("No course times.", color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            GlanceGrid(listOf("Best" to RunText.duration(c.best), "Median" to RunText.duration(c.median), "Runs" to "${c.runs.size}"))
        }
        if (c.runs.size > 1) item { Graph(c, openRun) }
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

/**
 * A dot a run by date, lower is faster, on an axis from just under the best
 * (Course.axis); slower runs sit on its top edge as triangles. The line is the
 * median of the last 15 runs. Tapping picks the nearest run for the row
 * below, which opens it.
 */
@Composable
private fun Graph(c: Course, openRun: (String) -> Unit) {
    val runs = c.byDate
    val ax = c.axis
    val best = c.runs.firstOrNull()?.id
    var picked by remember(c.name) { mutableStateOf(best) }
    val pick = runs.firstOrNull { it.id == picked } ?: c.runs[0]
    val trend = c.rollingMedian
    val over = runs.any { (it.courseSec ?: 0.0) > ax.hi }
    val t0 = runs.first().start
    val t1 = runs.last().start.let { if (it > t0) it else t0 + 1 }
    val ticks = remember(t0, t1) { monthTicks(t0, t1) }
    val density = LocalDensity.current
    val left = with(density) { 30.dp.toPx() }
    val bottom = with(density) { 18.dp.toPx() }
    val top = with(density) { 6.dp.toPx() }
    val label = remember(density) {
        Paint().apply { color = 0xFFAAAAAA.toInt(); textSize = with(density) { 10.sp.toPx() }; isAntiAlias = true }
    }
    val dot = Color(0xFF34C759)
    Column(Modifier.padding(vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Canvas(Modifier.fillMaxWidth().height(200.dp).pointerInput(runs, ax) {
            detectTapGestures { at ->
                val w = size.width - left
                val h = size.height - top - bottom
                picked = runs.minByOrNull { r ->
                    val x = left + ((r.start - t0) / (t1 - t0) * w).toFloat()
                    val y = top + ((ax.hi - min(r.courseSec ?: ax.hi, ax.hi)) / (ax.hi - ax.lo) * h).toFloat()
                    (x - at.x) * (x - at.x) + (y - at.y) * (y - at.y)
                }?.id
            }
        }) {
            val w = size.width - left
            val h = size.height - top - bottom
            fun x(t: Double) = left + ((t - t0) / (t1 - t0) * w).toFloat()
            fun y(s: Double) = top + ((ax.hi - min(s, ax.hi)) / (ax.hi - ax.lo) * h).toFloat()
            val nc = drawContext.canvas.nativeCanvas
            var m = ax.lo
            while (m <= ax.hi + 1) {
                drawLine(Color.White.copy(alpha = 0.12f), Offset(left, y(m)), Offset(size.width, y(m)))
                label.textAlign = Paint.Align.RIGHT
                nc.drawText("${(m / 60).roundToInt()}′", left - 5f, y(m) + label.textSize / 3, label)
                m += ax.step
            }
            label.textAlign = Paint.Align.CENTER
            ticks.forEach { (t, text) -> nc.drawText(text, x(t), size.height - 4f, label) }
            runs.forEach { r ->
                val s = r.courseSec ?: return@forEach
                if (r.id == best) return@forEach
                if (s > ax.hi) {
                    val cx = x(r.start); val cy = y(s)
                    drawPath(Path().apply { moveTo(cx - 4f, cy + 4f); lineTo(cx, cy - 3f); lineTo(cx + 4f, cy + 4f); close() }, dot.copy(alpha = 0.6f))
                } else drawCircle(dot.copy(alpha = 0.55f), 3.dp.toPx(), Offset(x(r.start), y(s)))
            }
            if (trend.isNotEmpty()) {
                val line = Path()
                // Steps, as on iPhone: level until the next run changes it.
                trend.forEachIndexed { i, (r, sec) ->
                    if (i == 0) line.moveTo(x(r.start), y(sec))
                    else {
                        line.lineTo(x(r.start), y(trend[i - 1].second))
                        line.lineTo(x(r.start), y(sec))
                    }
                }
                drawPath(line, Color(0xFF30A14E), style = Stroke(2.dp.toPx()))
            }
            runs.firstOrNull { it.id == best }?.let { r ->
                val o = Offset(x(r.start), y(r.courseSec ?: 0.0))
                drawCircle(Best, 6.dp.toPx(), o, style = Stroke(2.dp.toPx()))
                drawCircle(Best, 4.dp.toPx(), o)
            }
            if (pick.id != best) drawCircle(Color.White, 6.dp.toPx(), Offset(x(pick.start), y(pick.courseSec ?: ax.hi)), style = Stroke(2.dp.toPx()))
        }
        Text("Each dot is a run. Lower is faster. Line: median of the last 15 runs." +
            (if (over) " Slower than ${(ax.hi / 60).roundToInt()} min sits on the top edge." else ""), color = Secondary, fontSize = 11.sp)
        Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable { openRun(pick.id) }
            .padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(9.dp).background(if (pick.id == best) Best else dot, CircleShape))
            Text(listOfNotNull(if (pick.id == best) "Best" else null, RunText.day(pick.start), pick.foil ?: pick.board).joinToString(" · "),
                fontSize = 13.sp, maxLines = 1, modifier = Modifier.weight(1f).padding(start = 8.dp))
            Text(RunText.duration(pick.courseSec ?: 0.0), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            Text(" ›", color = Secondary)
        }
    }
}

/** The first of every third month (January shows its year) between two epoch seconds. */
private fun monthTicks(t0: Double, t1: Double): List<Pair<Double, String>> {
    val zone = ZoneId.systemDefault()
    var d = Instant.ofEpochSecond(t0.toLong()).atZone(zone).toLocalDate().withDayOfMonth(1).plusMonths(1)
    val out = mutableListOf<Pair<Double, String>>()
    while (true) {
        val t = d.atStartOfDay(zone).toEpochSecond().toDouble()
        if (t >= t1) break
        if ((d.monthValue - 1) % 3 == 0)
            out += t to (if (d.monthValue == 1) "${d.year}" else d.month.getDisplayName(TextStyle.SHORT, Locale.getDefault()))
        d = d.plusMonths(1)
    }
    return out
}
