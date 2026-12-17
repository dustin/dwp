package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.record.RunPrefs

/**
 * Rider colors (like apps/apple/Phone/RiderColorsEditor.swift): who's who at
 * a glance on the watch radar, the Near field, Who's out and the live map.
 * Tap a rider for the colors. Sent to the watch with the run screen. The
 * riders in this phone's crews come first, under a heading of their own;
 * everyone else after.
 */
@Composable
fun RiderColorsScreen() {
    val picks by RunPrefs.riderColors.collectAsState()
    val known by LiveAlerts.riders.collectAsState()
    val crews by LiveAlerts.crews.collectAsState()
    var open by remember { mutableStateOf<String?>(null) }
    val added = remember { mutableStateListOf<String>() }
    var name by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        LiveAlerts.loadRiders()
        LiveAlerts.loadCrews()
    }
    // everyone in a real crew this phone's rider is in (themselves too)
    val crewRiders = crews.filter { it.real }.flatMap { it.riders }.map { it.lowercase() }.toSortedSet().toList()
    val riders = (known.map { it.lowercase() } + picks.keys + added + crewRiders).toSortedSet().toList()
    val others = riders.filter { it !in crewRiders }
    fun add() {
        val n = name.trim().lowercase()
        if (n.isEmpty()) return
        if (n !in riders) added.add(n)
        name = ""
        open = n
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (crewRiders.isNotEmpty()) {
            item(key = "crews") { Heading("YOUR CREWS") }
            items(crewRiders, key = { "crew:$it" }) { r -> RiderRow(r, picks, open == r) { open = if (open == r) null else r } }
            item(key = "others") { Heading("EVERYONE ELSE") }
        }
        items(others, key = { it }) { r -> RiderRow(r, picks, open == r) { open = if (open == r) null else r } }
        item(key = "add") {
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(name, { name = it }, Modifier.weight(1f), singleLine = true,
                    placeholder = { Text("Add a rider by name…") })
                TextButton(onClick = ::add, enabled = name.isNotBlank()) { Text("Add") }
            }
        }
        item(key = "note") {
            Text(
                "Used on the watch radar, the Near field, Who's out and the live map. Anyone asking for help is always red.",
                fontSize = 13.sp, color = Secondary,
            )
        }
    }
}

/** A section's heading, as the You page's. */
@Composable
private fun Heading(text: String) =
    Text(text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary, modifier = Modifier.padding(top = 8.dp))

/** One rider: their color, and the swatches when open. */
@Composable
private fun RiderRow(r: String, picks: Map<String, String>, isOpen: Boolean, toggle: () -> Unit) {
    val hue = RiderHue.of(r, picks)
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable { toggle() },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(Modifier.size(22.dp).background(RiderColor.of(r), CircleShape))
            Text(r.replaceFirstChar { it.uppercase() }, fontSize = 16.sp, modifier = Modifier.weight(1f))
            Text(hue?.label ?: "Auto", fontSize = 14.sp, color = Secondary)
        }
        if (isOpen) Swatches(r, hue)
    }
}

/** The nine colors and Auto (the one from their name), five to a row. */
@Composable
private fun Swatches(rider: String, picked: RiderHue?) {
    val all: List<RiderHue?> = RiderHue.entries + null
    Column(Modifier.padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        all.chunked(5).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                row.forEach { h ->
                    val c = h?.let { Color(it.argb) } ?: RiderColor.auto(rider)
                    Box(
                        Modifier.size(44.dp)
                            .border(3.dp, if (picked == h) Color.White else Color.Transparent, CircleShape)
                            .padding(5.dp)
                            .background(c, CircleShape)
                            .clickable { RunPrefs.setRiderColor(rider, h) },
                        contentAlignment = Alignment.Center,
                    ) {
                        if (h == null) Text("Auto", fontSize = 10.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                    }
                }
            }
        }
    }
}
