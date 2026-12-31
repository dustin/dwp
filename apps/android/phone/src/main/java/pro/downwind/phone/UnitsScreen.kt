package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Units

private val ROWS = listOf(
    "wind" to "Wind", "speed" to "Speed", "distance" to "Distance", "height" to "Waves and tides",
    "temperature" to "Temperature", "clock" to "Clock", "date" to "Dates",
)

/** One line for You: "kn · km/h · km · ft · °C · 24-hour · 2026-12-31". */
fun unitsSummary(u: Units): String =
    listOf(u.windLabel, u.speedLabel, u.distanceLabel, u.heightLabel, u.temperatureLabel,
        Units.NAMES.getValue("clock").getValue(u.clock), Units.NAMES.getValue("date").getValue(u.date))
        .joinToString(" · ")

/**
 * You → Units (dwp #255, like apps/apple/Phone/UnitsView.swift): how
 * numbers read for you, on this phone, your watch and downwind.pro once
 * you're signed in there. Each kind's choices in a row; a preview of them
 * at the top. Best km is always a kilometer.
 */
@Composable
fun UnitsScreen() {
    val runs = Runs.get(LocalContext.current)
    val u by runs.units.collectAsState()
    val t = 1798763400.0 // 2026-12-31 14:30 in Hawaii
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Kihei ${u.wind(18.0, 24.0, 345.0)}", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text("${u.distance(9800.0)} · ${u.speed(13.2)} · pace ${u.pace(13.2)} · best km 3:41", fontSize = 14.sp)
            Text("Water ${u.temperature(24.8)} · swell ${u.height(4.5)}", fontSize = 14.sp)
            Text("${u.date(t)} ${u.clock(t)}", fontSize = 14.sp, color = Secondary)
        }
        ROWS.forEach { (kind, label) ->
            Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Units.CHOICES.getValue(kind).forEach { v ->
                        val on = u[kind] == v
                        Text(
                            Units.NAMES.getValue(kind).getValue(v), fontSize = 14.sp,
                            color = if (on) Color.White else MaterialTheme.colorScheme.primary,
                            modifier = Modifier
                                .background(if (on) Color(0xFF0A84FF) else Color(0x22FFFFFF), RoundedCornerShape(8.dp))
                                .clickable { runs.setUnits(u.with(kind, v)) }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        )
                    }
                }
            }
        }
        Text(
            "Kept for you on this phone, your watch and downwind.pro once you're signed in there. Best km is always a kilometer.",
            color = Secondary, fontSize = 12.sp,
        )
        if (!u.isDefault) {
            Text(
                "Back to the usual units", color = MaterialTheme.colorScheme.primary, fontSize = 16.sp,
                modifier = Modifier.fillMaxWidth().clickable { runs.setUnits(Units()) }.padding(vertical = 4.dp),
            )
        }
    }
}
