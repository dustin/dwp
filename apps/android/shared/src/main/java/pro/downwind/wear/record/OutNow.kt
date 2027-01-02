package pro.downwind.wear.record

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.AppApi
import pro.downwind.wear.feed.Beach
import pro.downwind.wear.feed.Land
import pro.downwind.wear.feed.Whereabouts
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.DestinationOverride
import pro.downwind.wear.feed.DestinationOverrides
import pro.downwind.wear.feed.OutRider
import pro.downwind.wear.feed.LiveFeed
import pro.downwind.wear.feed.LiveTrails
import pro.downwind.wear.feed.EscortRow
import pro.downwind.wear.feed.OutBoard
import pro.downwind.wear.feed.escortRows
import pro.downwind.wear.feed.OutRow
import pro.downwind.wear.feed.applyPicks
import pro.downwind.wear.feed.recJson
import java.io.File

/**
 * Who's out: polls GET /public/live every 10 s while its page is on screen,
 * keeps where this watch is and which way it faces, and makes each rider's
 * row (feed/WhosOut.kt). The last poll is kept on disk, so the page opens
 * with something (and its age) at once. Mirrors apps/apple/Shared/WhosOut.swift.
 * The phone app also keeps whole trails for its live map (`trails`, on
 * when it passes trails = true at init).
 */
@SuppressLint("StaticFieldLeak") // the application context only
object OutNow {
    val API = AppApi.everyone("live")

    data class State(
        val board: OutBoard = OutBoard(),
        /** lat, lon of this watch. */
        val here: Pair<Double, Double>? = null,
        /** Which way the watch faces (degrees from true north), if it has a compass. */
        val heading: Double? = null,
        val failing: Boolean = false,
        val polledAt: Long? = null,
        /** Whole trails, for the phone's live map. */
        val trails: LiveTrails = LiveTrails(),
        /** This device's own destination guesses (#136), by rider; read with the first poll. */
        val picks: Map<String, DestinationOverride> = emptyMap(),
    )

    /** Every 2 min (12 polls) the whole trails again, to fill in batches that arrived late. */
    const val FULL_EVERY = 12

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()
    private var loop: Job? = null
    private val file get() = File(ctx.cacheDir, "whos-out.json")
    private val trailsFile get() = File(ctx.cacheDir, "live-trails.json")
    private var trailsOn = false
    private var polls = 0
    val beaches: List<Beach> by lazy {
        runCatching { ctx.assets.open("beaches.json").bufferedReader().use { Beach.decode(it.readText()) } }.getOrDefault(emptyList())
    }

    @Volatile private var land: Land? = null
    private var landRead = false

    /** The bundled island outlines (Land field, #119) once read; the first call starts reading them off the main thread. */
    @Synchronized
    fun land(): Land? {
        if (!landRead && ::ctx.isInitialized) {
            landRead = true
            scope.launch { land = runCatching { ctx.assets.open("islands.json").bufferedReader().use { Land.decode(it.readText()) } }.getOrNull() }
        }
        return land
    }

    /** The Land and Beach fields' values at a fix. */
    fun whereabouts(lat: Double, lon: Double): Whereabouts = Whereabouts.of(lat, lon, land(), beaches)

    fun init(context: Context, trails: Boolean = false) {
        ctx = context.applicationContext
        trailsOn = trails
        if (trails) {
            // The last map, at once: polls fill it in from there.
            runCatching { recJson.decodeFromString(LiveTrails.serializer(), trailsFile.readText()) }.getOrNull()
                ?.takeIf { System.currentTimeMillis() / 1000.0 - (it.asOf ?: 0.0) < 1800 }
                ?.let { t -> state.update { it.copy(trails = t) } }
        }
    }

    private val pickStore get() = ctx.getSharedPreferences("destination-overrides", Context.MODE_PRIVATE)

    private fun nowS() = System.currentTimeMillis() / 1000.0

    /** This phone's private destination picks (#136), by rider. */
    private fun picks(): Map<String, DestinationOverride> =
        runCatching {
            recJson.decodeFromString(
                MapSerializer(String.serializer(), DestinationOverride.serializer()),
                pickStore.getString("all", null) ?: "{}",
            )
        }.getOrDefault(emptyMap())

    /**
     * This device's own pick of where a rider is going on this run (null: back to theirs), seen only here (#136).
     * Shown at once. [session] says which run when the rider shows twice (a replay beside it).
     */
    fun pick(d: Destination?, rider: String, session: String? = null) {
        val st = state.value
        val s = session ?: st.trails.riders[rider]?.session
            ?: st.board.riders.firstOrNull { it.rider == rider && it.replayOf == null }?.session ?: return
        val all = DestinationOverrides.set(picks(), d, rider, s, nowS())
        pickStore.edit().putString("all", recJson.encodeToString(MapSerializer(String.serializer(), DestinationOverride.serializer()), all)).apply()
        state.update { it.copy(trails = it.trails.applyPicks(all, nowS()), picks = all) }
    }

    /** A rider's run by row id (rider/session). */
    fun rider(id: String): OutRider? = state.value.board.riders.firstOrNull { "${it.rider}/${it.session}" == id }

    /** The page came on screen. */
    @SuppressLint("MissingPermission")
    fun start() {
        if (loop != null) return
        polls = 0 // the first poll back is a full one
        if (System.currentTimeMillis() / 1000.0 - (state.value.trails.asOf ?: 0.0) > 1800) state.update { it.copy(trails = LiveTrails()) }
        val cached = runCatching { recJson.decodeFromString(OutBoard.serializer(), file.readText()) }.getOrNull()
        // A cached board older than 30 min is stale; start over.
        if (cached != null && state.value.board.asOf == null) {
            state.update { it.copy(board = if (System.currentTimeMillis() / 1000.0 - (cached.asOf ?: 0.0) > 1800) OutBoard() else cached) }
        }
        if (ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            val lm = ctx.getSystemService(LocationManager::class.java)
            if (lm != null) runCatching {
                lm.getProviders(true).mapNotNull { lm.getLastKnownLocation(it) }.maxByOrNull { it.time }?.let { took(it) }
                val p = if (lm.allProviders.contains("fused")) "fused" else LocationManager.GPS_PROVIDER
                lm.requestLocationUpdates(p, 5_000L, 5f, here, Looper.getMainLooper())
            }
        }
        val sm = ctx.getSystemService(SensorManager::class.java)
        val rv = sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        if (sm != null && rv != null) sm.registerListener(compass, rv, SensorManager.SENSOR_DELAY_UI)
        loop = scope.launch {
            while (isActive) {
                poll()
                delay(10_000)
            }
        }
    }

    /** The page went away: no GPS, compass or network for it. */
    fun stop() {
        loop?.cancel()
        loop = null
        runCatching { ctx.getSystemService(LocationManager::class.java)?.removeUpdates(here) }
        runCatching { ctx.getSystemService(SensorManager::class.java)?.unregisterListener(compass) }
        if (trailsOn) runCatching { trailsFile.writeText(recJson.encodeToString(LiveTrails.serializer(), state.value.trails)) }
    }

    private suspend fun poll() {
        val full = trailsOn && polls % FULL_EVERY == 0
        polls++
        val after = if (full) 0L else state.value.board.after.toLong()
        val r = Net.get("$API?after=$after", 4_000)
        val feed = r?.takeIf { it.status == 200 }
            ?.let { runCatching { recJson.decodeFromString(LiveFeed.serializer(), it.body) }.getOrNull() }
        if (feed == null) {
            state.update { it.copy(failing = true) }
            return
        }
        val board = state.value.board.take(feed)
        val picks = picks()
        val trails = if (trailsOn) state.value.trails.take(feed, full).applyPicks(picks, nowS()) else state.value.trails
        state.update { it.copy(board = board, trails = trails, picks = picks, failing = false, polledAt = System.currentTimeMillis()) }
        runCatching { file.writeText(recJson.encodeToString(OutBoard.serializer(), board)) }
    }

    private val here = object : LocationListener {
        override fun onLocationChanged(l: Location) = took(l)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
    }

    private fun took(l: Location) {
        state.update { it.copy(here = l.latitude to l.longitude) }
    }

    // The magnetic model is too slow to run on every compass reading (~16 a
    // second): work it out again only after moving about 10 km.
    private var declinationAt: Triple<Double, Double, Float>? = null

    private fun declination(lat: Double, lon: Double): Float {
        declinationAt?.let { (a, b, d) -> if (Math.abs(a - lat) < 0.1 && Math.abs(b - lon) < 0.1) return d }
        val d = GeomagneticField(lat.toFloat(), lon.toFloat(), 0f, System.currentTimeMillis()).declination
        declinationAt = Triple(lat, lon, d)
        return d
    }

    private val rotation = FloatArray(9)
    private val orientation = FloatArray(3)

    private val compass = object : SensorEventListener {
        override fun onSensorChanged(e: SensorEvent) {
            SensorManager.getRotationMatrixFromVector(rotation, e.values)
            SensorManager.getOrientation(rotation, orientation)
            var deg = Math.toDegrees(orientation[0].toDouble())
            // Magnetic to true north, where we are.
            position()?.let { (lat, lon) -> deg += declination(lat, lon) }
            val h = (deg + 360) % 360
            // Small wobbles don't redraw the page.
            val old = state.value.heading
            if (old == null || Math.abs(((h - old + 540) % 360) - 180) > 5) state.update { it.copy(heading = h) }
        }

        override fun onAccuracyChanged(s: Sensor?, accuracy: Int) {}
    }

    /** Where this watch is: the recorder's fix during a run, else its own. */
    fun position(): Pair<Double, Double>? {
        val f = Recorder.ui.value.lastFix
        if (f != null && System.currentTimeMillis() / 1000.0 - f.t < 30) return f.lat to f.lon
        return state.value.here
    }

    fun rows(now: Double, me: String?): List<OutRow> = state.value.let { it.board.rows(position(), now, me, beaches, it.picks) }

    /** Escorts out (#68), nearest first. */
    fun escortRows(now: Double): List<EscortRow> = state.value.board.escortRows(position(), now)
}
