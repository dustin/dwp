package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.recJson

/**
 * The rider's foils and boards (and basic stats), from their runs.csv on
 * the site, the picks last used at each spot, and the run screen setup.
 * Kept on the device, so a run starts with nothing to wait for. On a watch
 * paired with the Android phone app, the phone sends its gear and run
 * screen too (Pairing); either way the latest wins.
 */
@SuppressLint("StaticFieldLeak")
object RunPrefs {
    const val BASE = "https://d2qwe1xndvncw9.cloudfront.net/runs/"

    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("run-prefs", Context.MODE_PRIVATE) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(Gear())
    val gear: StateFlow<Gear> = state.asStateFlow()
    private val screenState = MutableStateFlow(RunScreen.standard)
    /** The run pages: the standard ones until the phone app sets others. */
    val screen: StateFlow<RunScreen> = screenState.asStateFlow()
    private var fetched = 0L
    private var fetchedFor: String? = null

    /** Called after the gear or the screen changes (the phone app sends them to the watch). */
    var onChange: (() -> Unit)? = null

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = prefs.getString("gear", null)?.let { runCatching { recJson.decodeFromString(Gear.serializer(), it) }.getOrNull() }
            ?: Gear(list("foils"), list("boards"))
        screenState.value = prefs.getString("screen", null)
            ?.let { runCatching { recJson.decodeFromString(RunScreen.serializer(), it) }.getOrNull() }
            ?: RunScreen.standard
    }

    private fun list(key: String): List<String> =
        prefs.getString(key, null)?.let { runCatching { recJson.decodeFromString(ListSerializer(String.serializer()), it) }.getOrNull() }
            ?: emptyList()

    /** A fresh gear list for `rider` in the background, at most hourly (`force`: now). */
    fun refresh(rider: String, force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && rider == fetchedFor && now - fetched < 3_600_000) return
        fetched = now
        fetchedFor = rider
        scope.launch {
            val r = Net.get("${BASE}rider=$rider/runs.csv", 10_000) ?: return@launch
            if (r.status != 200) return@launch
            val g = Gear.fromCsv(r.body)
            if (g.foils.isEmpty() && g.boards.isEmpty()) return@launch
            take(g)
        }
    }

    /** The destination last picked on runs from beach `start` (#62): a run from there starts with it. */
    fun destination(start: String): Destination? = destinations()[start]

    /** null forgets it (they picked None). */
    fun rememberDestination(start: String, d: Destination?) {
        val m = destinations().toMutableMap()
        if (d == null) m.remove(start) else m[start] = d
        prefs.edit().putString("destinations", recJson.encodeToString(DEST_MAP, m)).apply()
    }

    private val DEST_MAP = MapSerializer(String.serializer(), Destination.serializer())

    private fun destinations(): Map<String, Destination> =
        prefs.getString("destinations", null)?.let { runCatching { recJson.decodeFromString(DEST_MAP, it) }.getOrNull() } ?: emptyMap()

    /** Gear from elsewhere (the phone, or a fetch). */
    fun take(g: Gear) {
        if (g == state.value) return
        state.value = g
        prefs.edit().putString("gear", recJson.encodeToString(Gear.serializer(), g)).apply()
        onChange?.invoke()
    }

    fun setScreen(s: RunScreen) {
        if (s == screenState.value) return
        screenState.value = s
        prefs.edit().putString("screen", recJson.encodeToString(RunScreen.serializer(), s)).apply()
        onChange?.invoke()
    }

    /** Last used at this spot, else the most recently used overall. */
    fun foil(spot: Spot?): String? = prefs.getString("foil-${spot?.file ?: "other"}", null) ?: state.value.foils.firstOrNull()
    fun board(spot: Spot?): String? = prefs.getString("board-${spot?.file ?: "other"}", null) ?: state.value.boards.firstOrNull()

    var live: Boolean
        get() = prefs.getBoolean("live", true)
        set(v) {
            prefs.edit().putBoolean("live", v).apply()
        }

    /** Unspecified isn't remembered: it's for a one-off (new gear). */
    fun used(spot: Spot?, foil: String?, board: String?) {
        val key = spot?.file ?: "other"
        prefs.edit().apply {
            if (foil != null && !GearName.isUnspecified(foil)) putString("foil-$key", foil)
            if (board == null) remove("board-$key") else if (!GearName.isUnspecified(board)) putString("board-$key", board)
        }.apply()
    }
}
