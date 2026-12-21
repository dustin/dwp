package pro.downwind.phone

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.feed.WindClass
import pro.downwind.wear.feed.argbOrGrey
import pro.downwind.wear.record.RunPrefs

// Small views the screens share, matching the watches' parts
// (apps/android/wear/.../ui/Parts.kt, apps/apple/DwpFeed/Sources/DwpUI/Parts.swift).
// The app is dark, like the watches, so the class colors read the same.

val Secondary = Color(0xFFAAAAAA)
val Card = Color(0xFF1C1C1E)
val CardHigh = Color(0xFF2C2C2E)
val LiveColor = Color(WindClass.GOOD.argb)
val OldColor = Color(WindClass.HARD.argb)
val BadColor = Color(WindClass.NOGO.argb)
val StartGreen = Color(0xFF2EA043)

fun classColor(c: WindClass?): Color = Color(c.argbOrGrey())

@Composable
fun DwpTheme(content: @Composable () -> Unit) = MaterialTheme(
    colorScheme = darkColorScheme(
        background = Color.Black,
        surface = Color.Black,
        surfaceContainer = Card,
        surfaceContainerHigh = CardHigh,
        primary = Color(0xFF64B5F6),
        onBackground = Color.White,
        onSurface = Color.White,
    ),
) {
    // Text and icons outside a Card or Surface take LocalContentColor, which
    // is black unless something sets it: white on black, everywhere.
    androidx.compose.material3.Surface(color = Color.Black, contentColor = Color.White, content = content)
}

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

/** A ring with an arrow pointing downwind: wind from `from` degrees blows toward from + 180. A tick marks north. */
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
        drawPath(path, color, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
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
        fontSize = 13.sp,
        fontWeight = FontWeight.Medium,
        color = Color.White,
        modifier = Modifier
            .background(color.copy(alpha = 0.25f), shape)
            .border(1.dp, color, shape)
            .padding(horizontal = 8.dp, vertical = 2.dp),
    )
}

/**
 * An arrow from here toward a rider, turned by the phone's compass when it
 * has one (else north-up, with an N). A dot when there's no bearing yet.
 */
@Composable
fun Pointer(bearing: Double?, heading: Double?, color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val s = size.minDimension
        val c = center
        drawCircle(Color.White.copy(alpha = 0.08f), radius = s / 2, center = c)
        if (bearing == null) {
            drawCircle(color, radius = s * 0.15f, center = c)
            return@Canvas
        }
        rotate(degrees = (bearing - (heading ?: 0.0)).toFloat(), pivot = c) {
            val w = s * 0.5f
            val h = s * 0.6f
            val top = c.y - h / 2
            drawPath(
                Path().apply {
                    moveTo(c.x, top)
                    lineTo(c.x + w / 2, top + h)
                    lineTo(c.x, top + h * 0.72f)
                    lineTo(c.x - w / 2, top + h)
                    close()
                },
                color,
            )
        }
    }
}

/** A color per rider, from the name, so they keep it (the iPhone's RiderColor). */
object RiderColor {
    private val palette = listOf(
        Color(0xFF0A84FF), Color(0xFFE8743B), Color(0xFF30D158), Color(0xFFBF5AF2),
        Color(0xFFFF375F), Color(0xFF40C8E0), Color(0xFFFFD60A),
    )

    /** The color picked for them (Rider colors), else the one from the name. */
    fun of(rider: String): Color = RiderHue.of(rider, RunPrefs.riderColors.value)?.let { Color(it.argb) } ?: auto(rider)

    fun auto(rider: String): Color = palette[rider.fold(0) { acc, c -> (acc * 31 + c.code) % 1009 } % palette.size]
}
