package pro.downwind.wear.feed

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

// Recording a run: the pieces that need no sensors, network or keys, so the
// JVM tests cover them. The recorder service (pro.downwind.wear.record) feeds
// fixes and heart rate in; everything else comes out of the journal.
// Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Recording.swift, same journal lines:
//
//   {"k":"start","s":{session, started, spot, foil, board, live, app}}
//   {"k":"f","f":{t, lat, lon, acc, spd, crs, alt}}      a GPS fix
//   {"k":"h","h":{t, bpm}}                                 a heart rate sample
//   {"k":"spot","spot":"kihei"}                            the spot, once known
//   {"k":"dest","dest":{name, lat, lon}}                   where they're headed (no dest: none)
//   {"k":"ev","ev":{t, e, d}}                              something the recorder saw (RecorderEvent)
//   {"k":"pin","pin":{t, name}}                            the rider marked this moment (Pin)
//   {"k":"end","t":1733170000.0}                           Stop (or auto stop)
//
// A crash can leave half a line at the end; reading skips any line it can't
// decode, and reopening starts a fresh line first.

val recJson = Json {
    explicitNulls = false
    ignoreUnknownKeys = true
    coerceInputValues = true
}

/** For live batches: nulls are sent (a destination taken back clears it on the server). */
val liveJson = Json {
    encodeDefaults = true
    explicitNulls = true
    ignoreUnknownKeys = true
}

/** Where a rider means to finish (dwp #62): a beach, by name and center. */
@Serializable
data class Destination(
    val name: String,
    val lat: Double,
    val lon: Double,
    /** A route picked with it (#160, Routes.Route.route): guidance follows it from the first fix. Null: a beach only. */
    val route: String? = null,
) {
    constructor(b: Beach) : this(b.name, b.lat, b.lon)

    /** Heading to a route's finish, guided along it. */
    constructor(r: Routes.Route) : this(r.finish.name ?: r.name, r.finish.lat, r.finish.lon, r.route)
}

/** One GPS fix. Times are epoch seconds. */
@Serializable
data class Fix(
    val t: Double,
    val lat: Double,
    val lon: Double,
    /** Horizontal accuracy in meters. */
    val acc: Double? = null,
    /** Speed over ground in m/s (null when the GPS had none). */
    val spd: Double? = null,
    val crs: Double? = null,
    val alt: Double? = null,
) {
    /** Finite and on the globe: anything else never leaves the watch. */
    val valid: Boolean
        get() = t.isFinite() && lat.isFinite() && lon.isFinite() && abs(lat) <= 90 && abs(lon) <= 180 &&
            !(lat == 0.0 && lon == 0.0)
}

/** One heart rate sample. */
@Serializable
data class Beat(val t: Double, val bpm: Double)

/**
 * Something the recorder saw happen that could explain a gap in the track:
 * the service restarted, a late tick, GPS errors and restarts, power saving,
 * heat. They go in the journal and the GPX, so every gap in a run comes with
 * its reason. Mirrors DwpFeed's RecorderEvent.
 */
@Serializable
data class RecorderEvent(
    val t: Double,
    /**
     * What happened, a short fixed word: start, suspended, relaunched, orphan,
     * service, wake, gps, gps-restart, gps-error, gnss, power-save, idle,
     * thermal, battery, land-ask.
     */
    val e: String,
    /** Detail in words, for a person reading it. */
    val d: String? = null,
)

/**
 * A moment the rider marked during the run: the stem button (dwp #193,
 * like the Apple Watch's Action button), or a quick message sent (named
 * "📤 Sent: …"). Mirrors DwpFeed's Pin.
 */
@Serializable
data class Pin(
    val t: Double,
    /** What it was, when not a press. */
    val name: String? = null,
)

/** What's known at Start. */
@Serializable
data class RunHeader(
    /** A UUID: the live session and the upload id. */
    val session: String = UUID.randomUUID().toString().uppercase(),
    val started: Double,
    val spot: Spot? = null,
    val foil: String? = null,
    val board: String? = null,
    /** Followers can see it. */
    val live: Boolean = true,
    /** "wear/<version>", the upload's source. */
    val app: String,
    /** The beach they mean to finish at (#62), changeable mid-run. */
    val destination: Destination? = null,
    /** What the run is (dwp #100): an activity slug (null: a SUP foil, as before there was a choice). */
    val activity: String? = null,
    /** Whether it's a downwinder (null: yes). */
    val downwind: Boolean? = null,
    /** Gear of kinds other than foil and board (kind → name), e.g. a wing. */
    val gear: Map<String, String>? = null,
) {
    /** What the run is: the activity, Downwind, and GearPicks.final's picks (foil and board in their own fields). */
    fun withChoice(choice: ActivityChoice, picks: Map<String, String>): RunHeader {
        val extra = picks.filterKeys { it != "foil" && it != "board" }
        return copy(activity = choice.slug, downwind = choice.downwind, foil = picks["foil"], board = picks["board"],
            gear = extra.ifEmpty { null })
    }
}

@Serializable
private data class JournalLine(
    val k: String,
    val s: RunHeader? = null,
    val f: Fix? = null,
    val h: Beat? = null,
    val spot: Spot? = null,
    val t: Double? = null,
    val dest: Destination? = null,
    val ev: RecorderEvent? = null,
    val pin: Pin? = null,
)

/** A run as read back from its journal. */
data class RunRecord(
    val header: RunHeader,
    val fixes: List<Fix> = emptyList(),
    val beats: List<Beat> = emptyList(),
    /** When Stop was pressed; null if the run never ended (crash, dead battery). */
    val ended: Double? = null,
    /** What the recorder saw along the way (RecorderEvent). */
    val events: List<RecorderEvent> = emptyList(),
    /** Moments the rider marked (Pin), in order. */
    val pins: List<Pin> = emptyList(),
) {
    val lastTime: Double
        get() = maxOf(fixes.lastOrNull()?.t ?: header.started, beats.lastOrNull()?.t ?: header.started)

    /** The journal's last sign of life: a fix, a beat or an event. */
    val lastAlive: Double
        get() = maxOf(lastTime, events.lastOrNull()?.t ?: header.started)

    /** Stretches with no GPS fix for longer than `over` seconds: (from, to). */
    fun gaps(over: Double = 10.0): List<Pair<Double, Double>> =
        fixes.zipWithNext().filter { (a, b) -> b.t - a.t > over }.map { (a, b) -> a.t to b.t }

    /** The heart rate nearest `t`, within `within` seconds. */
    fun bpm(t: Double, within: Double = 10.0): Int? = nearest(beats, t, within)?.bpm?.roundToInt()

    /**
     * The run cut at the last movement (plus `grace` seconds), like the
     * bot's trims: a watch left running on the beach adds nothing.
     */
    fun trimmed(grace: Double = 30.0): RunRecord {
        val stats = RunStats(header.started)
        for (f in fixes) stats.add(f)
        val last = stats.lastMoved ?: return this
        val cut = last + grace
        return copy(
            fixes = fixes.filter { it.t <= cut },
            beats = beats.filter { it.t <= cut },
            ended = ended?.let { minOf(it, cut) },
        )
    }

    /**
     * A GPX 1.1 track with heart rate on each point (Garmin's
     * TrackPointExtension, which the import already reads).
     */
    fun gpx(): ByteArray {
        val s = StringBuilder(fixes.size * 220 + 512)
        s.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
        s.append("<gpx version=\"1.1\" creator=\"Downwind Pro ${escape(header.app)}\" ")
        s.append("xmlns=\"http://www.topografix.com/GPX/1/1\" ")
        s.append("xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\" ")
        s.append("xmlns:dwp=\"https://downwind.pro/xmlschemas/recorder/v1\">\n")
        s.append("<metadata><time>${time(header.started)}</time>${extensionsXml()}</metadata>\n")
        s.append(pinsXml())
        s.append("<trk><name>${escape(name)}</name><type>${escape(header.activity ?: "sup")}</type><trkseg>\n")
        for (f in fixes) {
            if (!f.valid) continue
            s.append("<trkpt lat=\"").append(coord(f.lat)).append("\" lon=\"").append(coord(f.lon)).append("\">")
            f.alt?.takeIf { it.isFinite() }?.let { s.append("<ele>").append(String.format(Locale.US, "%.1f", it)).append("</ele>") }
            s.append("<time>").append(time(f.t)).append("</time>")
            bpm(f.t)?.let {
                s.append("<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>").append(it)
                    .append("</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>")
            }
            s.append("</trkpt>\n")
        }
        s.append("</trkseg></trk>\n</gpx>\n")
        return s.toString().toByteArray()
    }

    /**
     * Each pin as a GPX waypoint (type "pin") at the valid fix nearest its
     * time, so any GPX tool shows it; db/recorder.py pins() reads them into
     * run_pins. A pin with no fix at all has nowhere to go.
     */
    fun pinsXml(): String {
        val valid = fixes.filter { it.valid }
        val s = StringBuilder()
        for (p in pins) {
            val f = valid.minByOrNull { abs(it.t - p.t) } ?: continue
            s.append("<wpt lat=\"${coord(f.lat)}\" lon=\"${coord(f.lon)}\"><time>${time(p.t)}</time>")
            s.append("<name>${escape(p.name ?: "Marked " + local(p.t, pinFormat))}</name><type>pin</type></wpt>\n")
        }
        return s.toString()
    }

    /**
     * The metadata's extensions: what the run is (runXml) and what the
     * recorder saw (recorderXml), or nothing when there's neither.
     */
    fun extensionsXml(): String {
        val parts = runXml() + recorderXml()
        return if (parts.isEmpty()) "" else "\n<extensions>$parts</extensions>\n"
    }

    /**
     * What the run is (dwp #100), for the import (db/recorder.py run_info):
     * the activity, whether it was a downwinder, and gear of kinds other
     * than foil and board. Nothing for a run started before there was a choice.
     */
    fun runXml(): String {
        val gear = header.gear ?: emptyMap()
        if (header.activity == null && header.downwind == null && gear.isEmpty()) return ""
        val s = StringBuilder("<dwp:run activity=\"${escape(header.activity ?: Activity.DEFAULT)}\" ")
        s.append("downwind=\"${header.downwind ?: true}\">\n")
        for ((kind, name) in gear.toSortedMap()) {
            if (!GearPicks.isName(name)) continue
            s.append("<dwp:gear kind=\"${escape(kind)}\">${escape(GearName.shown(name))}</dwp:gear>\n")
        }
        return s.append("</dwp:run>\n").toString()
    }

    /**
     * The recorder's events and the track's GPS gaps (#83), in the
     * metadata's extensions (the import reads only trkpts, so they ride
     * along to the server's copy of the upload).
     */
    fun recorderXml(): String {
        val gs = gaps()
        if (events.isEmpty() && gs.isEmpty()) return ""
        val s = StringBuilder("<dwp:recorder>\n")
        for (e in events) {
            s.append("<dwp:event time=\"${time(e.t)}\" kind=\"${escape(e.e)}\">${escape(e.d ?: "")}</dwp:event>\n")
        }
        for ((from, to) in gs) {
            // Heart rate reaches the app only while it runs: beats in a gap
            // mean the app was alive and only GPS was missing.
            val n = beats.count { it.t > from && it.t < to }
            s.append("<dwp:gap from=\"${time(from)}\" to=\"${time(to)}\" ")
            s.append("seconds=\"${(to - from).roundToInt()}\" beats=\"$n\"/>\n")
        }
        return s.append("</dwp:recorder>").toString()
    }

    /** "2026-12-02 10:18 Kīhei", in Hawaii time. */
    val name: String
        get() {
            val w = local(header.started, nameFormat)
            return header.spot?.let { "$w ${it.label}" } ?: w
        }

    /** "2026-12-02 1018 Kihei.gpx". */
    val fileName: String
        get() {
            val w = local(header.started, fileFormat)
            val spot = when (header.spot) {
                Spot.KIHEI -> " Kihei"
                Spot.MALIKO -> " Maliko"
                null -> ""
            }
            return "$w$spot.gpx"
        }

    /** Start, end, distance and points of the track as uploaded. */
    fun summary(): GPXSummary {
        val pts = fixes.filter { it.valid }
        var m = 0.0
        for (i in 1 until pts.size) m += RunStats.meters(pts[i - 1], pts[i])
        return GPXSummary(pts.firstOrNull()?.t, pts.lastOrNull()?.t, m, pts.size, header.activity)
    }

    companion object {
        private val nameFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm").withZone(FeedTime.hawaii)
        private val fileFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HHmm").withZone(FeedTime.hawaii)
        private val pinFormat = DateTimeFormatter.ofPattern("HH:mm:ss").withZone(FeedTime.hawaii)
        private val timeFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

        fun read(bytes: ByteArray): RunRecord? {
            var rec: RunRecord? = null
            val fixes = ArrayList<Fix>()
            val beats = ArrayList<Beat>()
            val events = ArrayList<RecorderEvent>()
            val pins = ArrayList<Pin>()
            var spot: Spot? = null
            var dest: Destination? = null
            var destSet = false
            var ended: Double? = null
            for (line in String(bytes).split('\n')) {
                if (line.isBlank()) continue
                val l = runCatching { recJson.decodeFromString(JournalLine.serializer(), line) }.getOrNull() ?: continue
                when (l.k) {
                    "start" -> if (rec == null && l.s != null) rec = RunRecord(l.s)
                    "f" -> l.f?.let { fixes += it }
                    "h" -> l.h?.let { beats += it }
                    "ev" -> l.ev?.let { events += it }
                    "pin" -> l.pin?.let { pins += it }
                    "spot" -> spot = l.spot
                    "dest" -> { dest = l.dest; destSet = true }
                    "end" -> ended = l.t
                }
            }
            val r = rec ?: return null
            var header = if (spot != null) r.header.copy(spot = spot) else r.header
            if (destSet) header = header.copy(destination = dest)
            return r.copy(header = header,
                fixes = fixes, beats = beats, ended = ended, events = events, pins = pins)
        }

        fun nearest(beats: List<Beat>, t: Double, within: Double): Beat? {
            // Binary search for the first beat at or after t.
            var lo = 0
            var hi = beats.size
            while (lo < hi) {
                val mid = (lo + hi) / 2
                if (beats[mid].t < t) lo = mid + 1 else hi = mid
            }
            var best: Beat? = null
            for (i in listOf(lo - 1, lo)) {
                if (i < 0 || i >= beats.size) continue
                val d = abs(beats[i].t - t)
                if (d <= within && (best == null || d < abs(best.t - t))) best = beats[i]
            }
            return best
        }

        fun local(t: Double, f: DateTimeFormatter): String = f.format(Instant.ofEpochMilli((t * 1000).toLong()))

        fun time(t: Double): String = timeFormat.format(Instant.ofEpochMilli(Math.round(t * 1000)))

        fun coord(v: Double): String = String.format(Locale.US, "%.7f", v)

        fun escape(s: String): String =
            s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
    }
}

/**
 * The run's journal file. Every write goes to the file at once; `sync`
 * forces it to storage every few seconds, so a crash or a dead battery
 * loses at most those seconds.
 */
class Journal private constructor(val file: File, private val out: FileOutputStream) {
    private var lastSync = 0L

    companion object {
        /** How often appends are forced to storage. */
        const val SYNC_EVERY_MS = 5_000L

        /** A new journal starting with `header`. */
        fun create(file: File, header: RunHeader): Journal {
            file.parentFile?.mkdirs()
            val j = Journal(file, FileOutputStream(file, false))
            j.write(JournalLine("start", s = header))
            j.sync(force = true)
            return j
        }

        /** Carry on writing an existing journal (crash recovery). */
        fun reopen(file: File): Journal {
            RandomAccessFile(file, "rw").use { raf ->
                val len = raf.length()
                if (len > 0) {
                    raf.seek(len - 1)
                    if (raf.read() != '\n'.code) {
                        raf.seek(len)
                        raf.write('\n'.code) // close off a torn line
                    }
                }
            }
            return Journal(file, FileOutputStream(file, true))
        }
    }

    fun append(f: Fix) = write(JournalLine("f", f = f))
    fun append(b: Beat) = write(JournalLine("h", h = b))
    fun spot(s: Spot) = write(JournalLine("spot", spot = s))

    fun destination(d: Destination?) = write(JournalLine("dest", dest = d))

    /** Events go to storage at once: the next thing may be the app dying. */
    fun event(e: RecorderEvent) {
        write(JournalLine("ev", ev = e))
        sync(force = true)
    }

    /** A pin goes to storage at once, like an event: it was pressed for. */
    fun pin(p: Pin) {
        write(JournalLine("pin", pin = p))
        sync(force = true)
    }

    fun end(t: Double) {
        write(JournalLine("end", t = t))
        sync(force = true)
    }

    private fun write(l: JournalLine) {
        out.write((recJson.encodeToString(JournalLine.serializer(), l) + "\n").toByteArray())
        sync()
    }

    fun sync(force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && now - lastSync < SYNC_EVERY_MS) return
        runCatching { out.fd.sync() }
        lastSync = now
    }

    fun close() {
        sync(force = true)
        runCatching { out.close() }
    }
}

// Speed, distance and max speed while riding

/** A speed at a time. */
data class Sample(val t: Double, val v: Double)

/**
 * Running numbers for the run screen, fed one fix at a time.
 *
 * Glitches: a fix's speed counts only when its accuracy is within
 * GOOD_ACCURACY and the jump from the last good fix is possible (under
 * FASTEST), similar to the site's speed_exclusions. Speed is the average
 * over the last 3 s, so one bad fix can't make a top speed by itself.
 */
class RunStats(val started: Double) {
    companion object {
        const val GOOD_ACCURACY = 20.0
        const val FASTEST = 25.0      // m/s, 90 km/h
        const val MOVING = 1.0        // m/s
        const val WINDOW = 3.0        // s, for speed
        const val MAX_WINDOW = 300.0  // s, for the recent max

        fun meters(a: Fix, b: Fix): Double = meters(a.lat, a.lon, b.lat, b.lon)

        fun meters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
            val r = 6_371_000.0
            val rad = Math.PI / 180
            val dLat = (lat2 - lat1) * rad
            val dLon = (lon2 - lon1) * rad
            val h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * rad) * cos(lat2 * rad) * sin(dLon / 2) * sin(dLon / 2)
            return 2 * r * asin(min(1.0, sqrt(h)))
        }
    }

    var meters = 0.0
        private set
    var lastFix: Fix? = null
        private set
    /** Last time the 3 s speed was at least MOVING. */
    var lastMoved: Double? = null
        private set
    /** Best 3 s speed of the whole run. */
    var best: Double? = null
        private set
    private var lastGood: Fix? = null
    /** Fixes refused in a row as impossible jumps; enough of them and the new place is believed. */
    private var jumps = 0
    private val recent = ArrayDeque<Sample>()
    private val speeds = ArrayDeque<Sample>()
    /** Distance and paddle ups on foil (#102). */
    val foil = FoilIslands()

    fun add(f: Fix) {
        if (!f.valid) return
        lastFix = f
        if ((f.acc ?: 0.0) > GOOD_ACCURACY) return
        var v = f.spd?.takeIf { it >= 0 && it.isFinite() }
        val g = lastGood
        if (g != null) {
            val dt = f.t - g.t
            if (dt <= 0) return
            val d = meters(g, f)
            if (d / dt > FASTEST) { // a jump no rider makes
                jumps += 1
                if (jumps < 5) return
                v = null
            } else {
                meters += d
                if (v == null) v = d / dt
            }
        }
        jumps = 0
        lastGood = f
        if (v == null || v > FASTEST) return
        foil.add(f.t, v, meters)
        recent.addLast(Sample(f.t, v))
        while (recent.isNotEmpty() && recent.first().t <= f.t - WINDOW) recent.removeFirst()
        val avg = recent.sumOf { it.v } / recent.size
        speeds.addLast(Sample(f.t, avg))
        while (speeds.isNotEmpty() && speeds.first().t <= f.t - MAX_WINDOW) speeds.removeFirst()
        best = maxOf(best ?: avg, avg)
        if (avg >= MOVING) lastMoved = f.t
    }

    /** The 3 s speed, if the last good fix is recent. */
    fun speed(now: Double): Double? {
        val s = speeds.lastOrNull() ?: return null
        return if (now - s.t <= 5) s.v else null
    }

    /** The top 3 s speed in the last 5 minutes. */
    fun max5(now: Double): Double? = speeds.filter { it.t > now - MAX_WINDOW }.maxOfOrNull { it.v }
}

// Which spot

/** Where each spot's runs happen, roughly mid-run. */
private val centers = mapOf(Spot.KIHEI to (20.75 to -156.46), Spot.MALIKO to (20.93 to -156.33))

/** The spot a run at this position is at, if it's near one (within 15 km). */
fun spotNear(lat: Double, lon: Double): Spot? =
    Spot.entries.map { s -> s to centers.getValue(s).let { RunStats.meters(lat, lon, it.first, it.second) } }
        .filter { it.second < 15_000 }.minByOrNull { it.second }?.first

// Live batches (POST /app/live)

/** One point as dwp-api's /app/live takes it: whole seconds, speed in m/s. */
@Serializable
data class LivePoint(val t: Long, val lat: Double, val lon: Double, val spd: Double? = null, val hr: Int? = null)

/**
 * Still recording, with no new fix (GPS out): when, and the heart rate then,
 * so followers see the rider isn't gone (dwp-api keeps the run live).
 */
@Serializable
data class LiveAlive(val t: Long, val hr: Int? = null)

@Serializable
data class LiveBody(
    val key: String,
    val session: String,
    val spot: String? = null,
    val started: String,
    val points: List<LivePoint>,
    val ended: Boolean? = null,
    /** Quick messages not yet acknowledged (#202), oldest first; null: none. */
    val messages: List<LiveMessage>? = null,
    /** The run's gear and destination (#60, #62), null when none. */
    val foil: String? = null,
    val board: String? = null,
    val destination: Destination? = null,
    /** The rider's map emoji (MapEmoji), null when none. */
    val emoji: String? = null,
    /** Asks for riders nearby in the reply (Nearby): the newest point time from earlier replies; null: not asked. */
    val near: Double? = null,
    /** Whether the run is a downwind (null: yes). Only downwinds get an automatic went. */
    val downwind: Boolean? = null,
    /** The run's activity slug (dwp #116): crews hear about the activities they picked; null: any. */
    val activity: String? = null,
    /** No new points: still recording (null: not said). */
    val alive: LiveAlive? = null,
    /** Fills another device's session of the same run (the watch's, dwp #149); null: its own. */
    val filler: Boolean? = null,
    /** The picked route's guidance (Live.route, dwp #170): left out when null, JsonNull when none picked. */
    @OptIn(ExperimentalSerializationApi::class)
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val route: JsonElement? = null,
    /** Escort messages acknowledged (#171), until the server has them; null: left out. */
    val acks: List<String>? = null,
    /** Escort messages this device took to show (#171 receipts), until the server has them; null: left out. */
    val got: List<String>? = null,
    /** Every pin of the run so far (dwp #194), sent again with each batch; null: none. */
    val pins: List<Pin>? = null,
    /** A test run (the emulator): its messages reach only the rider's own devices; null: a real run. */
    val test: Boolean? = null,
)

object Live {
    /** dwp-api's cap per batch. */
    const val MAX_POINTS = 900

    /** dwp-api's cap on pins per batch. */
    const val MAX_PINS = 200

    private val isoFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ssXXX").withZone(FeedTime.hawaii)

    fun body(key: String, h: RunHeader, points: List<LivePoint>, ended: Boolean, near: Double? = null,
             alive: LiveAlive? = null, route: RouteNow? = null, acks: List<String> = emptyList(), got: List<String> = emptyList(),
             emoji: String? = null, messages: List<LiveMessage> = emptyList(), pins: List<Pin> = emptyList()) =
        LiveBody(key, h.session, h.spot?.file, iso(h.started), points, if (ended) true else null,
            messages = messages.ifEmpty { null }, foil = h.foil, board = h.board, destination = h.destination, emoji = MapEmoji.clean(emoji), near = near,
            downwind = h.downwind, activity = h.activity ?: Activity.DEFAULT, alive = alive, route = route(h.destination?.route, route), acks = acks.ifEmpty { null }, got = got.ifEmpty { null },
            pins = pins.takeLast(MAX_PINS).ifEmpty { null })

    /**
     * What a batch says of the picked route (dwp #170), so the live map and
     * the rooms can say who's off course: null leaves it out (no guidance
     * yet: the server keeps what it had), JsonNull clears it (none picked).
     */
    fun route(picked: String?, now: RouteNow?): JsonElement? {
        picked ?: return JsonNull
        val g = now?.guidance ?: return null
        return buildJsonObject {
            put("id", picked)
            put("name", now.name)
            put("state", g.state.id)
            put("side", if (g.state == Guidance.State.ON) null else g.side.id)
            put("edge_m", Math.round(g.edgeMeters * 10) / 10.0)
        }
    }

    /**
     * The phone's points for its watch's live session (dwp #149): the
     * server keeps them only where the watch has had nothing for a while,
     * and takes nothing else from them (gear, destination, the end).
     */
    fun fill(key: String, watchSession: String, h: RunHeader, points: List<LivePoint>) =
        LiveBody(key, watchSession, null, iso(h.started), points, filler = true)

    /**
     * No fix for `after` seconds while still recording: what to tell
     * followers instead (the heart rate of the last minute, if any).
     */
    fun alive(fixes: List<Fix>, beats: List<Beat>, started: Double, now: Double, after: Double = 30.0): LiveAlive? {
        if (now - (fixes.lastOrNull()?.t ?: started) < after) return null
        val hr = RunRecord.nearest(beats, now, 60.0)?.bpm?.roundToInt()?.takeIf { it in 20..250 }
        return LiveAlive(now.toLong(), hr)
    }

    /**
     * The points after `after` (the server's `last`), oldest first, at most
     * `limit`. One per second (the last fix in a second wins); invalid fixes
     * are dropped, since one bad point fails the whole batch.
     */
    fun points(fixes: List<Fix>, beats: List<Beat>, after: Long, limit: Int = MAX_POINTS): List<LivePoint> {
        val out = ArrayList<LivePoint>()
        // Fixes are in time order: start near the end rather than walk a long run.
        var i = fixes.size
        while (i > 0 && fixes[i - 1].t.toLong() > after) i--
        while (i < fixes.size) {
            val f = fixes[i++]
            if (!f.valid || f.t.toLong() <= after) continue
            val t = f.t.toLong()
            val spd = f.spd?.takeIf { it >= 0 && it <= 60 && it.isFinite() }?.let { Math.round(it * 100) / 100.0 }
            val hr = RunRecord.nearest(beats, f.t, 15.0)?.bpm?.roundToInt()?.takeIf { it in 20..250 }
            val p = LivePoint(t, f.lat, f.lon, spd, hr)
            if (out.lastOrNull()?.t == t) out[out.size - 1] = p else out += p
            if (out.size > limit) {
                out.removeAt(out.size - 1)
                break
            }
        }
        return out
    }

    /** ISO 8601 with the Hawaii offset, e.g. 2026-12-02T10:18:34-10:00. */
    fun iso(t: Double): String = isoFormat.format(Instant.ofEpochSecond(t.toLong()))
}

/**
 * On foil as db/run-stats.sql (and the web's timeline.js) counts it: over
 * 11 km/h is up, slower spells under 15 s are bridged, and an island with at
 * least 30 s actually over 11 km/h is a paddle up. Counted as the fixes come,
 * so the run screen can show it (#102). Change all three together; mirrors
 * DwpFeed's FoilIslands.
 */
class FoilIslands {
    companion object {
        const val FOILING = 11 / 3.6  // m/s
        const val BRIDGE = 15.0       // s
        const val PADDLE_UP = 30.0    // s over foiling speed
    }

    private var doneMeters = 0.0
    private var doneUps = 0
    /** Where (time, run meters) the open island started, and its last fast fix. */
    private var start: Pair<Double, Double>? = null
    private var last: Pair<Double, Double>? = null
    private var fastSec = 0.0
    private var slowFrom: Double? = null
    private var slowTo: Double? = null
    private var lastWasFast = false

    fun add(t: Double, v: Double, meters: Double) {
        val fast = v > FOILING
        try {
            if (!fast) {
                if (start != null) {
                    if (slowFrom == null) slowFrom = t
                    slowTo = t
                }
                return
            }
            val a = slowFrom
            val b = slowTo
            if (a != null && b != null && b - a >= BRIDGE) close()
            val l = last
            if (start == null) start = t to meters
            else if (lastWasFast && l != null) fastSec += maxOf(0.0, t - l.first)
            last = t to meters
            slowFrom = null
            slowTo = null
        } finally {
            lastWasFast = fast
        }
    }

    private fun close() {
        val s = start
        val l = last
        if (s != null && l != null) {
            doneMeters += l.second - s.second
            if (fastSec >= PADDLE_UP) doneUps += 1
        }
        start = null
        last = null
        fastSec = 0.0
    }

    /** Meters on foil so far. */
    val meters: Double
        get() {
            val s = start
            val l = last
            return if (s != null && l != null) doneMeters + l.second - s.second else doneMeters
        }

    /** Paddle ups so far, the one under way once it's long enough. */
    val paddleUps: Int get() = doneUps + if (start != null && fastSec >= PADDLE_UP) 1 else 0
}

/**
 * One entry of the rider's list of quick messages (#63, #202): the watch
 * sends one from a run with the next live batch. Mirrors QuickMessage in
 * apps/apple/DwpFeed/Sources/DwpFeed/Recording.swift.
 */
@Serializable
data class QuickMessage(
    val id: String,
    val text: String,
    val urgent: Boolean = false,
    val emoji: String? = null,
    val color: String? = null,
    val ack: Boolean? = null,
) {
    /** Its emoji: Need help's own, else what the rider picked, else the neutral 💬. */
    val symbol: String get() = if (urgent) "🆘" else emoji ?: "💬"
    /** Its color: Need help's red, else what the rider picked, else the neutral gray. */
    val tint: HintColor get() = if (urgent) HintColor.RED else color?.let { HintColor.of(it) } ?: HintColor.GRAY
    /** It asks crew-mates to acknowledge it: only Need help does (Dustin 2026-12-29); `ack` from an earlier build is passed over. */
    val needsAck: Boolean get() = urgent

    /** What goes in a batch, sent at t. */
    fun live(t: Double, id: String = UUID.randomUUID().toString()): LiveMessage =
        LiveMessage(id, t, clean(text), urgent, symbol, tint.id, if (needsAck) true else null)

    companion object {
        /** dwp-api's limit on a message's text. */
        const val MAX_LENGTH = 40

        /** The list a new install starts with, until the rider edits it on the phone (RunPrefs.quickMessages). */
        val STARTING = listOf(
            QuickMessage("a-while", "Going to be a while", emoji = "⏳", color = "blue"),
            QuickMessage("ok", "I'm OK", emoji = "👍", color = "green"),
            QuickMessage("heading-in", "Heading in", emoji = "⬇️", color = "teal"),
            QuickMessage("pick-me-up", "Pick me up", emoji = "🚙", color = "yellow"),
            QuickMessage("help", "Need help", urgent = true),
        )

        /** Text the server takes: trimmed, one line, at most MAX_LENGTH code points. */
        fun clean(text: String): String {
            val one = text.filter { !it.isISOControl() }.trim()
            val n = one.codePointCount(0, one.length)
            return if (n <= MAX_LENGTH) one else one.substring(0, one.offsetByCodePoints(0, MAX_LENGTH)).trim()
        }
    }
}
