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
import pro.downwind.wear.feed.HabitPick
import pro.downwind.wear.feed.MapEmoji
import pro.downwind.wear.feed.QuickMessage
import pro.downwind.wear.feed.RiderHue
import pro.downwind.wear.feed.RunHabits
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
    private val crewState = MutableStateFlow<Set<String>>(emptySet())
    /** Everyone in a real crew the rider is in, lowercased: for the Crew badge on an escort shared by one of them. The phone's, sent to the watch. */
    val crewRiders: StateFlow<Set<String>> = crewState.asStateFlow()
    private val quickState = MutableStateFlow(QuickMessage.STARTING)
    /** The rider's quick messages (#64): edited on the phone (You › Messages), sent to the watch with the run screen. */
    val quickMessages: StateFlow<List<QuickMessage>> = quickState.asStateFlow()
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
        crewState.value = prefs.getStringSet("crew-riders", null)?.toSet() ?: emptySet()
        quickState.value = prefs.getString("quick-messages", null)
            ?.let { runCatching { recJson.decodeFromString(QUICK, it) }.getOrNull() } ?: QuickMessage.STARTING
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
    private val QUICK = ListSerializer(QuickMessage.serializer())

    /** The quick messages (the phone's editor, or the phone's list on the watch). */
    fun setQuickMessages(list: List<QuickMessage>) {
        if (list == quickState.value) return
        quickState.value = list
        prefs.edit().putString("quick-messages", recJson.encodeToString(QUICK, list)).apply()
        onChange?.invoke()
    }

    fun quickMessagesJson(): String = recJson.encodeToString(QUICK, quickState.value)

    /** A list from the phone, as JSON: null if it doesn't read. */
    fun readQuickMessages(j: String): List<QuickMessage>? = runCatching { recJson.decodeFromString(QUICK, j) }.getOrNull()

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

    /** What a run from beach `start` starts as (RunHabits): the rider's usual there, else the newer of their last pick there and their newest run from there. */
    fun activityAt(start: String): ActivityChoice? =
        RunHabits.choice(state.value.habits[start], activityPicks()[start])

    /** A pick on the start screen at a beach, as of now: it stands there where the beach has no clear usual. */
    fun rememberActivity(start: String, c: ActivityChoice) {
        val m = activityPicks().toMutableMap()
        m[start] = HabitPick(c, System.currentTimeMillis() / 1000.0)
        prefs.edit().putString("activity-picks", recJson.encodeToString(ACTIVITY_PICKS, m)).apply()
    }

    private val ACTIVITY_PICKS = MapSerializer(String.serializer(), HabitPick.serializer())

    private fun activityPicks(): Map<String, HabitPick> =
        prefs.getString("activity-picks", null)?.let { runCatching { recJson.decodeFromString(ACTIVITY_PICKS, it) }.getOrNull() } ?: emptyMap()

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

    /** In one of the rider's crews: an escort shared by a crew mate, under their rider name. */
    fun inCrew(name: String): Boolean = name.lowercase() in crewState.value

    /** The rider's crew mates: on the phone from its crew list, on the watch from the phone. */
    fun takeCrewRiders(riders: Collection<String>) {
        val s = riders.map { it.lowercase() }.toSet()
        if (s == crewState.value) return
        crewState.value = s
        prefs.edit().putStringSet("crew-riders", s).apply()
        onChange?.invoke()
    }

    fun setScreen(s: RunScreen) {
        if (s == screenState.value) return
        screenState.value = s
        prefs.edit().putString("screen", recJson.encodeToString(RunScreen.serializer(), s)).apply()
        onChange?.invoke()
    }

    /**
     * The watch keeps its screen fully on while a run records: the one way to stop
     * the watch face taking over that every watch honours. Costs battery, so off
     * until turned on (this device only).
     */
    var keepOn: Boolean
        get() = prefs.getBoolean("keep-on", false)
        set(v) {
            prefs.edit().putBoolean("keep-on", v).apply()
        }
}
