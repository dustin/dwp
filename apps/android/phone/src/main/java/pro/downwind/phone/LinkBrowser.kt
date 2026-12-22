package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.runJson
import pro.downwind.wear.record.Net

// Linking a browser or a command line client to this phone's rider (dwp
// #97). The rider's site (or dwp-api-call) shows a code, the first eight hex
// digits of its device id; this phone sends it, and dwp-api links that
// device to the phone's rider, as the phone vouches for its watch. Only a
// browser or client asking right now to be this rider can be linked.
// Mirrors apps/apple/Phone/LinkBrowser.swift.

/** You → Link a browser. */
@Composable
fun LinkBrowserScreen(rider: String) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var code by remember { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(
            "On $rider.downwind.pro, tap Sign in at the bottom of any page. Enter the code the page shows to let that browser change your runs.",
            fontSize = 14.sp, color = Secondary,
        )
        OutlinedTextField(
            code, { code = it.take(12); result = null }, singleLine = true,
            placeholder = { Text("A3F9-12BC") },
            textStyle = androidx.compose.ui.text.TextStyle(fontFamily = FontFamily.Monospace, fontSize = 22.sp),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
            modifier = Modifier.fillMaxWidth(),
        )
        val clean = LinkBrowserApi.clean(code)
        Box(
            Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp))
                .clickable(enabled = clean != null && !sending) {
                    sending = true
                    scope.launch {
                        result = when (val r = LinkBrowserApi.link(context, clean ?: return@launch)) {
                            null -> false to "Couldn't reach downwind.pro. Try again in a bit."
                            "" -> true to "Linked. That browser is $rider now."
                            else -> false to r
                        }
                        if (result?.first == true) code = ""
                        sending = false
                    }
                }
                .padding(vertical = 12.dp),
            contentAlignment = Alignment.Center,
        ) {
            if (sending) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            else Text("Link", fontWeight = FontWeight.SemiBold, color = if (clean != null) Color.White else Secondary)
        }
        result?.let { (ok, text) -> Text(text, fontSize = 14.sp, color = if (ok) Color(0xFF4CAF50) else Color(0xFFFF9800)) }
    }
}

/** POST /app/link {code}. */
object LinkBrowserApi {
    private const val TIMEOUT = 10_000

    /** The code as dwp-api takes it (8 hex digits), or null when it can't be one. */
    fun clean(typed: String): String? {
        val c = typed.lowercase().filter { it != ' ' && it != '-' }
        return if (c.length == 8 && c.all { it in '0'..'9' || it in 'a'..'f' }) c else null
    }

    /** "" once linked, the refusal's words, or null when dwp-api couldn't be reached. */
    suspend fun link(context: Context, code: String): String? {
        val signer = Runs.get(context).signer() ?: return null
        val body = buildJsonObject {
            put("key", signer.publicKey)
            put("code", code)
        }.toString().toByteArray()
        val reply = Net.post(AppApi.app("link"), body, signer.sign(body), TIMEOUT) ?: return null
        return when (reply.status) {
            200 -> ""
            400 -> runCatching { runJson.parseToJsonElement(reply.body).jsonObject["error"]?.jsonPrimitive?.content }.getOrNull()
                ?: "Not linked."
            else -> null
        }
    }
}
