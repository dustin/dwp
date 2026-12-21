package pro.downwind.wear.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import java.time.Instant
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import pro.downwind.wear.feed.WindClass
import pro.downwind.wear.feed.argbOrGrey

// Small views the pages share, matching apps/apple/DwpFeed/Sources/DwpUI/Parts.swift.

val Secondary = Color(0xFFAAAAAA)
val LiveColor = Color(WindClass.GOOD.argb)
val OldColor = Color(WindClass.HARD.argb)
val BadColor = Color(WindClass.NOGO.argb)

fun classColor(c: WindClass?): Color = Color(c.argbOrGrey())

/** An arrow pointing up in a w×h box centered on c; rotate it to its heading. */
fun arrowPath(c: Offset, w: Float, h: Float): Path {
    val x = c.x - w / 2
    val y = c.y - h / 2
    return Path().apply {
        moveTo(x + w / 2, y)
        lineTo(x + w, y + h * 0.45f)
        lineTo(x + w * 0.62f, y + h * 0.45f)
        lineTo(x + w * 0.62f, y + h)
        lineTo(x + w * 0.38f, y + h)
        lineTo(x + w * 0.38f, y + h * 0.45f)
        lineTo(x, y + h * 0.45f)
        close()
    }
}

/**
 * A ring with an arrow pointing downwind: wind from `from` degrees blows
 * toward from + 180. A tick marks north.
 */
@Composable
fun WindDial(from: Int?, color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val s = size.minDimension
        val c = center
        drawCircle(Secondary.copy(alpha = 0.5f), radius = s / 2 - 1f, center = c, style = Stroke(1.dp.toPx()))
        drawLine(Secondary, Offset(c.x, c.y - s * 0.5f), Offset(c.x, c.y - s * 0.38f), strokeWidth = 1.5.dp.toPx())
        if (from != null) {
            rotate(degrees = (from + 180).toFloat(), pivot = c) {
                drawPath(arrowPath(c, s * 0.34f, s * 0.62f), color)
            }
        }
    }
}

/** A line through the values (null = gap), scaled to its own range. */
@Composable
fun Sparkline(values: List<Double?>, color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val vs = values.filterNotNull()
        if (vs.isEmpty()) return@Canvas
        val lo = vs.min() - 1
        val hi = vs.max() + 1
        val n = maxOf(1, values.size - 1)
        val path = Path()
        var pen = false
        values.forEachIndexed { i, v ->
            if (v == null) {
                pen = false
            } else {
                val x = size.width * i / n
                val y = size.height * (1 - ((v - lo) / (hi - lo)).toFloat())
                if (pen) path.lineTo(x, y) else path.moveTo(x, y)
                pen = true
            }
        }
        drawPath(path, color, style = Stroke(1.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/** "good" in a tinted capsule. */
@Composable
fun ClassBadge(c: WindClass?) {
    if (c == null) return
    val color = classColor(c)
    val shape = RoundedCornerShape(50)
    Text(
        c.label,
        fontSize = 11.sp,
        modifier = Modifier
            .background(color.copy(alpha = 0.25f), shape)
            .border(1.dp, color, shape)
            .padding(horizontal = 6.dp, vertical = 1.dp),
    )
}

/**
 * The time, for ages ("4 min ago"), ticking every [everyMs] while this is
 * composed and the app is on screen, and read afresh on every return. One per
 * page, so a tick redraws only that page, not the whole pager.
 */
@Composable
fun rememberNow(everyMs: Long = 10_000): Instant {
    var now by remember { mutableStateOf(Instant.now()) }
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(owner, everyMs) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (true) {
                now = Instant.now()
                delay(everyMs)
            }
        }
    }
    return now
}
