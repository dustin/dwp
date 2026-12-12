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
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Trip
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
    private val colorState = MutableStateFlow<Map<String, String>>(emptyMap())
    /** Rider colors picked on the phone: rider (lowercased) → RiderHue key. */
    val riderColors: StateFlow<Map<String, String>> = colorState.asStateFlow()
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
        colorState.value = prefs.getString("rider-colors", null)
            ?.let { runCatching { recJson.decodeFromString(COLORS, it) }.getOrNull() } ?: emptyMap()
    }

    private val COLORS = MapSerializer(String.serializer(), String.serializer())

    /** All the rider colors (from the phone). */
    fun setRiderColors(m: Map<String, String>) {
        if (m == colorState.value) return
        colorState.value = m
        prefs.edit().putString("rider-colors", recJson.encodeToString(COLORS, m)).apply()
        onChange?.invoke()
    }

    /** One rider's color; null goes back to the one from their name. */
    fun setRiderColor(rider: String, hue: RiderHue?) {
        val m = colorState.value.toMutableMap()
        if (hue == null) m.remove(rider.lowercase()) else m[rider.lowercase()] = hue.key
        setRiderColors(m)
    }

    fun riderColorsJson(): String = recJson.encodeToString(COLORS, colorState.value)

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

    /**
     * Where a run from beach `start` is headed at first (#62): wherever they
     * last went from there, by their runs (gear.trips, from runs.csv) or a
     * pick in the app, the newer.
     */
    fun destination(start: String): Destination? {
        val pick = picks()[start]
        val ran = state.value.trips[start]
        return (if ((pick?.t ?: -1.0) >= (ran?.t ?: -1.0)) pick else ran)?.to
    }

    /** A pick in the app (null: None), as of now. */
    fun rememberDestination(start: String, d: Destination?) {
        val m = picks().toMutableMap()
        m[start] = Trip(d, System.currentTimeMillis() / 1000.0)
        prefs.edit().putString("destination-picks", recJson.encodeToString(PICKS, m)).apply()
    }

    private val PICKS = MapSerializer(String.serializer(), Trip.serializer())

    private fun picks(): Map<String, Trip> =
        prefs.getString("destination-picks", null)?.let { runCatching { recJson.decodeFromString(PICKS, it) }.getOrNull() } ?: emptyMap()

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
