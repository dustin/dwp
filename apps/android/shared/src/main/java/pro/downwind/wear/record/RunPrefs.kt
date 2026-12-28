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
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.ActivityChoice
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.GearList
import pro.downwind.wear.feed.GearMemory
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.GearPicks
import pro.downwind.wear.feed.MapEmoji
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Trip
import pro.downwind.wear.feed.Trust
import pro.downwind.wear.feed.TrustEdit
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
    private val emojiState = MutableStateFlow<String?>(null)
    /** This rider's map emoji (MapEmoji), picked on the phone; null: their initial. */
    val mapEmoji: StateFlow<String?> = emojiState.asStateFlow()
    private val activitiesState = MutableStateFlow(Activity.builtIn)
    /** The activities the start screen offers (#100): runs/activities.csv, built in until fetched. */
    val activities: StateFlow<List<Activity>> = activitiesState.asStateFlow()
    private val gearListState = MutableStateFlow(GearList())
    /** The rider's gear of every kind (gear.csv), for the start screen's gear pickers. */
    val gearList: StateFlow<GearList> = gearListState.asStateFlow()
    private val choiceState = MutableStateFlow(ActivityChoice())
    /** The last activity picked: the next run starts as one of those. */
    val choice: StateFlow<ActivityChoice> = choiceState.asStateFlow()
    private val trustState = MutableStateFlow<List<TrustEdit>>(emptyList())
    /** On the watch: escorts trusted or not here, until the phone has them (TrustEdit). */
    val trustEdits: StateFlow<List<TrustEdit>> = trustState.asStateFlow()
    private val crewState = MutableStateFlow<Set<String>>(emptySet())
    /** Everyone in a real crew the rider is in, lowercased: whose escorts Trust my crews covers. The phone's, sent to the watch. */
    val crewRiders: StateFlow<Set<String>> = crewState.asStateFlow()
    private var fetched = 0L
    private var fetchedFor: String? = null

    /** The fetched gear list with the phone's own changes on top, until gear.csv has them (dwp #107). */
    var shownGear: (GearList) -> GearList = { it }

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
        emojiState.value = MapEmoji.clean(prefs.getString("map-emoji", null))
        activitiesState.value = prefs.getString("activities", null)
            ?.let { runCatching { recJson.decodeFromString(ACTIVITIES, it) }.getOrNull() }?.ifEmpty { null } ?: Activity.builtIn
        // Until there's a gear list: the foils and boards, as SUP foil gear.
        gearListState.value = prefs.getString("gear-list", null)
            ?.let { runCatching { recJson.decodeFromString(GearList.serializer(), it) }.getOrNull() }
            ?: GearList.fromGear(state.value)
        trustState.value = prefs.getString("trust-edits", null)
            ?.let { runCatching { recJson.decodeFromString(TRUST, it) }.getOrNull() } ?: emptyList()
        crewState.value = prefs.getStringSet("crew-riders", null)?.toSet() ?: emptySet()
        choiceState.value = prefs.getString("activity", null)
            ?.let { runCatching { recJson.decodeFromString(ActivityChoice.serializer(), it) }.getOrNull() } ?: ActivityChoice()
    }

    private val ACTIVITIES = ListSerializer(Activity.serializer())

    /** The activities, from the site or the phone. */
    fun takeActivities(list: List<Activity>) {
        if (list.isEmpty() || list == activitiesState.value) return
        activitiesState.value = list
        prefs.edit().putString("activities", recJson.encodeToString(ACTIVITIES, list)).apply()
        onChange?.invoke()
    }

    /** The gear list, from the site or the phone. */
    fun takeGearList(g: GearList) {
        if (g == gearListState.value) return
        gearListState.value = g
        prefs.edit().putString("gear-list", recJson.encodeToString(GearList.serializer(), g)).apply()
        onChange?.invoke()
    }

    fun activitiesJson(): String = recJson.encodeToString(ACTIVITIES, activitiesState.value)
    fun gearListJson(): String = recJson.encodeToString(GearList.serializer(), gearListState.value)

    fun setChoice(c: ActivityChoice) {
        choiceState.value = c
        prefs.edit().putString("activity", recJson.encodeToString(ActivityChoice.serializer(), c)).apply()
    }

    val activity: Activity get() = Activity.find(choiceState.value.slug, activitiesState.value)

    /**
     * The gear to start with at spot: what was used last for this activity
     * there, else anywhere, else the latest ridden for it. The picks from
     * before activities ("foil-kihei", "other" for no spot) were SUP foil's.
     */
    fun guess(spot: Spot?): Map<String, String> =
        GearPicks.guess(activity, spot?.file, gearListState.value) { key ->
            prefs.getString(key, null) ?: listOf("foil", "board").firstNotNullOfOrNull { kind ->
                if (key == GearMemory.key(Activity.DEFAULT, kind, spot?.file)) {
                    prefs.getString("$kind-${spot?.file ?: "other"}", null)
                } else null
            }
        }

    /** Remember what a run started with. Unspecified and new names aren't: they're for this run. */
    fun used(picks: Map<String, String>, spot: Spot?) {
        prefs.edit().apply {
            for ((k, v) in GearMemory.saves(picks, choiceState.value.slug, spot?.file)) putString(k, v)
        }.apply()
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

    /** The map emoji (from the phone's picker, or the phone on the watch); null clears it. */
    fun setMapEmoji(e: String?) {
        val v = MapEmoji.clean(e)
        if (v == emojiState.value) return
        emojiState.value = v
        prefs.edit().putString("map-emoji", v).apply()
        onChange?.invoke()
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
        // The start screen's lists (#100). Until gear.csv is published, the
        // foils and boards from runs.csv stand in.
        scope.launch {
            Net.get("${BASE}activities.csv", 10_000)?.takeIf { it.status == 200 }
                ?.let { takeActivities(Activity.fromCsv(it.body)) }
            val r = Net.get("${BASE}rider=$rider/gear.csv", 10_000)?.takeIf { it.status == 200 }
            val list = r?.let { GearList.fromCsv(it.body) }
            if (list != null && !list.isEmpty()) takeGearList(shownGear(list))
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
        // No gear.csv yet: the start screen picks from these.
        if (prefs.getString("gear-list", null) == null) gearListState.value = GearList.fromGear(g)
        onChange?.invoke()
    }

    private val TRUST = ListSerializer(TrustEdit.serializer())

    /** Escorts trusted by name: the phone's list with the watch's changes on top. */
    fun listed(): List<String> = Trust.apply(screenState.value.trustedEscorts, trustState.value)

    /** Escorts whose hints show (#164): those, and with trustCrews anyone in the rider's crews. */
    fun trusted(): List<String> = Trust.effective(listed(), crewState.value, screenState.value.trustCrews)

    /** Trusted for being in one of the rider's crews, not by name. */
    fun byCrew(name: String): Boolean = Trust.byCrew(listed(), name, crewState.value, screenState.value.trustCrews)

    /** The rider's crew mates: on the phone from its crew list, on the watch from the phone. */
    fun takeCrewRiders(riders: Collection<String>) {
        val s = riders.map { it.lowercase() }.toSet()
        if (s == crewState.value) return
        crewState.value = s
        prefs.edit().putStringSet("crew-riders", s).apply()
        onChange?.invoke()
    }

    /** On the watch: trust an escort, or stop. The watch's Pairing tells the phone. */
    fun trust(name: String, on: Boolean) {
        setTrustEdits(Trust.adding(trustState.value, TrustEdit(name, on)))
    }

    /** On the watch: the phone has taken the changes up to [seen]. */
    fun trustSeen(seen: Long) {
        if (trustState.value.any { it.seq <= seen }) setTrustEdits(trustState.value.filter { it.seq > seen })
    }

    private fun setTrustEdits(e: List<TrustEdit>) {
        trustState.value = e
        prefs.edit().putString("trust-edits", recJson.encodeToString(TRUST, e)).apply()
    }

    /** On the phone: the last watch trust change taken, told back to the watch. */
    val trustTaken: Long get() = prefs.getLong("trust-seen", 0L)

    /** On the phone: escorts trusted or not on the watch, each change taken once. */
    fun takeWatchTrust(edits: List<TrustEdit>) {
        val new = edits.filter { it.seq > trustTaken }
        val last = new.maxOfOrNull { it.seq } ?: return
        prefs.edit().putLong("trust-seen", last).apply()
        val s = screenState.value
        val list = Trust.apply(s.trustedEscorts, new)
        if (list != s.trustedEscorts) setScreen(s.copy(trustedEscorts = list)) else onChange?.invoke()
    }

    fun setScreen(s: RunScreen) {
        if (s == screenState.value) return
        screenState.value = s
        prefs.edit().putString("screen", recJson.encodeToString(RunScreen.serializer(), s)).apply()
        onChange?.invoke()
    }

    var live: Boolean
        get() = prefs.getBoolean("live", true)
        set(v) {
            prefs.edit().putBoolean("live", v).apply()
        }

    /**
     * The watch keeps its screen fully on while a run records: the one way to stop
     * the watch face taking over that every watch honours. Costs battery, so off
     * until turned on (this device only, like [live]).
     */
    var keepOn: Boolean
        get() = prefs.getBoolean("keep-on", false)
        set(v) {
            prefs.edit().putBoolean("keep-on", v).apply()
        }
}
