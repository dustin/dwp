package pro.downwind.wear.record

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioAttributes
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import pro.downwind.wear.feed.Beach
import pro.downwind.wear.feed.DroppedPin
import pro.downwind.wear.feed.BeachLand
import pro.downwind.wear.feed.HintNow
import pro.downwind.wear.feed.PlaceGuide
import pro.downwind.wear.feed.LandAsk
import pro.downwind.wear.feed.RouteNow
import pro.downwind.wear.feed.RouteTracker
import pro.downwind.wear.feed.SpeechQueue
import pro.downwind.wear.feed.Routes
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.Beat
import pro.downwind.wear.feed.ActivityChoice
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.Fix
import pro.downwind.wear.feed.Journal
import pro.downwind.wear.feed.Live
import pro.downwind.wear.feed.LiveAlive
import pro.downwind.wear.feed.LivePoint
import pro.downwind.wear.feed.Pin
import pro.downwind.wear.feed.RecorderEvent
import pro.downwind.wear.feed.RunHeader
import pro.downwind.wear.feed.RunRecord
import pro.downwind.wear.feed.RunStats
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Eta
import pro.downwind.wear.feed.spotNear
import java.io.File

/** Where finished runs go: the watch's RunUploads, or the phone app's uploads. */
interface RunSink {
    /** Save the finished run as an upload; returns its id (the session's), or null if it couldn't be saved. */
    fun accept(rec: RunRecord): String?

    /** Already an upload. */
    fun has(id: String): Boolean

    /** Pruned from the uploads long ago: its journal is only waiting to go. */
    fun forgotten(id: String): Boolean
}

/**
 * Records a run, like the Apple Watch's Recorder: every GPS fix (1 Hz, the
 * device's own GPS) and heart rate sample goes to the run's journal
 * (feed/Recording.kt) as it arrives. A foreground service (RecorderService)
 * and a partial wake lock keep it going with the screen off.
 *
 * All recording work runs on one thread of its own, so nothing here waits
 * on the screen and the screen never waits on it.
 *
 * If the app dies mid-run, the service is restarted (START_STICKY) and the
 * same journal carries on; opening the app also resumes it. A journal whose
 * run never ended and hasn't been written for 10 minutes (reboot, dead
 * battery) is saved as the run as it stands (finishOrphans).
 *
 * Anything that could explain a gap in the track (#83: a restart, a late
 * tick, GPS trouble, power saving, heat) is logged as a RecorderEvent in the
 * journal, and goes in the GPX with the gaps.
 *
 * Shared by the Wear OS app and the Android phone app; each passes its
 * Config at init.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Recorder {
    enum class Phase { IDLE, RUNNING, SAVING, DONE }

    /** What the screens show. Times are epoch seconds. */
    data class State(
        val phase: Phase = Phase.IDLE,
        /** The saved run's upload id, once DONE. */
        val doneId: String? = null,
        val header: RunHeader? = null,
        val speed: Double? = null,
        val speedAt: Double? = null,
        val max5: Double? = null,
        val best: Double? = null,
        val meters: Double = 0.0,
        /** Meters on foil and paddle ups so far (FoilIslands, #102). */
        val onFoilMeters: Double = 0.0,
        val paddleUps: Int = 0,
        val lastFix: Fix? = null,
        /** Where the run started (Wind top / Wind end pick their stations by it). */
        val firstFix: Fix? = null,
        /** To the destination, from the track here (the ETA field). */
        val eta: Eta? = null,
        val heartRate: Beat? = null,
        /** Something the rider should know (no GPS permission, low battery). */
        val problem: String? = null,
        /** Location callbacks so far (for "No GPS yet"). */
        val updates: Int = 0,
        /** Beats so far and their sum, for the summary's average. */
        val beats: Int = 0,
        val beatSum: Double = 0.0,
        val ended: Double? = null,
        /** Ashore at this beach after being out (#141): the run screen asks whether to stop. */
        val landAsk: String? = null,
        /** The route the run picked up and where it is on it (#163): the Route field and the guidance screens. */
        val route: RouteNow? = null,
        /** Pins dropped so far with the stem button (#193), and when the last was: the run screen says so for 3 s. */
        val pins: Int = 0,
        val lastPin: Double? = null,
        /** Those pins where the track was then, from the last fix (#216): the radar and the Last pin field. */
        val dropped: List<DroppedPin> = emptyList(),
    ) {
        val running: Boolean get() = phase == Phase.RUNNING || phase == Phase.SAVING
    }

    /** Stops a run left running after this long without moving. */
    const val IDLE_STOP = 30 * 60.0

    /** What differs between the watch and the phone. */
    class Config(
        /** "wear" or "phone": the uploads' source is "<app>/<version>". */
        val app: String,
        /** "watch" or "phone", for messages. */
        val device: String,
        /** Opened by tapping the ongoing notification. */
        val activity: Class<*>,
        /** The notification's small icon. */
        val icon: Int,
        /** Record the heart rate sensor (the watch). */
        val heartRate: Boolean,
        /** Record motion too when it's turned on (the watch: MotionCapture, dwp #253). */
        val motion: Boolean = false,
        val sink: RunSink,
        /** Called on the recorder thread when a run starts, stops or Live changes. */
        val onChange: () -> Unit = {},
        /** Another device sends this run's live track (the phone, while its watch records with Live on). */
        val liveElsewhere: () -> Boolean = { false },
        /** That device's live session, which this one fills where it has nothing (dwp #149). */
        val liveSession: () -> String? = { null },
        /** The phone: it says the cues only when its watch isn't recording too (the watch says them then). */
        val speaks: Boolean = false,
        /**
         * Last touches to the recording notification before it's built: the watch makes it
         * an Ongoing Activity, so the run screen stays up instead of the watch face.
         */
        val ongoing: (Context, Int, NotificationCompat.Builder, PendingIntent) -> Unit = { _, _, _, _ -> },
    )

    /** The recording notification's id (the foreground service's). */
    const val NOTE_ID = 1

    lateinit var config: Config
        private set

    private lateinit var ctx: Context
    private val thread = HandlerThread("recorder").apply { start() }
    private val handler = Handler(thread.looper)
    val dispatcher = handler.asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)

    private val state = MutableStateFlow(State())
    val ui: StateFlow<State> = state.asStateFlow()

    // Only touched on the recorder thread.
    private var header: RunHeader? = null
    private val fixes = ArrayList<Fix>()

    /** The way they're going lately (Beach.course), for the downwind destination pick. */
    @Volatile var course: Double? = null
        private set
    private val beats = ArrayList<Beat>()
    private val events = ArrayList<RecorderEvent>()
    private val pins = ArrayList<Pin>()
    /** When the 10 s tick last ran: a late one means the process was held up. */
    private var lastTick = 0.0
    private var stats = RunStats(0.0)
    private var journal: Journal? = null
    private var ticker: Job? = null
    private var wake: PowerManager.WakeLock? = null
    private var warnedBattery = false
    private var lastKick = 0.0
    private var service: Service? = null
    /** The land at the beaches (runs/beach-land.json), the last copy fetched (#141). */
    @Volatile private var beachLand: BeachLand? = null
    private var landAsker = LandAsk()
    /** runs/routes.json, the last copy fetched (#160). */
    @Volatile private var routes: Routes? = null
    private var routeTracker = RouteTracker()
    /** The destination's route last picked for routeTracker. */
    private var pickedRoute: String? = null
    private var tts: TextToSpeech? = null
    /** One voice, by priority (dwp #207): what's playing and what waits. */
    private val speech = SpeechQueue()
    /** The utterance playing now, to tell its end from one cut off. */
    @Volatile private var utterance: String? = null
    private var utterances = 0
    private val siteFiles by lazy { SiteFiles(ctx.cacheDir) }

    private val prefs by lazy { ctx.getSharedPreferences("recorder", Context.MODE_PRIVATE) }

    /** The run being recorded, if any: survives the app dying. */
    private var current: String?
        get() = prefs.getString("recording", null)
        set(v) {
            prefs.edit().putString("recording", v).commit()
        }

    fun journals(): File = File(ctx.filesDir, "journals")
    fun journal(session: String) = File(journals(), "$session.jsonl")

    val appVersion: String by lazy {
        val p = runCatching { ctx.packageManager.getPackageInfo(ctx.packageName, 0) }.getOrNull()
        "${config.app}/${p?.versionName ?: "?"}.${p?.longVersionCode ?: 0}"
    }

    fun init(context: Context, config: Config) {
        ctx = context.applicationContext
        this.config = config
        scope.launch { finishOrphans() }
        fetchBeachLand()
        Nearby.hinted = ::hint
        Nearby.placed = ::place
    }

    /** An escort's place on the guidance page (#160): buzzed and said as the course's cues are. */
    private fun place(p: PlaceGuide) {
        log("place", p.spoken)
        if (!config.liveElsewhere()) {
            buzz(
                when (p.cue) {
                    PlaceGuide.Cue.INSIDE -> longArrayOf(0, 500, 150, 500)
                    PlaceGuide.Cue.AHEAD, PlaceGuide.Cue.TURN -> longArrayOf(0, 120, 120, 120)
                    else -> longArrayOf(0, 80)
                },
            )
        }
        if (speaking()) say(p.spoken, SpeechQueue.Priority.of(p))
    }

    /** The run's course over ground while moving (last fix under 10 s old), for escort places (#160). */
    fun course(now: Double): Double? {
        val f = state.value.lastFix?.takeIf { now - it.t < 10 } ?: return null
        val s = f.spd
        if (s != null && s < RouteTracker.MOVING) return null
        return f.crs ?: routeTracker.course
    }

    /** Escort hints (#164): a long buzz (unless the watch records too: it buzzes), and the phone says it. */
    private fun hint(h: HintNow) {
        if (!h.repeated) log("hint", "${h.from}: ${h.hint.title}")
        // waiting for an acknowledgement: a longer buzz, every few seconds
        if (!config.liveElsewhere()) buzz(if (h.hint.needsAck) longArrayOf(0, 500, 150, 500, 150, 500) else longArrayOf(0, 300, 120, 300, 120, 300))
        if (speaking()) say(h.spoken, SpeechQueue.Priority.of(h))
    }

    /** The beaches' land: the cached copy at once, a fresh one if it's a day old. */
    fun fetchBeachLand() {
        scope.launch(Dispatchers.IO) {
            if (beachLand == null) beachLand = BeachLand.cached(siteFiles)
            if (routes == null) routes = Routes.cached(siteFiles)
            BeachLand.load(siteFiles)?.let { beachLand = it }
            Routes.load(siteFiles)?.let { routes = it }
        }
    }

    /**
     * Route guidance (#163): a tap when a route is picked up, two when near an edge, a long one past it (again
     * every 10 s), one when back. The phone also says them aloud, also while the watch records too.
     */
    private fun guideRoute(f: Fix) {
        val screen = RunPrefs.screen.value
        if (!screen.guideRoute) return
        // Only the route picked with the destination (#160, Dustin 2026-12-23: ask for it explicitly), from the first fix after.
        val want = header?.destination?.route
        var picked: RouteTracker.Cue? = null
        if (want != pickedRoute) {
            if (want == null) {
                routeTracker.drop()
                pickedRoute = null
            } else {
                routes?.routes?.firstOrNull { it.route == want }?.let { r ->
                    routeTracker.pick(r)
                    picked = RouteTracker.Cue.Picked(r.name)
                    pickedRoute = want
                }
            }
        }
        val cue = routeTracker.take(f.t, f.lat, f.lon, f.acc, f.spd, f.crs, null) ?: picked
        val now = routeTracker.route?.let { RouteNow(it.name, routeTracker.guidance, routeTracker.backAt, f.crs ?: routeTracker.course, routeTracker.backIn) }
        state.update { it.copy(route = now) }
        cue ?: return
        when (cue) {
            is RouteTracker.Cue.Picked -> log("route", "picked up ${cue.name}")
            is RouteTracker.Cue.Finished -> log("route", "finished ${cue.name}")
            is RouteTracker.Cue.Off -> log("route", "off route, ${cue.side.id}")
            else -> {}
        }
        if (!config.liveElsewhere()) {
            buzz(
                when (cue) {
                    is RouteTracker.Cue.Off -> longArrayOf(0, 500, 150, 500)
                    is RouteTracker.Cue.Warn -> longArrayOf(0, 120, 120, 120)
                    is RouteTracker.Cue.Returning -> longArrayOf(0, 60, 80, 60)
                    else -> longArrayOf(0, 80)
                },
            )
        }
        if (speaking()) say(RouteNow.spoken(cue, routeTracker.guidance), SpeechQueue.Priority.of(cue))
    }

    /**
     * Whether to say route cues and escort hints aloud (Dustin 2026-12-23): the phone does unless its watch records
     * too; the watch does, into its headphones or from its speaker.
     */
    private fun speaking(): Boolean = RunPrefs.screen.value.routeSpoken && (!config.speaks || !config.liveElsewhere())

    private fun say(words: String, priority: SpeechQueue.Priority) {
        val line = speech.add(words, priority, System.currentTimeMillis() / 1000.0) ?: return
        val t = tts
        if (t == null) {
            // The first cue starts the engine; it speaks once ready.
            var made: TextToSpeech? = null
            made = TextToSpeech(ctx) { ok -> if (ok == TextToSpeech.SUCCESS) speakNow(made, line) }
            tts = made
        } else {
            speakNow(t, line)
        }
    }

    private fun speakNow(t: TextToSpeech?, line: SpeechQueue.Line) {
        t ?: return
        // a newer line took over while the engine started
        if (speech.playing != line) return
        t.setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build(),
        )
        t.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) = ended(id)
            @Deprecated("Deprecated in Java")
            override fun onError(id: String?) = ended(id)
            override fun onError(id: String?, code: Int) = ended(id)
        })
        val id = "cue-${++utterances}"
        utterance = id
        t.speak(RouteNow.forVoice(line.words), TextToSpeech.QUEUE_FLUSH, null, id)
    }

    /** The utterance playing ended (not one cut off): the next waiting, if any. */
    private fun ended(id: String?) {
        if (id == null || id != utterance) return
        utterance = null
        speech.finished(System.currentTimeMillis() / 1000.0)?.let { speakNow(tts, it) }
    }

    /** "Keep going" on the ask: it asks again only after the run is back on the water. */
    fun keepGoing() {
        scope.launch { state.update { it.copy(landAsk = null) } }
        runCatching { ctx.getSystemService(NotificationManager::class.java)?.cancel(LAND_ASK_ID) }
    }

    /** Ashore at a beach after being out: ask on the run screen, with a buzz and a notification. */
    private fun askIfAshore(f: Fix) {
        if (!RunPrefs.screen.value.askOnLand || config.liveElsewhere()) return
        val land = beachLand ?: return
        val beach = landAsker.take(f.t, f.acc, land.place(f.lat, f.lon)) ?: return
        state.update { it.copy(landAsk = beach) }
        log("land-ask", beach)
        buzz(longArrayOf(0, 250, 150, 250))
        runCatching {
            val nm = ctx.getSystemService(NotificationManager::class.java) ?: return@runCatching
            nm.createNotificationChannel(NotificationChannel("land", "Landed: stop recording?", NotificationManager.IMPORTANCE_HIGH))
            val open = PendingIntent.getActivity(
                ctx, 1, Intent(ctx, config.activity).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            nm.notify(
                LAND_ASK_ID,
                Notification.Builder(ctx, "land")
                    .setSmallIcon(config.icon)
                    .setContentTitle("Landed at $beach?")
                    .setContentText("Still recording. Open Downwind Pro to stop.")
                    .setContentIntent(open)
                    .setAutoCancel(true)
                    .build(),
            )
        }
    }

    private const val LAND_ASK_ID = 41

    private fun granted(p: String) = ctx.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    // Start

    /** The spot the watch is at, from the last fix any provider has (for the start screen's gear). */
    fun nearSpot(): Spot? = lastKnown()?.let { spotNear(it.first, it.second) }

    /** The last position any provider has (lat to lon), for the start screen. */
    fun lastKnown(): Pair<Double, Double>? {
        if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) return null
        val lm = ctx.getSystemService(LocationManager::class.java) ?: return null
        val l = runCatching {
            lm.getProviders(true).mapNotNull { lm.getLastKnownLocation(it) }.maxByOrNull { it.time }
        }.getOrNull() ?: return null
        return l.latitude to l.longitude
    }

    /** picks: GearPicks.final's, one per gear kind the activity takes (#100). */
    fun start(choice: ActivityChoice, picks: Map<String, String>, live: Boolean, destination: Destination? = null) {
        scope.launch {
            val st = state.value
            if (st.phase == Phase.RUNNING || st.phase == Phase.SAVING) return@launch
            val now = System.currentTimeMillis() / 1000.0
            val h = RunHeader(started = now, spot = nearSpot(), live = live, app = appVersion, destination = destination)
                .withChoice(choice, picks)
            journal = runCatching { Journal.create(journal(h.session), h) }.getOrElse {
                state.update { it.copy(problem = "Can't write the run to storage.") }
                return@launch
            }
            current = h.session
            begin(h, emptyList(), emptyList(), emptyList(), emptyList())
            log("start", deviceInfo())
            buzz(longArrayOf(0, 120, 80, 120))
            config.onChange()
            runCatching { ctx.startForegroundService(Intent(ctx, RecorderService::class.java)) }
        }
    }

    /** Fresh state for a run (new, or back from a crash with what the journal has). */
    private fun begin(h: RunHeader, fx: List<Fix>, bt: List<Beat>, ev: List<RecorderEvent>, pn: List<Pin>) {
        header = h
        fixes.clear()
        fixes.addAll(fx)
        beats.clear()
        beats.addAll(bt)
        events.clear()
        events.addAll(ev)
        pins.clear()
        pins.addAll(pn)
        stats = RunStats(h.started)
        for (f in fixes) stats.add(f)
        maxTold = fixes.lastOrNull()?.let { stats.max5(it.t) } ?: 0.0 // no taps for what was told before a restart
        warnedBattery = false
        lastKick = 0.0
        landAsker = LandAsk()
        routeTracker = RouteTracker()
        pickedRoute = null
        fetchBeachLand()
        state.value = State(phase = Phase.RUNNING, header = h, beats = beats.size, beatSum = beats.sumOf { it.bpm },
            pins = pins.count { it.name == null })
        publish(problem = null)
        wakeLock()
        listen()
        observe()
        tick()
        LiveSender.begin(h.session)
        if (config.motion) MotionCapture.start(ctx, h.session)?.let { log("motion-failed", it) }
    }

    /**
     * The service came up: after Start, or restarted after the app died
     * (`restarted`: Android brought it back on its own). `note`: how it
     * came up, if not as asked.
     */
    internal fun attached(s: Service, restarted: Boolean, note: String?) {
        scope.launch {
            service = s
            if (state.value.phase == Phase.IDLE) resume(restarted)
            if (!state.value.running) return@launch stopService()
            note?.let { log("service", it) }
        }
    }

    /** Carry on the run in the journal, if there is one that hasn't ended. */
    private fun resume(restarted: Boolean) {
        val id = current ?: return
        val f = journal(id)
        val rec = runCatching { RunRecord.read(f.readBytes()) }.getOrNull()
        if (rec == null || rec.ended != null) {
            current = null
            return
        }
        journal = runCatching { Journal.reopen(f) }.getOrNull()
        begin(rec.header, rec.fixes, rec.beats, rec.events, rec.pins)
        val now = System.currentTimeMillis() / 1000.0
        val how = if (restarted) "Android restarted the recording service" else "the app was opened again"
        log("relaunched", "the app died; $how; last record ${(now - rec.lastAlive).toInt()} s before; ${batteryInfo()}")
    }

    /** The app came to the screen: pick up a run whose service isn't running. */
    fun resumeIfNeeded() {
        scope.launch {
            val id = current ?: return@launch
            if (state.value.phase != Phase.IDLE) return@launch
            val rec = runCatching { RunRecord.read(journal(id).readBytes()) }.getOrNull() ?: return@launch
            if (rec.ended != null || System.currentTimeMillis() / 1000.0 - rec.lastTime > 600) return@launch finishOrphans()
            runCatching { ctx.startForegroundService(Intent(ctx, RecorderService::class.java)) }
        }
    }

    /**
     * Runs whose app and service both died (reboot, dead battery) are saved
     * from their journals as they stand, and any journal that ended but
     * never became an upload becomes one.
     */
    private fun finishOrphans() {
        if (state.value.phase == Phase.RUNNING || state.value.phase == Phase.SAVING) return
        val files = journals().listFiles() ?: return
        val now = System.currentTimeMillis() / 1000.0
        for (f in files) {
            if (f.extension != "jsonl") continue
            val id = f.nameWithoutExtension
            if (config.sink.has(id) || config.sink.forgotten(id)) continue
            var rec = runCatching { RunRecord.read(f.readBytes()) }.getOrNull() ?: continue
            if (rec.ended == null) {
                // Written to in the last 10 minutes: it may still come back.
                if (now - rec.lastAlive < 600) continue
                rec = rec.copy(
                    ended = rec.lastTime,
                    events = rec.events + RecorderEvent(
                        now, "orphan",
                        "the app and its service both ended without Stop (crash, reboot or dead battery); " +
                            "saved at the next launch, ${(now - rec.lastAlive).toInt()} s after the last record",
                    ),
                )
            }
            if (config.sink.accept(rec.trimmed()) == null) continue // storage trouble: next launch tries again
            if (id == current) current = null
        }
    }

    // While running

    /** Where they mean to finish (#62): kept in the journal, sent to followers at once. */
    fun setDestination(d: Destination?, remember: Boolean = true) {
        scope.launch {
            val h = header ?: return@launch
            if (h.destination == d) return@launch
            // The rider picked it: the next run from this beach starts with it.
            if (remember) Beach.startOf(fixes.firstOrNull(), OutNow.beaches)?.let { RunPrefs.rememberDestination(it, d) }
            header = h.copy(destination = d)
            note { journal?.destination(d) }
            state.update { it.copy(header = header) }
            config.onChange()
            LiveSender.nudge()
        }
    }

    /**
     * The stem button during a run (dwp #193, like the Apple Watch's Action
     * button): mark this moment. It goes in the journal at once, the GPX as a
     * waypoint, and to followers' live map with the next batch.
     */
    fun dropPin() {
        scope.launch {
            if (state.value.phase != Phase.RUNNING || header == null) return@launch
            val p = Pin(System.currentTimeMillis() / 1000.0)
            pins += p
            note { journal?.pin(p) }
            state.update { it.copy(pins = it.pins + 1, lastPin = p.t, dropped = DroppedPin.placed(pins, fixes)) }
            buzz(longArrayOf(0, 30))
            LiveSender.nudge()
        }
    }

    /** A quick message sent from the run, pinned where the run was then, named for it; no buzz, the message has its own. */
    fun pinMessage(name: String, t: Double) {
        scope.launch {
            if (state.value.phase != Phase.RUNNING || header == null) return@launch
            val p = Pin(t, name)
            pins += p
            note { journal?.pin(p) }
        }
    }

    fun setLive(on: Boolean) {
        scope.launch {
            header = header?.copy(live = on)
            state.update { it.copy(header = header) }
            config.onChange()
        }
    }

    /** A live batch's makings: the header, the points after the server's last, and alive when there are none. */
    data class LiveNow(val header: RunHeader, val points: List<LivePoint>, val alive: LiveAlive?, val pins: List<Pin> = emptyList())

    /**
     * The header and the live points after `after`, read on the recorder
     * thread; with no new points and no fix for 30 s, `alive` says the run
     * is still recording (#83).
     */
    suspend fun live(after: Long, limit: Int): LiveNow? = withContext(dispatcher) {
        header?.let { h ->
            val points = Live.points(fixes, beats, after, limit)
            val alive = if (points.isEmpty()) Live.alive(fixes, beats, h.started, System.currentTimeMillis() / 1000.0) else null
            LiveNow(h, points, alive, ArrayList(pins))
        }
    }

    private val locationListener = object : LocationListener {
        override fun onLocationChanged(l: Location) = take(l)
        override fun onLocationChanged(ls: List<Location>) = ls.forEach { take(it) }
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
        override fun onProviderEnabled(provider: String) {
            log("gps", "$provider provider enabled")
            if (state.value.problem?.startsWith("GPS is off") == true) publish(problem = null)
        }
        override fun onProviderDisabled(provider: String) {
            log("gps", "$provider provider disabled (Location turned off)")
            publish(problem = "GPS is off: turn Location on.")
        }
    }

    /** The GPS engine starting and stopping under us (it can be stopped to save power). */
    private val gnssCallback = object : GnssStatus.Callback() {
        // Registered with the recorder's handler: called on its thread. Not
        // logged when it's the watchdog's own restart (gps-restart says so).
        override fun onStarted() = gnss("GPS engine started")
        override fun onStopped() = gnss("GPS engine stopped")

        private fun gnss(what: String) {
            if (System.currentTimeMillis() / 1000.0 - lastKick > 5) log("gnss", what)
        }
    }

    /** Battery saver and Doze turning on or off mid-run. */
    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            val pm = ctx.getSystemService(PowerManager::class.java) ?: return
            when (i.action) {
                PowerManager.ACTION_POWER_SAVE_MODE_CHANGED ->
                    log("power-save", if (pm.isPowerSaveMode) "battery saver on" else "battery saver off")
                PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED ->
                    log("idle", if (pm.isDeviceIdleMode) "Doze on" else "Doze off")
            }
        }
    }

    /** Added with the recorder's handler as its executor: called on its thread. */
    private val thermalListener = PowerManager.OnThermalStatusChangedListener { st -> log("thermal", thermalName(st)) }
    private var observing = false

    private val hrListener = object : SensorEventListener {
        override fun onSensorChanged(e: SensorEvent) {
            val bpm = e.values.firstOrNull()?.toDouble() ?: return
            if (bpm <= 0 || e.accuracy == SensorManager.SENSOR_STATUS_NO_CONTACT ||
                e.accuracy == SensorManager.SENSOR_STATUS_UNRELIABLE) return
            // Sensor times count from boot; turn them into clock time.
            val ageMs = (SystemClock.elapsedRealtimeNanos() - e.timestamp) / 1_000_000
            take(bpm, (System.currentTimeMillis() - maxOf(0L, ageMs)) / 1000.0)
        }

        override fun onAccuracyChanged(s: Sensor?, accuracy: Int) {}
    }

    @SuppressLint("MissingPermission") // checked just before
    private fun listen() {
        val lm = ctx.getSystemService(LocationManager::class.java)
        if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
            publish(problem = "Allow location for Downwind Pro")
        } else if (lm == null || !lm.allProviders.contains(LocationManager.GPS_PROVIDER)) {
            publish(problem = "This ${config.device} has no GPS")
        } else {
            runCatching {
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, locationListener, thread.looper)
            }.onFailure {
                log("gps-error", "requestLocationUpdates: ${it.message}")
                publish(problem = "GPS: ${it.message}")
            }
            runCatching { lm.registerGnssStatusCallback(gnssCallback, handler) }
        }
        if (!config.heartRate) return
        val sm = ctx.getSystemService(SensorManager::class.java)
        val hr = sm?.getDefaultSensor(Sensor.TYPE_HEART_RATE)
        if (!granted(Manifest.permission.BODY_SENSORS)) {
            if (state.value.problem == null) publish(problem = "Heart rate is off: allow Sensors")
        } else if (hr != null) {
            sm?.registerListener(hrListener, hr, SensorManager.SENSOR_DELAY_NORMAL, handler)
        }
    }

    private fun unlisten() {
        runCatching { ctx.getSystemService(LocationManager::class.java)?.removeUpdates(locationListener) }
        runCatching { ctx.getSystemService(LocationManager::class.java)?.unregisterGnssStatusCallback(gnssCallback) }
        runCatching { ctx.getSystemService(SensorManager::class.java)?.unregisterListener(hrListener) }
        unobserve()
    }

    /** Battery saver, Doze and heat, logged as they change. */
    private fun observe() {
        if (observing) return
        observing = true
        runCatching {
            val filter = IntentFilter().apply {
                addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
                addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            }
            if (Build.VERSION.SDK_INT >= 33) {
                ctx.registerReceiver(powerReceiver, filter, null, handler, Context.RECEIVER_NOT_EXPORTED)
            } else {
                ctx.registerReceiver(powerReceiver, filter, null, handler)
            }
        }
        runCatching {
            ctx.getSystemService(PowerManager::class.java)?.addThermalStatusListener({ handler.post(it) }, thermalListener)
        }
    }

    private fun unobserve() {
        if (!observing) return
        observing = false
        runCatching { ctx.unregisterReceiver(powerReceiver) }
        runCatching { ctx.getSystemService(PowerManager::class.java)?.removeThermalStatusListener(thermalListener) }
    }

    /** Something that could explain a gap (#83): to the journal at once, and the GPX at the end. Recorder thread only. */
    /** An event written at Stop, while saving. */
    private fun stopped(e: String, d: String) {
        val ev = RecorderEvent(System.currentTimeMillis() / 1000.0, e, d)
        events += ev
        note { journal?.event(ev) }
    }

    private fun log(e: String, d: String? = null) {
        if (state.value.phase != Phase.RUNNING) return
        val ev = RecorderEvent(System.currentTimeMillis() / 1000.0, e, d)
        events += ev
        note { journal?.event(ev) }
    }

    private fun batteryLevel(): Int =
        ctx.getSystemService(BatteryManager::class.java)?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1

    private fun batteryInfo(): String {
        val pm = ctx.getSystemService(PowerManager::class.java)
        val level = batteryLevel()
        return "battery ${if (level >= 0) "$level%" else "?"}" +
            (if (pm?.isPowerSaveMode == true) ", battery saver on" else "") +
            (if (pm?.isDeviceIdleMode == true) ", Doze on" else "")
    }

    /** At Start: what could later explain a gap (device, battery, power saving, permissions). */
    private fun deviceInfo(): String {
        val pm = ctx.getSystemService(PowerManager::class.java)
        val lm = ctx.getSystemService(LocationManager::class.java)
        val location = when {
            granted(Manifest.permission.ACCESS_FINE_LOCATION) -> "precise"
            granted(Manifest.permission.ACCESS_COARSE_LOCATION) -> "approximate"
            else -> "denied"
        }
        val gps = runCatching { lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) }.getOrNull()
        val optimized = pm?.isIgnoringBatteryOptimizations(ctx.packageName) == false
        return "${Build.MANUFACTURER} ${Build.MODEL} Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}), " +
            "${batteryInfo()}, location $location, GPS ${if (gps == true) "on" else "off"}" +
            (if (config.heartRate) ", sensors ${if (granted(Manifest.permission.BODY_SENSORS)) "allowed" else "denied"}" else "") +
            (if (optimized) ", battery optimization on" else ", battery optimization off") +
            (pm?.let { ", thermal ${thermalName(it.currentThermalStatus)}" } ?: "")
    }

    private fun thermalName(s: Int): String = when (s) {
        PowerManager.THERMAL_STATUS_NONE -> "none"
        PowerManager.THERMAL_STATUS_LIGHT -> "light"
        PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
        PowerManager.THERMAL_STATUS_SEVERE -> "severe"
        PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
        PowerManager.THERMAL_STATUS_EMERGENCY -> "emergency"
        PowerManager.THERMAL_STATUS_SHUTDOWN -> "shutdown"
        else -> "status $s"
    }

    private fun take(l: Location) {
        if (state.value.phase != Phase.RUNNING) return
        state.update { it.copy(updates = it.updates + 1) }
        val f = Fix(
            t = l.time / 1000.0, lat = l.latitude, lon = l.longitude,
            acc = if (l.hasAccuracy()) l.accuracy.toDouble() else null,
            spd = if (l.hasSpeed()) l.speed.toDouble() else null,
            crs = if (l.hasBearing()) l.bearing.toDouble() else null,
            alt = if (l.hasAltitude()) l.altitude else null,
        )
        if (!f.valid) return
        // A fix from before Start is the last one cached: it would show as a
        // GPS gap at the start of the run.
        if (f.t < (header?.started ?: 0.0)) return
        if (f.t <= (fixes.lastOrNull()?.t ?: 0.0)) return // replayed or out of order
        note { journal?.append(f) }
        fixes += f
        stats.add(f)
        course = Beach.course(fixes.takeLast(150))
        if (fixes.size == 1 && header?.destination == null) {
            // The one last picked on runs from here.
            Beach.startOf(f, OutNow.beaches)?.let(RunPrefs::destination)?.let { setDestination(it, remember = false) }
        }
        maxTap(f.t)
        askIfAshore(f)
        guideRoute(f)
        val h = header
        if (h != null && h.spot == null) {
            spotNear(f.lat, f.lon)?.let { s ->
                header = h.copy(spot = s)
                note { journal?.spot(s) }
            }
        }
        val p = state.value.problem
        publish(problem = if (p != null && (p.startsWith("GPS") || p.startsWith("Allow location"))) null else p)
    }

    private fun take(bpm: Double, t: Double) {
        if (state.value.phase != Phase.RUNNING) return
        if (t <= (beats.lastOrNull()?.t ?: 0.0)) return
        val b = Beat(t, bpm)
        note { journal?.append(b) }
        beats += b
        state.update { it.copy(heartRate = b, beats = it.beats + 1, beatSum = it.beatSum + bpm) }
    }

    /** A journal write that fails (storage full) is said on screen; the points stay in memory. */
    private fun note(write: () -> Unit) {
        runCatching(write).onFailure { e ->
            val p = state.value.problem
            if (p == null || p.startsWith("GPS")) state.update { it.copy(problem = "Can't save to storage: ${e.message}") }
        }
    }

    private fun publish(problem: String?) {
        val last = fixes.lastOrNull()
        val t = last?.t ?: 0.0
        state.update {
            it.copy(
                header = header,
                speed = stats.speed(t), speedAt = t.takeIf { last != null },
                max5 = stats.max5(t), best = stats.best, meters = stats.meters,
                onFoilMeters = stats.foil.meters, paddleUps = stats.foil.paddleUps,
                lastFix = last, firstFix = fixes.firstOrNull(), eta = Eta.of(fixes, header?.destination), problem = problem,
                dropped = if (pins.isEmpty()) emptyList() else DroppedPin.placed(pins, fixes),
            )
        }
    }

    /** Every 10 s: force the journal out, watch for stalls, stop a run left running, warn about the battery. */
    private fun tick() {
        ticker?.cancel()
        lastTick = System.currentTimeMillis() / 1000.0
        ticker = scope.launch {
            while (isActive) {
                delay(10_000)
                if (state.value.phase != Phase.RUNNING) return@launch
                val at = System.currentTimeMillis() / 1000.0
                if (at - lastTick > 25) {
                    log("suspended", "the recorder didn't run for ${(at - lastTick).toInt()} s; ${batteryInfo()}")
                }
                lastTick = at
                journal?.sync(force = true)
                watchdog()
                val now = System.currentTimeMillis() / 1000.0
                if (now - (stats.lastMoved ?: stats.started) > IDLE_STOP) {
                    finish(auto = true)
                    return@launch
                }
                val level = batteryLevel()
                if (!warnedBattery && level in 0..10) {
                    warnedBattery = true
                    log("battery", "$level%")
                    publish(problem = "Battery $level%. Still recording.")
                    buzz(longArrayOf(0, 300))
                }
            }
        }
    }

    /** No fix for 30 s: ask the GPS again (it can stall quietly). */
    @SuppressLint("MissingPermission")
    private fun watchdog() {
        val now = System.currentTimeMillis() / 1000.0
        val lastT = fixes.lastOrNull()?.t ?: stats.started
        if (now - lastT > 30 && now - lastKick > 30 && granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
            lastKick = now
            log("gps-restart", "no fix for ${(now - lastT).toInt()} s; restarting location updates")
            val lm = ctx.getSystemService(LocationManager::class.java) ?: return
            runCatching {
                lm.removeUpdates(locationListener)
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, locationListener, thread.looper)
            }.onFailure { log("gps-error", "restart: ${it.message}") }
        }
        wake?.let {
            if (!it.isHeld) {
                log("wake", "wake lock was lost; taking it again")
                wakeLock()
            }
        }
    }

    // Stop

    /** Hold-to-stop on the run screen. */
    fun stop() {
        scope.launch { finish(auto = false) }
    }

    /** Stop and save. `auto`: left running without moving; the run ends at the last movement. */
    private suspend fun finish(auto: Boolean) {
        val h = header ?: return
        if (state.value.phase != Phase.RUNNING) return
        state.update { it.copy(phase = Phase.SAVING, landAsk = null) }
        runCatching { ctx.getSystemService(NotificationManager::class.java)?.cancel(LAND_ASK_ID) }
        ticker?.cancel()
        unlisten()
        // while the phase still takes events
        if (config.motion) MotionCapture.stop()?.let { stopped("motion", it) }
        val now = System.currentTimeMillis() / 1000.0
        val end = if (auto) minOf(now, (stats.lastMoved ?: stats.started) + 30) else now
        note { journal?.end(end) }
        journal?.close()
        journal = null
        current = null
        buzz(longArrayOf(0, 400))
        val rec = RunRecord(h, ArrayList(fixes), ArrayList(beats), end, ArrayList(events), ArrayList(pins)).trimmed()
        val id = config.sink.accept(rec)
        if (id == null) state.update { it.copy(problem = "Couldn't save the run; it's kept and saved next time the app opens.") }
        state.update { it.copy(phase = Phase.DONE, doneId = id ?: h.session, ended = rec.ended, header = h) }
        config.onChange()
        // Followers see the end now, while the service still holds the watch awake.
        withTimeoutOrNull(15_000) { LiveSender.finish() }
        releaseWake()
        stopService()
        if (config.motion) MotionUploads.kick()
    }

    /** Back to the pages after the summary. */
    fun dismiss() {
        scope.launch { if (state.value.phase == Phase.DONE) state.update { State(problem = null) } }
    }

    // The service, the wake lock and the buzz

    private fun stopService() {
        service?.let {
            it.stopForeground(Service.STOP_FOREGROUND_REMOVE)
            it.stopSelf()
        }
        service = null
    }

    private fun wakeLock() {
        if (wake?.isHeld == true) return
        val pm = ctx.getSystemService(PowerManager::class.java) ?: return
        wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "dwp:recording").apply {
            setReferenceCounted(false)
            acquire(10 * 60 * 60 * 1000L) // a run never lasts 10 h; the lock can't outlive a bug by much
        }
    }

    private fun releaseWake() {
        wake?.let { if (it.isHeld) it.release() }
        wake = null
    }

    /** The 5-minute max told so far; a tap for each new one, if the run screen asks (as the Apple Watch does). */
    private var maxTold = 0.0

    private fun maxTap(t: Double) {
        if (!RunPrefs.screen.value.maxHaptic) return
        val m = stats.max5(t) ?: return
        if (m > maxTold + 0.2 && stats.speed(t) == m) {
            buzz(longArrayOf(0, 60))
            maxTold = m
        } else if (m < maxTold) {
            maxTold = m
        }
    }

    private fun buzz(pattern: LongArray) {
        runCatching {
            ctx.getSystemService(Vibrator::class.java)?.vibrate(VibrationEffect.createWaveform(pattern, -1))
        }
    }

    internal fun notification(): Notification {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm?.createNotificationChannel(NotificationChannel("run", "Recording a run", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(
            ctx, 0, Intent(ctx, config.activity).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = NotificationCompat.Builder(ctx, "run")
            .setSmallIcon(config.icon)
            .setContentTitle("Recording a run")
            .setContentText("Downwind Pro")
            .setContentIntent(open)
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_WORKOUT)
        config.ongoing(ctx, NOTE_ID, b, open)
        return b.build()
    }

    /** Location, and health when heart rate is allowed: what the service may run as. */
    internal fun serviceTypes(): Int {
        var types = 0
        if (granted(Manifest.permission.ACCESS_FINE_LOCATION)) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        if (config.heartRate && Build.VERSION.SDK_INT >= 34 && granted(Manifest.permission.BODY_SENSORS)) {
            types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH
        }
        return types
    }
}

/** Keeps the app running while a run records: the ongoing notification and nothing else. */
class RecorderService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        var note: String? = null
        val ok = runCatching {
            startForeground(Recorder.NOTE_ID, Recorder.notification(), Recorder.serviceTypes())
        }.recoverCatching {
            // Restarted from the background, where location may not start a service: health alone.
            if (Recorder.config.heartRate && Build.VERSION.SDK_INT >= 34) {
                startForeground(Recorder.NOTE_ID, Recorder.notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH)
                note = "foreground as health only (location refused: ${it.message}); GPS may stop with the screen off"
            } else {
                throw it
            }
        }.isSuccess
        if (!ok) {
            stopSelf() // the app resumes the run next time it's opened
            return START_NOT_STICKY
        }
        // A null intent: Android restarted the sticky service after the process died.
        Recorder.attached(this, restarted = intent == null, note = note)
        return START_STICKY
    }
}
