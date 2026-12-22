package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.RunDetail
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.record.Net
import java.util.Locale

// The run map's controls (dwp #142), as on iPhone (apps/apple/Phone/RunTrim.swift):
// one small column on the map, the same on the run page and full screen.
// The top button (expand, or full screen the whole run), layers (what's
// drawn over the track; the choices stick between runs), and the scissors
// for a run that has a trim: what it cut, Undo trim and Auto trim.

/** What's drawn over a run's track. */
enum class MapLayer(val title: String, val defaultOn: Boolean) {
    CALLOUTS("Callouts", true),
    FASTEST("Fastest km", true),
    COURSE("Course lines", true),
    LAND("Furthest from land", true),
    NEAREST_LAND("Nearest land", true),
    WIND("Wind", false),
    BUOY("Buoy swell", false),
    TRIMMED("Trimmed parts", true),
}

/** The layers as set now, kept between runs. */
object MapLayers {
    private const val PREFS = "runMap"
    private val on = mutableStateMapOf<MapLayer, Boolean>()
    private var loaded = false

    private fun load(context: Context) {
        if (loaded) return
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        MapLayer.entries.forEach { on[it] = p.getBoolean(it.name, it.defaultOn) }
        loaded = true
    }

    fun on(context: Context, l: MapLayer): Boolean {
        load(context)
        return on[l] ?: l.defaultOn
    }

    fun set(context: Context, l: MapLayer, v: Boolean) {
        load(context)
        on[l] = v
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(l.name, v).apply()
    }
}

/** The layers' state for drawing: reads that recompose when they change. */
@Composable
fun layerOn(l: MapLayer): Boolean = MapLayers.on(LocalContext.current, l)

/** The column of map buttons; layers lists only the ones this map can draw. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MapControls(
    top: String, topLabel: String, onTop: () -> Unit, layers: List<MapLayer>, run: RunSummary,
    trim: RunDetail.Trim?, modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    var sheet by remember { mutableStateOf(false) }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        ControlButton(topLabel, onTop) { Text(top, color = Color.White, fontSize = 17.sp) }
        if (layers.isNotEmpty()) {
            Box {
                ControlButton("Map layers", { menu = true }) { LayersIcon() }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    layers.forEach { l ->
                        val v = layerOn(l)
                        Row(Modifier.width(210.dp).clickable { MapLayers.set(context, l, !v) }
                            .padding(horizontal = 14.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(l.title, Modifier.weight(1f))
                            Switch(checked = v, onCheckedChange = { MapLayers.set(context, l, it) })
                        }
                    }
                }
            }
        }
        if (trim != null) {
            Box {
                ControlButton(if (trim.trimmed) "Trimmed ${RunText.duration(trim.seconds)}" else "Trim", { sheet = true }) {
                    // Text presentation, not the emoji.
                    Text("\u2702\uFE0E", color = Color.White, fontSize = 17.sp)
                }
                if (trim.trimmed) {
                    Text(RunText.duration(trim.seconds), color = Color.Black, fontSize = 9.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.align(Alignment.TopEnd).offset(x = 10.dp, y = (-7).dp)
                            .background(Color(0xFFF5A524), RoundedCornerShape(7.dp)).padding(horizontal = 4.dp))
                }
            }
        }
    }
    if (sheet && trim != null) {
        ModalBottomSheet(onDismissRequest = { sheet = false }) {
            TrimSheet(run, trim) {
                sheet = false
                TrimSent.at = System.currentTimeMillis()
            }
        }
    }
}

@Composable
private fun ControlButton(label: String, onClick: () -> Unit, content: @Composable () -> Unit) {
    Box(Modifier.size(34.dp).background(Color(0xC7141416), RoundedCornerShape(9.dp)).clickable(onClickLabel = label) { onClick() },
        contentAlignment = Alignment.Center) { content() }
}

/** Three stacked sheets, the layers icon. */
@Composable
private fun LayersIcon() {
    Canvas(Modifier.size(18.dp)) {
        val w = size.width
        val h = size.height
        for (i in 2 downTo 0) {
            val y = h * (0.3f + i * 0.2f)
            val p = Path().apply {
                moveTo(w * 0.5f, y - h * 0.18f)
                lineTo(w * 0.95f, y)
                lineTo(w * 0.5f, y + h * 0.18f)
                lineTo(w * 0.05f, y)
                close()
            }
            drawPath(p, Color(0xFF141416))
            drawPath(p, Color.White, style = Stroke(width = 1.6.dp.toPx()))
        }
    }
}

/** When a trim change was last asked for, so open run pages look for it. */
object TrimSent {
    var at by mutableLongStateOf(0L)
}

/**
 * Bumps while the bot redoes and republishes a run after a trim change (a
 * minute or two), for reloading the run's files.
 */
@Composable
fun trimReload(): Int {
    var tick by remember { mutableIntStateOf(0) }
    val at = TrimSent.at
    LaunchedEffect(at) {
        if (at == 0L) return@LaunchedEffect
        for (wait in listOf(60, 60, 120, 240)) {
            delay(wait * 1000L)
            tick++
        }
    }
    return tick
}

/** The scissors' sheet: what the trim cut and why, Undo trim and Auto trim. */
@Composable
private fun TrimSheet(run: RunSummary, trim: RunDetail.Trim, sent: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var sending by remember { mutableStateOf<String?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    fun line(end: String, cut: RunDetail.Trim.Cut, beach: String): String? {
        if (cut.points.isEmpty()) return null
        val how = if (trim.auto) ", on land at $beach (automatic)" else " (by hand)"
        return "$end: ${RunText.duration(cut.seconds)} cut$how"
    }
    Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(if (trim.trimmed) "Trimmed ${RunText.duration(trim.seconds)} · ${String.format(Locale.US, "%.2f km", trim.distance / 1000)}"
             else "Not trimmed", fontSize = 19.sp, fontWeight = FontWeight.Bold)
        line("Start", trim.head, run.startBeach)?.let { Text(it, color = Secondary, fontSize = 14.sp) }
        line("Finish", trim.tail, run.endBeach)?.let { Text(it, color = Secondary, fontSize = 14.sp) }
        Text(if (trim.trimmed) "Stats, splits and segments leave the trimmed parts out."
             else "The whole run counts. Auto trim cuts where it starts or ends on land.", color = Secondary, fontSize = 14.sp)
        val actions = listOfNotNull(if (trim.trimmed) "undo" to "Undo trim" else null, "auto" to "Auto trim")
        actions.forEach { (action, title) ->
            Box(Modifier.fillMaxWidth().background(Color(0xFF2C2C2E), RoundedCornerShape(10.dp))
                .clickable(enabled = sending == null) {
                    sending = action
                    scope.launch {
                        val ok = RunTrimApi.send(context, run.id, action)
                        sending = null
                        if (ok) sent() else problem = "Couldn't reach downwind.pro. Try again in a bit."
                    }
                }
                .padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
                if (sending == action) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Text(title, fontWeight = FontWeight.SemiBold)
            }
        }
        Text(problem ?: "Takes a minute or two to show.", color = Secondary, fontSize = 12.sp)
        Spacer(Modifier.size(4.dp))
    }
}

/**
 * POST /app/trim: ask for the run's trim to be undone ("undo") or redone
 * ("auto"). The bot does it and republishes; the run page sees it when its
 * run.json changes.
 */
object RunTrimApi {
    private const val TIMEOUT = 10_000

    /** false: not sent (no link, no network, or refused). */
    suspend fun send(context: Context, run: String, action: String): Boolean {
        val signer = Runs.get(context).signer() ?: return false
        val body = buildJsonObject {
            put("key", signer.publicKey)
            put("run", run)
            put("action", action)
        }.toString().toByteArray()
        return Net.post(AppApi.app("trim"), body, signer.sign(body), TIMEOUT)?.status == 200
    }
}
