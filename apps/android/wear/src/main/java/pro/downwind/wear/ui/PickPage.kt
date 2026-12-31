package pro.downwind.wear.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.ScalingLazyListScope
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.compose.ui.graphics.Color
import androidx.wear.compose.material.Chip
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.Text
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.ForecastHour
import pro.downwind.wear.feed.Pick
import pro.downwind.wear.feed.PickOption
import pro.downwind.wear.feed.Counts
import pro.downwind.wear.feed.SurfAlert
import pro.downwind.wear.feed.kn
import pro.downwind.wear.feed.windUnit
import java.time.Instant

/**
 * Today's pick, as the hub's card shows it: the spot, its rideable window,
 * the peak, a strip of the hours left today, and the other spot's window.
 * The app opens on it; Start run is at the bottom. Mirrors apps/apple/Shared/PickView.swift.
 */
@Composable
fun PickPage(
    pick: Pick?, hours: List<ForecastHour>, counts: Counts?, now: Instant, status: FetchStatus, alerts: List<SurfAlert>,
    onStart: () -> Unit,
    /** Under Start run: the Conditions and Buoys buttons. */
    more: ScalingLazyListScope.() -> Unit = {},
) = WithStatus(status) {
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 28.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item {
            Column(
                Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Text("TODAY'S PICK", color = Secondary, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                if (pick != null) Text("as of ${FeedTime.clock(pick.stamp)}", color = Secondary, fontSize = 10.sp)
                val w = pick?.window
                val label = pick?.label
                when {
                    pick != null && w != null && label != null -> {
                        Text(label, fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
                        Text("${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text("~${kn(w.peak)} ${windUnit()}${pick.peakDir?.let { " $it°" } ?: ""}", fontSize = 12.sp)
                            ClassBadge(pick.peakClass)
                        }
                        if (hours.isNotEmpty()) ClassStrip(hours)
                        pick.surf?.takeIf { it.isNotEmpty() }?.let { SurfLine("⚠ ${it.joinToString(", ")} here too") }
                        pick.others.forEach { OtherLine(it) }
                    }
                    pick != null -> {
                        Text(
                            if (pick.dark) "Dark, see you tomorrow" else "Nothing looks rideable today",
                            fontSize = 16.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
                        )
                        pick.others.forEach { OtherLine(it) }
                    }
                    else -> Text("No forecast for today yet", color = Secondary, fontSize = 12.sp)
                }
            }
        }
        if (alerts.isNotEmpty()) item { AlertLines(alerts, now) }
        val spot = pick?.spot
        val w = pick?.window
        if (spot != null && w != null) {
            item { RunCard(spot, counts, FeedTime.clock(w.from), now) }
        }
        item {
            Chip(
                onClick = onStart,
                label = { Text("Start run", fontWeight = FontWeight.SemiBold) },
                colors = ChipDefaults.primaryChipColors(backgroundColor = Color(0xFF2EA043), contentColor = Color.Black),
            )
        }
        more()
    }
}

@Composable
private fun OtherLine(o: PickOption) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        val w = o.window
        Text(
            if (w != null) "${o.label} ${FeedTime.clock(w.from)}–${FeedTime.clock(w.to)}, ~${kn(w.peak)} ${windUnit()}" else "${o.label}: not rideable",
            color = Secondary, fontSize = 12.sp, textAlign = TextAlign.Center,
        )
        o.surf?.takeIf { it.isNotEmpty() }?.let { SurfLine("⚠ ${o.label} has a ${it.joinToString(", ")}") }
    }
}

/** A surf alert on a spot's shores (summary pick `surf`). */
@Composable
private fun SurfLine(text: String) =
    Text(text, color = Color(0xFFF59E0B), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
