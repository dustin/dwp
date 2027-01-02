package pro.downwind.wear.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.CompactChip
import androidx.wear.compose.material.Text
import pro.downwind.wear.Runs
import pro.downwind.wear.record.MotionCapture
import pro.downwind.wear.record.RunUploads
import pro.downwind.wear.feed.Account

/**
 * The name this watch goes by, on the last page, and the runs recorded here. Saving asks for it with the
 * next send; a room admin links it to that rider (the bot's !link), and
 * until then the status says it's waiting. The device id is what the bot's
 * !people shows. Nothing here waits on the network. Mirrors
 * apps/apple/Shared/AccountView.swift.
 */
@Composable
fun AccountPage() {
    val runs = Runs.get(LocalContext.current)
    val log by runs.log.collectAsState()
    val account = log.shownAccount
    var name by remember { mutableStateOf("") }
    // How I heard about downwind.pro: optional, sent with the name.
    var via by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { name = runs.log.value.shownAccount?.name ?: "" }
    val deviceId by produceState<String?>(null) { value = runs.deviceId() }
    // Asking for another name once linked takes two deliberate taps (Dustin, 2026-12-03).
    var changing by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    val linked = account?.takeIf { it.status == "linked" }?.name
    val save = { if (name.isNotBlank()) { runs.claim(name, via); changing = false } }
    val uploads by RunUploads.log.collectAsState()
    val notLinked by RunUploads.notLinkedUntil.collectAsState()
    LaunchedEffect(Unit) { RunUploads.kick() }
    val ctx = LocalContext.current
    var motion by remember { mutableStateOf(MotionCapture.enabled(ctx)) }

    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 28.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (linked != null && !changing) {
            item { Text("You're $linked", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center) }
            item {
                CompactChip(
                    onClick = { if (confirming) { confirming = false; name = ""; changing = true } else confirming = true },
                    label = { Text(if (confirming) "Ask for a new name" else "Not $linked?", fontSize = 12.sp) },
                    colors = ChipDefaults.secondaryChipColors(),
                )
            }
            if (confirming) item {
                Text("You stay $linked until a new name is approved.", fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center)
            }
        } else {
            item { Text("Your name", fontSize = 16.sp, fontWeight = FontWeight.SemiBold) }
            item {
                BasicTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    textStyle = TextStyle(color = Color.White, fontSize = 16.sp, textAlign = TextAlign.Center),
                    cursorBrush = SolidColor(Color.White),
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.None,
                        autoCorrectEnabled = false,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { save() }),
                    modifier = Modifier.fillMaxWidth()
                        .background(Color(0xFF222222), RoundedCornerShape(8.dp))
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    decorationBox = { inner ->
                        if (name.isEmpty()) Text("rider name", fontSize = 16.sp, color = Secondary)
                        inner()
                    },
                )
            }
            item {
                BasicTextField(
                    value = via,
                    onValueChange = { via = it },
                    singleLine = true,
                    textStyle = TextStyle(color = Color.White, fontSize = 12.sp, textAlign = TextAlign.Center),
                    cursorBrush = SolidColor(Color.White),
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        autoCorrectEnabled = true,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { save() }),
                    modifier = Modifier.fillMaxWidth()
                        .background(Color(0xFF222222), RoundedCornerShape(8.dp))
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                    decorationBox = { inner ->
                        if (via.isEmpty()) Text("how did you hear? (optional)", fontSize = 12.sp, color = Secondary)
                        inner()
                    },
                )
            }
            item {
                CompactChip(
                    onClick = { save() },
                    enabled = name.isNotBlank(),
                    label = { Text("Save", fontSize = 12.sp) },
                    colors = ChipDefaults.secondaryChipColors(),
                )
            }
            item {
                val shown = account?.name
                if (account != null && shown != null) {
                    Text(status(shown, account), fontSize = 12.sp, textAlign = TextAlign.Center)
                } else {
                    Text("Until a name is linked, your plans count anonymously.", fontSize = 12.sp, color = Secondary, textAlign = TextAlign.Center)
                }
            }
            if (changing) item {
                CompactChip(onClick = { changing = false }, label = { Text("Cancel", fontSize = 12.sp) }, colors = ChipDefaults.secondaryChipColors())
            }
        }
        deviceId?.let { id ->
            item { Text("Device ${id.take(8)}", fontSize = 11.sp, color = Secondary, fontFamily = FontFamily.Monospace) }
        }
        item { RecentRuns(uploads.uploads, notLinked > System.currentTimeMillis()) }
        // A test (dwp #253): the watch's motion during runs, about 20 MB an hour, to downwind.pro when it's on for you there.
        item {
            CompactChip(
                onClick = { motion = !motion; MotionCapture.setEnabled(ctx, motion) },
                label = { Text(if (motion) "Record motion: on" else "Record motion: off", fontSize = 12.sp) },
                colors = ChipDefaults.secondaryChipColors(),
            )
        }
        if (motion) item {
            Text("Test: saves the watch's motion during runs and sends it to downwind.pro, about 20 MB an hour.",
                fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center)
        }
    }
}

private fun status(name: String, a: Account): String = when (a.status) {
    "linked" -> "You're $name."
    "pending" -> "Asked to be $name; waiting for approval."
    "refused" -> "$name: ${a.why ?: "not approved"}. Email support@downwind.pro to sort it out."
    "expired" -> "Nobody answered about $name. Save to ask again."
    else -> "Asking to be $name…"
}
