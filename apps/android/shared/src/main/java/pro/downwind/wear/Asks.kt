package pro.downwind.wear

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/**
 * "Tell me when they're close" (#75, #76): which riders this device's group
 * (its rider's devices, or a phone and the watches it vouches for) wants to
 * hear are nearly there, at which minutes out. dwp-api keeps the list: a
 * change goes with the device's next POST /app/push as `ask`, and the reply's
 * `arriving` is the group's list, so asking on the watch is asking on the
 * phone. Changes are shown at once and kept until dwp-api takes them.
 * Mirrors the asks in apps/apple/Shared/LiveAlerts.swift.
 */
object Asks {
    /** A rider at these minutes out (largest first); day (HST YYYY-MM-DD) for today only, null for every run. As a change, no minutes stops it. */
    @Serializable
    data class Ask(val rider: String, val minutes: List<Int>, val day: String? = null) {
        val every: Boolean get() = day == null
        /** "20 · 10 min" */
        val times: String get() = minutes.joinToString(" · ") + " min"
        val label: String get() = "$times · " + if (every) "every run" else "today"
    }

    val minuteChoices = listOf(5, 10, 15, 20, 30)

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val asks = ListSerializer(Ask.serializer())
    private var store: SharedPreferences? = null
    private val listState = MutableStateFlow<List<Ask>>(emptyList())

    /** The group's asks, with changes not yet sent laid over them. */
    val list: StateFlow<List<Ask>> = listState.asStateFlow()

    /** Changes dwp-api hasn't taken yet, oldest first. */
    private var pending: List<Ask> = emptyList()

    /** Called after a change, to send it. */
    var onChange: () -> Unit = {}

    fun today(): String = java.time.LocalDate.now(java.time.ZoneId.of("Pacific/Honolulu")).toString()

    /** At app start: two small prefs. */
    @Synchronized
    fun init(context: Context) {
        val s = context.applicationContext.getSharedPreferences("asks", Context.MODE_PRIVATE)
        store = s
        listState.value = read(s, "list")
        pending = read(s, "pending")
    }

    private fun read(s: SharedPreferences, key: String): List<Ask> =
        s.getString(key, null)?.let { runCatching { json.decodeFromString(asks, it) }.getOrNull() } ?: emptyList()

    private fun save() {
        store?.edit()?.putString("list", json.encodeToString(asks, listState.value))
            ?.putString("pending", json.encodeToString(asks, pending))?.apply()
    }

    /** The standing ask about a rider: every run, or today's. */
    fun ask(rider: String): Ask? = listState.value.firstOrNull { it.rider == rider && (it.every || it.day == today()) }

    /** Anything asked (today's or every run's). */
    val any: Boolean get() = listState.value.any { it.every || it.day == today() }

    /** Ask about a rider (or change the ask); no minutes stops it. */
    fun set(rider: String, minutes: List<Int>, every: Boolean) {
        synchronized(this) {
            val change = Ask(rider, minutes.distinct().sortedDescending(), if (every) null else today())
            pending = pending.filter { it.rider != rider } + change
            listState.value = applying(listOf(change), listState.value)
            save()
        }
        onChange()
    }

    /** The changes to send now. */
    @Synchronized
    fun changes(): List<Ask> = pending

    /** POST /app/push's `ask`. */
    fun changesJson(changes: List<Ask>): JsonArray = JsonArray(
        changes.map { a ->
            buildJsonObject {
                put("rider", a.rider)
                putJsonArray("minutes") { a.minutes.forEach { add(JsonPrimitive(it)) } }
                put("every", a.every)
                a.day?.let { put("day", it) }
            }
        },
    )

    /** dwp-api took these changes (or refused them: no use sending again); its reply has the group's list. */
    @Synchronized
    fun took(changes: List<Ask>, reply: String?) {
        pending = pending.filter { it !in changes }
        val group = reply?.let {
            runCatching {
                val arriving = json.parseToJsonElement(it).jsonObject["arriving"] ?: return@runCatching null
                json.decodeFromJsonElement(asks, arriving)
            }.getOrNull()
        }
        if (group != null) listState.value = applying(pending, group)
        save()
    }

    /** Yesterday's today-only asks are done. */
    @Synchronized
    fun prune() {
        val t = today()
        val current = listState.value.filter { it.every || it.day == t }
        if (current != listState.value) {
            listState.value = current
            save()
        }
    }

    /** Changes laid over a list: each replaces what was asked about its rider. */
    fun applying(changes: List<Ask>, list: List<Ask>): List<Ask> {
        var out = list
        for (c in changes) {
            out = out.filter { it.rider != c.rider } + listOfNotNull(c.takeIf { it.minutes.isNotEmpty() })
        }
        return out.sortedBy { it.rider }
    }
}
