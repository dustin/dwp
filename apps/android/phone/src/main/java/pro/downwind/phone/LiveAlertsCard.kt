package pro.downwind.phone

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Asks

/** "Notify me" on the You page, like apps/apple/Phone/LiveAlertsView.swift. */
@Composable
fun LiveAlertsCard() {
    val context = LocalContext.current
    val p by LiveAlerts.prefs.collectAsState()
    val denied by LiveAlerts.denied.collectAsState()
    val riders by LiveAlerts.riders.collectAsState()
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { LiveAlerts.refresh() }
    fun set(f: (LiveAlerts.Prefs) -> LiveAlerts.Prefs) {
        val was = LiveAlerts.prefs.value.on
        LiveAlerts.update(f)
        // Ask only when a switch is turned on.
        if (!was && LiveAlerts.prefs.value.on && Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            ask.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    LaunchedEffect(p.follows, p.everyone) { if (p.follows && !p.everyone) LiveAlerts.loadRiders() }

    Text("NOTIFY ME", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
    Toggle("When someone says they're going", p.going) { v -> set { it.copy(going = v) } }
    Toggle("When someone starts a run", p.started) { v -> set { it.copy(started = v) } }
    Toggle("When they finish", p.ended) { v -> set { it.copy(ended = v) } }
    // When they're nearly there (#75): a bell per rider, in a list that opens here.
    var nearly by remember { mutableStateOf(false) }
    val list by Asks.list.collectAsState()
    val asked = list.filter { it.every || it.day == Asks.today() }
    Row(
        Modifier.fillMaxWidth().clickable { nearly = !nearly; if (nearly) LiveAlerts.loadRiders() }.padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("When they're nearly there", fontSize = 15.sp, modifier = Modifier.weight(1f))
        Text(
            if (asked.isEmpty()) "Nobody" else asked.joinToString(", ") { a -> a.rider.replaceFirstChar { it.uppercase() } },
            fontSize = 15.sp, color = MaterialTheme.colorScheme.primary,
        )
    }
    if (nearly) {
        val choices = (riders + list.map { it.rider }).toSortedSet().toList()
        if (choices.isEmpty()) Text("Loading riders…", fontSize = 14.sp, color = Secondary)
        choices.forEach { r ->
            Row(Modifier.fillMaxWidth().padding(start = 12.dp, top = 2.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(r.replaceFirstChar { it.uppercase() }, fontSize = 15.sp, modifier = Modifier.weight(1f))
                asked.firstOrNull { it.rider == r }?.let {
                    Text(it.label, fontSize = 13.sp, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(end = 8.dp))
                }
                ArrivalBell(r)
            }
        }
        Text(
            "Only you are told. It needs a destination set on the run. \"Today\" is once for each time, and ends at midnight. Your phone and watch share this list.",
            fontSize = 12.sp, color = Secondary, modifier = Modifier.padding(start = 12.dp, bottom = 6.dp),
        )
    }
    if (p.follows) {
        Toggle("Everyone", p.everyone) { v -> set { it.copy(everyone = v) } }
        if (!p.everyone) {
            // The published riders, plus any picked before (so one can be unpicked).
            val choices = (riders + p.riders).toSortedSet().toList()
            if (choices.isEmpty()) Text("Loading riders…", fontSize = 14.sp, color = Secondary)
            choices.forEach { r ->
                Toggle(r.replaceFirstChar { it.uppercase() }, r in p.riders, indent = true) { on ->
                    set { it.copy(riders = (if (on) it.riders + r else it.riders - r).toSortedSet().toList()) }
                }
            }
        }
        Toggle("Replays too", p.replays) { v -> set { it.copy(replays = v) } }
        Toggle("Unknown riders too", p.guests) { v -> set { it.copy(guests = v) } }
    }
    if (p.on) {
        if (denied) {
            Text(
                "Notifications are off for Downwind Pro. Turn them on in Settings.",
                fontSize = 13.sp, color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.clickable {
                    runCatching {
                        context.startActivity(
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName),
                        )
                    }
                },
            )
        }
    }
}

@Composable
private fun Toggle(label: String, on: Boolean, indent: Boolean = false, set: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { set(!on) }.padding(start = if (indent) 12.dp else 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Switch(checked = on, onCheckedChange = set)
    }
}
