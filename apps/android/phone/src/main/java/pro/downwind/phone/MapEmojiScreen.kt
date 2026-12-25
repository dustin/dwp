package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.MapEmoji
import pro.downwind.wear.record.RunPrefs
import java.text.BreakIterator

/**
 * You → Map emoji (like apps/apple/Phone/MapEmojiEditor.swift): the emoji
 * inside your dot on everyone's live map (mockup rider-emoji, Dustin
 * 2026-12-25). Suggestions, your initial for none, and a tile that opens the
 * keyboard for any other emoji. Sent to the watch; each live batch carries it.
 */
@Composable
fun MapEmojiScreen() {
    val log by Runs.get(LocalContext.current).log.collectAsState()
    val rider = linkedRider(log.account)
    val picked by RunPrefs.mapEmoji.collectAsState()
    var typing by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf("") }
    var refused by remember { mutableStateOf(false) }
    val initial = (rider ?: "?").take(1).uppercase()
    val other = picked != null && picked !in MapEmoji.SUGGESTIONS
    val focus = remember { FocusRequester() }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(
            Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                Modifier.size(34.dp).border(2.dp, Color.White, CircleShape).padding(2.dp).background(Color(0xFF0A84FF), CircleShape),
                contentAlignment = Alignment.Center,
            ) { Text(picked ?: initial, fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color.White) }
            Text("How others see you on live maps", fontSize = 15.sp)
        }
        val tiles: List<String?> = listOf(null) + MapEmoji.SUGGESTIONS
        Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            (tiles + listOf("+")).chunked(6).forEach { row ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    row.forEach { e ->
                        val on = if (e == "+") other else e == picked
                        Box(
                            Modifier.size(44.dp)
                                .background(if (on) Color(0x590A84FF) else if (e == "+") Color(0x33FFFFFF) else Color.Transparent, CircleShape)
                                .clickable { if (e == "+") typing = true else RunPrefs.setMapEmoji(e) },
                            contentAlignment = Alignment.Center,
                        ) {
                            when {
                                e == null -> Text(initial, fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Secondary)
                                e == "+" && other -> Text(picked!!, fontSize = 24.sp)
                                // the emoji keyboard, for any other
                                e == "+" -> Text("😀+", fontSize = 18.sp)
                                else -> Text(e, fontSize = 24.sp)
                            }
                        }
                    }
                }
            }
        }
        if (refused) Text("That one's kept for escorts.", fontSize = 13.sp, color = Secondary)
        if (typing) {
            // Off screen in all but focus: the keyboard is what shows (its emoji key for the rest).
            BasicTextField(typed, { t ->
                val last = lastGrapheme(t)
                if (last != null && MapEmoji.ok(last)) {
                    RunPrefs.setMapEmoji(last)
                    refused = false
                    typing = false
                } else if (last != null) {
                    refused = true
                }
                typed = ""
            }, Modifier.size(1.dp).alpha(0f).focusRequester(focus))
            LaunchedEffect(Unit) { focus.requestFocus() }
        }
    }
}

/** The last character as people see it (an emoji with its joiners), or null. */
private fun lastGrapheme(s: String): String? {
    if (s.isEmpty()) return null
    val b = BreakIterator.getCharacterInstance().apply { setText(s) }
    val end = b.last()
    return s.substring(b.previous(), end)
}
