package pro.downwind.phone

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
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.Edit
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.TrackPoint

// A run's top speed as a GPS glitch from the phone (dwp #130), as on iPhone
// (apps/apple/Phone/RunGlitch.swift) and the site's Edit ▸ Top speed (#112):
// drop the reading the top speed is, so the next fastest counts, or put
// every dropped reading back. Queued edits (Edits.kt); the bot does them and republishes; the run page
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
    val reading = remember(recorded, run.maxSpeedKmh) { topReading(recorded, run.maxSpeedKmh) }

    @Composable
    fun action(title: String, send: () -> Unit) {
        Box(Modifier.fillMaxWidth().background(Color(0xFF2C2C2E), RoundedCornerShape(10.dp))
            .clickable { send(); sent() }
            .padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
            Text(title, fontWeight = FontWeight.SemiBold)
        }
    }

    Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val speed = reading?.speed
        if (reading != null && speed != null) {
            Text("Top speed ${RunText.speed(speed)}", fontSize = 19.sp, fontWeight = FontWeight.Bold)
            Text("At ${RunText.clockSeconds(reading.t)}. If that's a GPS glitch, drop it and the next fastest reading counts.",
                color = Secondary, fontSize = 14.sp)
            action("Drop the ${RunText.speed(speed)} reading") { RunGlitchApi.drop(run.id, reading.t) }
        } else {
            Text("Top speed", fontSize = 19.sp, fontWeight = FontWeight.Bold)
            Text("This run has no speeds to fix.", color = Secondary, fontSize = 14.sp)
        }
        if (dropped.isNotEmpty()) {
            Text("Already dropped: " + dropped.filter { it.size >= 2 }
                .joinToString(", ") { "${RunText.speed(it[1])} at ${RunText.clockSeconds(it[0])}" },
                color = Secondary, fontSize = 14.sp)
            action(if (dropped.size == 1) "Put it back" else "Put them back") { RunGlitchApi.restore(run.id, dropped) }
        }
        Text("Takes a minute or two to show once it's sent.", color = Secondary, fontSize = 12.sp)
        Spacer(Modifier.size(4.dp))
    }
}

/**
 * Leave a reading out of the top speed, or put back the dropped ones: queued
 * glitch Edits (Edits.kt, dwp #175), one per reading, so each is the same
 * however often it's sent.
 */
object RunGlitchApi {
    fun drop(run: String, at: Double) = EditQueue.add(listOf(Edit.glitch(run, at, true)))

    fun restore(run: String, dropped: List<List<Double>>) =
        EditQueue.add(dropped.mapNotNull { it.firstOrNull() }.map { Edit.glitch(run, it, false) })
}
