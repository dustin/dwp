package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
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
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.EscortRow
import pro.downwind.wear.feed.FakeEscort
import pro.downwind.wear.feed.HintNow
import pro.downwind.wear.feed.PlaceGuide
import pro.downwind.wear.feed.HintTracker
import pro.downwind.wear.feed.LiveFeed
import pro.downwind.wear.feed.OutBoard
import pro.downwind.wear.feed.OutRow
import pro.downwind.wear.feed.Radar
import pro.downwind.wear.feed.escortRows
import pro.downwind.wear.feed.recJson

/**
 * Riders nearby during a run, for the radar page and the Near field
 * (mockup "Nearby riders during a run", Dustin 2026-12-05). Nothing is
 * fetched unless one of them is on screen with the screen on (`show`):
 * during a Live run LiveSender's batch (every 10 s anyway) asks for `near`
 * and the reply carries everyone live within 10 km; without Live it reads
 * GET /public/live every 15 s while showing. Mirrors apps/apple/Shared/Nearby.swift.
 *
 * Trusting an escort (#164, RunScreen.trustedEscorts) makes every Live batch
 * ask too, for its hints (HintTracker); without Live, hints come only while
 * the radar or a Near field is on screen.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Nearby {
    data class State(
        val board: OutBoard = OutBoard(),
        /** Which way the watch faces (degrees from true north), while showing. */
        val heading: Double? = null,
        /** When riders nearby last came in (epoch seconds). */
        val at: Double? = null,
        val failing: Boolean = false,
        /** Bumped when a hint comes or is put away, so the run screen looks again. */
        val hints: Int = 0,
        /** The escorts' places on the guidance page (#160, HintTracker.guide), as of the last second. */
        val place: PlaceGuide? = null,
    )

    private var ctx: Context? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()
    @Volatile private var showing = false
    @Volatile private var running = false
    private var loop: Job? = null
    @Volatile private var hints = HintTracker()

    /**
     * A trusted escort's message to cue now (#164, #171): when it comes, then every 15 s while it shows, or every
     * 5 s saying to look while it waits for an acknowledgement (HintNow.reminder). The recorder buzzes and says it.
     */
    @Volatile var hinted: ((HintNow) -> Unit)? = null
    /** An escort's place to cue now on the guidance page (#160, PlaceGuide.cue): the recorder buzzes and says it. */
    @Volatile var placed: ((PlaceGuide) -> Unit)? = null
    private var ticking: Job? = null

    fun init(context: Context) {
        ctx = context.applicationContext
    }

    /** A run started: start over. */
    fun begin() {
        running = true
        hints = HintTracker()
        fake = FakeEscort()
        state.value = State()
        ticking?.cancel()
        ticking = scope.launch {
            while (isActive) {
                delay(1_000)
                tick()
            }
        }
    }

    /** The run ended: nothing more. */
    fun end() {
        running = false
        ticking?.cancel()
        ticking = null
        show(false)
        state.value = State()
    }

    /** Whether the radar or a Near field is on screen with the screen on. */
    @Synchronized
    fun show(on: Boolean) {
        if (on == showing) return
        showing = on
        loop?.cancel()
        loop = null
        steer()
        if (!on) return
        if (viaLive()) LiveSender.nudge() // ask now, not at the next tick
        loop = scope.launch {
            while (isActive) {
                if (!viaLive()) poll()
                delay(15_000)
            }
        }
    }

    private var pointing = false
    private var steering = false

    /** Whether a Land or Beach field is on screen with the screen on: their arrows want the compass too when standing still, but nothing asks about riders for them (#119). */
    @Synchronized
    fun point(on: Boolean) {
        if (on == pointing) return
        pointing = on
        steer()
    }

    private fun steer() {
        val want = showing || pointing
        if (want == steering) return
        steering = want
        val sm = ctx?.getSystemService(SensorManager::class.java)
        if (!want) runCatching { sm?.unregisterListener(compass) }
        else sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let { sm.registerListener(compass, it, SensorManager.SENSOR_DELAY_UI) }
    }

    /** The run sends live, so its batches can carry the question. */
    private fun viaLive(): Boolean {
        val h = Recorder.ui.value.header ?: return false
        return h.live && LiveSender.ui.value.refused == null && !Recorder.config.liveElsewhere()
    }

    /** For LiveSender's next batch: ask for riders nearby (`near`), or null. */
    val ask: Double? get() = if (running && (showing || trusted().isNotEmpty())) state.value.board.after else null

    /** Escorts whose hints show (#164). */
    private fun trusted(): List<String> = RunPrefs.trusted()

    /** Who this device rides as, once linked. */
    private fun me(): String? = ctx?.let { c -> Runs.get(c).log.value.account?.takeIf { it.status == "linked" }?.name }

    /** A batch's reply (or a poll) brought riders nearby. */
    fun took(feed: LiveFeed) {
        state.update { it.copy(board = it.board.take(feed), at = System.currentTimeMillis() / 1000.0, failing = false) }
        val es = feed.escorts ?: return
        if (!running) return
        val now = System.currentTimeMillis() / 1000.0
        if (hints.take(es, me(), trusted(), now) != null) state.update { it.copy(hints = it.hints + 1) }
        tick()
    }

    /** Cue what's due (each second while running). */
    private fun tick() {
        if (!running) return
        val now = System.currentTimeMillis() / 1000.0
        val f = Recorder.ui.value.lastFix?.takeIf { now - it.t < 30 }
        takeFake(now)
        hints.due(now, f?.lat, f?.lon, f?.acc)?.let { n ->
            state.update { it.copy(hints = it.hints + 1) }
            hinted?.invoke(n)
        }
        val p = hints.guide(now, f?.lat, f?.lon, Recorder.course(now), f?.acc)
        if (p != state.value.place) state.update { it.copy(place = p) }
        hints.say?.let { placed?.invoke(it) }
    }

    /** Debug builds' Fake escort ([FakeEscort]): hints put straight into the tracker, never sent anywhere. */
    @Volatile private var fake = FakeEscort()

    /** Add a fake escort's hint, placed from where the run is now and the way it's going (the run screen shows it in debug builds only). */
    fun fakeAdd(p: FakeEscort.Pick) {
        if (!running) return
        val f = Recorder.ui.value.lastFix ?: return
        val now = System.currentTimeMillis() / 1000.0
        fake.add(p, now, f.lat, f.lon, Recorder.course(now) ?: f.crs ?: up(now))
        scope.launch { tick() }
    }

    private fun takeFake(now: Double) {
        val me = me() ?: "rider"
        val e = fake.escort(now, me) ?: return
        if (hints.take(listOf(e), me, listOf(FakeEscort.NAME), now) != null) state.update { it.copy(hints = it.hints + 1) }
        hints.told(fake.ids) // nothing about them goes to dwp-api
    }

    /** Acknowledged messages the escort hasn't been told of yet (LiveSender sends them). */
    val acks: List<String> get() = hints.acks

    /** Messages taken to show that the escort hasn't been told of yet (#171 receipts). */
    val got: List<String> get() = hints.got

    /** A batch told the escort of these. */
    fun told(ids: List<String>) {
        hints.told(ids)
    }

    /** The hint to show now from where the run is (#164). */
    fun hint(now: Double): HintNow? {
        val f = Recorder.ui.value.lastFix?.takeIf { now - it.t < 30 }
        return hints.now(now, f?.lat, f?.lon, f?.acc)
    }

    /** Put the hint showing away (a tap, the crown): acknowledged when it asked to be. */
    fun dismissHint(id: String) {
        hints.dismiss(id)
        state.update { it.copy(hints = it.hints + 1) }
        if (hints.acks.isNotEmpty()) LiveSender.nudge() // tell the escort now, not at the next tick
    }

    @Volatile private var moving = false

    /** Which way is up on the radar and for the Near arrow: the run's GPS course while moving (fix under 5 s old), else the compass. */
    fun up(now: Double): Double? {
        val f = Recorder.ui.value.lastFix?.takeIf { now - it.t < 5 }
        val (u, m) = pro.downwind.wear.feed.Radar.up(f?.spd, f?.crs, state.value.heading, moving)
        moving = m
        return u
    }

    /** A batch that asked didn't get through. */
    fun missed() {
        state.update { it.copy(failing = true) }
    }

    fun rows(now: Double, me: String?): List<OutRow> = state.value.board.rows(OutNow.position(), now, me, OutNow.beaches)

    /** Escorts nearby (#68), for the radar. */
    fun escortRows(now: Double): List<EscortRow> =
        state.value.board.escortRows(OutNow.position(), now).filter { it.age < Radar.GONE_AFTER }

    private suspend fun poll() {
        val r = Net.get("${OutNow.API}?after=${state.value.board.after.toLong()}", 4_000)
        val feed = r?.takeIf { it.status == 200 }
            ?.let { runCatching { recJson.decodeFromString(LiveFeed.serializer(), it.body) }.getOrNull() }
        if (feed == null) missed() else took(feed)
    }

    private var declinationAt: Triple<Double, Double, Float>? = null
    private val rotation = FloatArray(9)
    private val orientation = FloatArray(3)

    private val compass = object : SensorEventListener {
        override fun onSensorChanged(e: SensorEvent) {
            SensorManager.getRotationMatrixFromVector(rotation, e.values)
            SensorManager.getOrientation(rotation, orientation)
            var deg = Math.toDegrees(orientation[0].toDouble())
            OutNow.position()?.let { (lat, lon) ->
                val d = declinationAt?.takeIf { Math.abs(it.first - lat) < 0.1 && Math.abs(it.second - lon) < 0.1 }?.third
                    ?: GeomagneticField(lat.toFloat(), lon.toFloat(), 0f, System.currentTimeMillis()).declination
                        .also { declinationAt = Triple(lat, lon, it) }
                deg += d
            }
            val h = (deg + 360) % 360
            val old = state.value.heading
            if (old == null || Math.abs(((h - old + 540) % 360) - 180) > 5) state.update { it.copy(heading = h) }
        }

        override fun onAccuracyChanged(s: Sensor?, accuracy: Int) {}
    }
}
