package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.TrackPoint
import pro.downwind.wear.record.Net
import kotlin.math.roundToLong

// A run's top speed as a GPS glitch from the phone (dwp #130), as on iPhone
// (apps/apple/Phone/RunGlitch.swift) and the site's Edit ▸ Top speed (#112):
// drop the reading the top speed is, so the next fastest counts, or put
// every dropped reading back. The bot does it and republishes; the run page
// looks again the way it does after a trim (TrimSent).

/** The glitch sheet over the run page, from tapping Max. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GlitchSheetHost(run: RunSummary, recorded: List<TrackPoint>, dropped: List<List<Double>>, close: () -> Unit) {
    ModalBottomSheet(onDismissRequest = close) {
        GlitchSheet(run, recorded, dropped) {
            close()
            TrimSent.at = System.currentTimeMillis()
        }
    }
}

/** The reading the top speed is, as the site finds it (callouts.js): the fastest at or under the run's max. */
fun topReading(points: List<TrackPoint>, top: Double?): TrackPoint? {
    top ?: return null
    return points.filter { it.speed != null && it.speed!! <= top + 1e-6 }.maxByOrNull { it.speed!! }
}

@Composable
private fun GlitchSheet(run: RunSummary, recorded: List<TrackPoint>, dropped: List<List<Double>>, sent: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var sending by remember { mutableStateOf<String?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    val reading = remember(recorded, run.maxSpeedKmh) { topReading(recorded, run.maxSpeedKmh) }

    @Composable
    fun action(key: String, title: String, send: suspend () -> Boolean) {
        Box(Modifier.fillMaxWidth().background(Color(0xFF2C2C2E), RoundedCornerShape(10.dp))
            .clickable(enabled = sending == null) {
                sending = key
                scope.launch {
                    val ok = send()
                    sending = null
                    if (ok) sent() else problem = "Couldn't reach downwind.pro. Try again in a bit."
                }
            }
            .padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
            if (sending == key) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            else Text(title, fontWeight = FontWeight.SemiBold)
        }
    }

    Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val speed = reading?.speed
        if (reading != null && speed != null) {
            Text("Top speed ${RunText.speed(speed)}", fontSize = 19.sp, fontWeight = FontWeight.Bold)
            Text("At ${RunText.clockSeconds(reading.t)}. If that's a GPS glitch, drop it and the next fastest reading counts.",
                color = Secondary, fontSize = 14.sp)
            action("drop", "Drop the ${RunText.speed(speed)} reading") {
                RunGlitchApi.drop(context, run.id, reading.t.roundToLong())
            }
        } else {
            Text("Top speed", fontSize = 19.sp, fontWeight = FontWeight.Bold)
            Text("This run has no speeds to fix.", color = Secondary, fontSize = 14.sp)
        }
        if (dropped.isNotEmpty()) {
            Text("Already dropped: " + dropped.filter { it.size >= 2 }
                .joinToString(", ") { "${RunText.speed(it[1])} at ${RunText.clockSeconds(it[0])}" },
                color = Secondary, fontSize = 14.sp)
            action("restore", if (dropped.size == 1) "Put it back" else "Put them back") {
                RunGlitchApi.restore(context, run.id)
            }
        }
        Text(problem ?: "Takes a minute or two to show.", color = Secondary, fontSize = 12.sp)
        Spacer(Modifier.size(4.dp))
    }
}

/** POST /app/glitch: {run, action: "drop", at} or {run, action: "restore"}. */
object RunGlitchApi {
    private const val TIMEOUT = 10_000

    /** false: not sent (no link, no network, or refused). */
    suspend fun drop(context: Context, run: String, at: Long): Boolean = send(context, run, "drop", at)

    suspend fun restore(context: Context, run: String): Boolean = send(context, run, "restore", null)

    private suspend fun send(context: Context, run: String, action: String, at: Long?): Boolean {
        val signer = Runs.get(context).signer() ?: return false
        val body = buildJsonObject {
            put("key", signer.publicKey)
            put("run", run)
            put("action", action)
            if (at != null) put("at", at)
        }.toString().toByteArray()
        return Net.post(AppApi.app("glitch"), body, signer.sign(body), TIMEOUT)?.status == 200
    }
}
