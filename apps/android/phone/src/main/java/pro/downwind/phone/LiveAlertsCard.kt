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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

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
    LaunchedEffect(p.on, p.everyone) { if (p.on && !p.everyone) LiveAlerts.loadRiders() }

    Text("NOTIFY ME", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Secondary)
    Toggle("When someone says they're going", p.going) { v -> set { it.copy(going = v) } }
    Toggle("When someone starts a run", p.started) { v -> set { it.copy(started = v) } }
    Toggle("When they finish", p.ended) { v -> set { it.copy(ended = v) } }
    // When they're nearly there (#67): a tap steps through the choices.
    val steps = listOf(0, 5, 10, 15, 20, 30)
    Row(
        Modifier.fillMaxWidth().clickable { set { it.copy(arriving = steps[(steps.indexOf(it.arriving) + 1) % steps.size]) } }
            .padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("When they're nearly there", fontSize = 15.sp, modifier = Modifier.weight(1f))
        Text(if (p.arriving == 0) "Off" else "${p.arriving} min out", fontSize = 15.sp, color = MaterialTheme.colorScheme.primary)
    }
    if (p.on) {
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
