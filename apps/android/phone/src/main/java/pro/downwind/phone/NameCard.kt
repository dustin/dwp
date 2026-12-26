package pro.downwind.phone

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.Edit

/**
 * The rider's name (dwp #213), on You for a linked rider: shown exactly as
 * written on the hub, compare and replays; everywhere else shows their
 * username as it is. Saving queues a name edit (EditQueue, the bot's "name"
 * field), shown here at once and on the site once the bot has published it.
 * Apple: apps/apple/Phone/NameView.swift.
 */
@Composable
fun NameCard(rider: String) {
    val context = LocalContext.current
    val riders by OtherRiders.riders.collectAsState()
    val edits by EditQueue.log.collectAsState()
    val asked = edits.askedName
    // One asked for and not settled yet, else the site's; null for none.
    val current = if (asked != null) asked.name else riders.firstOrNull { it.rider == rider }?.named
    var editing by rememberSaveable { mutableStateOf(false) }
    var name by rememberSaveable { mutableStateOf("") }
    // The cached riders.csv at once, then the CDN's; again once a name edit
    // settles, so the site's name is the one it made.
    LaunchedEffect(asked == null) { OtherRiders.loadRiders(context) }
    val trimmed = name.trim()
    val tooLong = trimmed.length > Edit.NAME_MAX
    fun save(to: String?) {
        EditQueue.add(listOf(Edit.riderName(current, to)))
        editing = false
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Name", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            if (!editing) Text(current ?: "none", fontSize = 16.sp, color = if (current == null) Secondary else Color.Unspecified)
        }
        if (!editing) {
            TextButton(onClick = { name = current ?: ""; editing = true }) { Text(if (current == null) "Set a name" else "Change it") }
        } else {
            OutlinedTextField(
                value = name, onValueChange = { name = it }, singleLine = true, placeholder = { Text(rider) },
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words, autoCorrectEnabled = false),
                isError = tooLong, modifier = Modifier.fillMaxWidth(),
            )
            Text(
                if (tooLong) "At most ${Edit.NAME_MAX} characters."
                else "Shown exactly as you write it on the hub, compare and replays. Everywhere else shows your username, $rider.",
                fontSize = 13.sp, color = if (tooLong) Color(0xFFFF453A) else Secondary,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { save(trimmed) }, enabled = !tooLong && trimmed.isNotEmpty() && trimmed != current) { Text("Save") }
                if (current != null) TextButton(onClick = { save(null) }) { Text("No name: show $rider") }
                TextButton(onClick = { editing = false }) { Text("Cancel") }
            }
        }
    }
}
