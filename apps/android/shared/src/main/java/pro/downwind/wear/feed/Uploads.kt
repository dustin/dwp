package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// Runs recorded on the watch go to dwp-api's /app/uploads (live/app_uploads.py)
// and the Matrix bot imports them. Mirrors the state machine in
// apps/apple/DwpFeed/Sources/DwpFeed/Uploads.swift:
//
//   accepted   saved on the watch; not sent yet
//   queued     dwp-api has it, waiting for the bot
//   importing  the bot is on it
//   done       imported; the report is the bot's summary
//   failed     the report says why
//   trial      kept on the server for comparison, never imported (runs
//              recorded by the app while it's on trial)
//   held       (phone app, before dwp #149) recorded on the phone while the
//              watch recorded too, waiting for the watch's run; now sent
//              at once, like any other (the server merges the two)
//   backup     (phone app, before dwp #149) recorded on the phone, the
//              watch's run went instead: kept on the phone, never sent
//
// The Android phone app uses the same log for GPX files shared to it, its
// own recorded runs and the runs its watch hands it (same id as the
// watch's: dwp-api takes a resend of an id from any device of the same
// rider as the same upload).
//
// The foil and board can be changed at any time, whatever the state, the
// last change winning (UploadLog.setGear). Before the upload is on the
// server the change only needs saving; after, it goes to dwp-api too
// (POST /app/uploads/gear), which puts it on the run itself once the run is
// imported (gearPending until then).

/**
 * Foil and board names as the apps send them: a known name, "new <name>"
 * for one never ridden before, or "unspecified" for none yet (the run is
 * imported without it, to be set later).
 */
object GearName {
    const val UNSPECIFIED = "unspecified"

    fun isUnspecified(name: String?): Boolean = name?.trim()?.lowercase() == UNSPECIFIED

    /** For people: "new X" is X, "unspecified" (or none) "Unspecified". */
    fun shown(name: String?): String = when {
        name == null || isUnspecified(name) -> "Unspecified"
        name.startsWith("new ") -> name.removePrefix("new ")
        else -> name
    }
}

@Serializable
enum class UploadState(val rank: Int) {
    @SerialName("accepted") ACCEPTED(0),
    @SerialName("queued") QUEUED(1),
    @SerialName("importing") IMPORTING(2),
    @SerialName("done") DONE(3),
    @SerialName("failed") FAILED(3),
    @SerialName("trial") TRIAL(3),
    @SerialName("held") HELD(0),
    @SerialName("backup") BACKUP(3);

    /** Finished one way or the other: nothing more to send or ask. */
    val settled: Boolean get() = rank == 3
}

/** What the bot said: a summary like its Matrix reply, or why it failed. */
@Serializable
data class UploadReport(
    val text: String? = null,
    val url: String? = null,
    val run: String? = null,
    val why: String? = null,
    val published: Boolean? = null,
    val publishError: String? = null,
)

/** When a track starts and ends (epoch seconds) and how far it goes. */
@Serializable
data class GPXSummary(
    val start: Double? = null, val end: Double? = null, val meters: Double = 0.0, val points: Int = 0,
    /** What the run was, from the apps' dwp:run block (dwp #100): null for a GPX without one. */
    val activity: String? = null,
) {
    val duration: Double? get() = if (start != null && end != null) end - start else null

    companion object {
        /** null if it isn't a GPX track at all (a file shared to the phone app). */
        fun read(data: ByteArray): GPXSummary? = runCatching {
            val f = javax.xml.parsers.SAXParserFactory.newInstance()
            f.isNamespaceAware = false
            val h = GpxReader()
            f.newSAXParser().parse(java.io.ByteArrayInputStream(data), h)
            if (h.sawGpx) GPXSummary(h.start, h.end, h.meters, h.points, h.activity) else null
        }.getOrNull()
    }
}

private class GpxReader : org.xml.sax.helpers.DefaultHandler() {
    var sawGpx = false
    var start: Double? = null
    var end: Double? = null
    var meters = 0.0
    var points = 0
    var activity: String? = null
    private var sawRun = false
    private var last: Pair<Double, Double>? = null
    private var inPoint = false
    private var inTime = false
    private val text = StringBuilder()

    private fun local(q: String) = q.substringAfterLast(':')

    override fun startElement(uri: String?, localName: String?, qName: String, a: org.xml.sax.Attributes) {
        when (local(qName)) {
            "gpx" -> sawGpx = true
            "run" -> if (!sawRun) {
                sawRun = true
                activity = a.getValue("activity")?.takeIf { it.isNotEmpty() }
            }
            "trkpt" -> {
                inPoint = true
                val lat = a.getValue("lat")?.toDoubleOrNull()
                val lon = a.getValue("lon")?.toDoubleOrNull()
                if (lat != null && lon != null) {
                    last?.let { meters += RunStats.meters(it.first, it.second, lat, lon) }
                    last = lat to lon
                    points++
                }
            }
            "time" -> if (inPoint) {
                inTime = true
                text.setLength(0)
            }
        }
    }

    override fun characters(ch: CharArray, startAt: Int, length: Int) {
        if (inTime) text.append(ch, startAt, length)
    }

    override fun endElement(uri: String?, localName: String?, qName: String) {
        when (local(qName)) {
            "time" -> if (inTime) {
                inTime = false
                val t = runCatching { java.time.OffsetDateTime.parse(text.toString().trim()).toInstant() }.getOrNull()
                if (t != null) {
                    val s = t.toEpochMilli() / 1000.0
                    if (start == null) start = s
                    end = s
                }
            }
            "trkpt" -> inPoint = false
        }
    }
}

@Serializable
data class Upload(
    /** The run's session UUID: a resend finds the one already sent. */
    val id: String,
    val fileName: String,
    /** A GearName: known, "new <name>" or "unspecified". */
    val foil: String,
    /** null: the latest run's (only before import). */
    val board: String? = null,
    val summary: GPXSummary? = null,
    /** Epoch seconds: when the run started. */
    val created: Double,
    val state: UploadState = UploadState.ACCEPTED,
    val report: UploadReport? = null,
    val finished: Double? = null,
    /** "wear/<version>". */
    val source: String? = null,
    /** Kept for comparison on the server, never imported. */
    val trial: Boolean? = null,
    /** The notification about how it ended has gone out (phone app). */
    val told: Boolean = false,
    /** The foil or board was changed and the server hasn't heard yet. */
    val gearChanged: Boolean = false,
    /** The server has the change; the run doesn't yet. */
    val gearPending: Boolean = false,
    /** Why the server couldn't put the latest change on the run. */
    val gearError: String? = null,
    /** When the server will try a failed import again (dwp #84). */
    val retryAt: String? = null,
    /** The server has tried enough: the import failed on its side, and a person has to look (dwp #84). */
    val stuck: Boolean? = null,
    /** Which of the server's tries the state is about (dwp #84): 0, the server never took it. */
    val tries: Int? = null,
    /** "Try again" was tapped and the server hasn't heard yet (dwp #84). */
    val retryAsked: Boolean = false,
) {
    /** A gear change still on its way to the run. */
    val gearBusy: Boolean get() = gearChanged || gearPending

    /** Finished: nothing more to send or ask. A failed one a try of which is coming isn't — the server may yet import it. */
    val settled: Boolean get() = state.settled && !(state == UploadState.FAILED && retryAt != null) && !retryAsked

    /** A failed upload the server will try again: not finished, whatever its state says (dwp #84). */
    val retrying: Boolean get() = state == UploadState.FAILED && retryAt != null

    /** Recorded by a watch (Wear OS "wear/", Apple Watch "watch/"). */
    val fromWatch: Boolean get() = source?.startsWith("wear/") == true || source?.startsWith("watch/") == true

    /** Recorded by a phone app. */
    val fromPhone: Boolean get() = source?.startsWith("phone/") == true

    /** The two runs' times cross: the same run recorded twice. */
    fun overlaps(o: Upload): Boolean {
        val a = summary?.start ?: return false
        val b = summary?.end ?: return false
        val c = o.summary?.start ?: return false
        val d = o.summary?.end ?: return false
        return a < d && c < b
    }
}

/** The server's word on an upload (`upload` in the reply to it, and each of `state.uploads` in every /app reply). */
@Serializable
data class UploadStatus(
    val id: String,
    val state: UploadState,
    val report: UploadReport? = null,
    val foil: String? = null,
    val board: String? = null,
    val gearPending: Boolean? = null,
    val gearError: String? = null,
    /** When the server will try a failed import again, if it will (dwp #84). */
    val retryAt: String? = null,
    /** The server has tried enough and a person has to look (dwp #84). */
    val stuck: Boolean? = null,
    /** Which try this is about: newer than the device last heard of is a try again, older a late word to ignore (dwp #84). */
    val tries: Int? = null,
)

@Serializable
data class UploadStatuses(val uploads: List<UploadStatus> = emptyList())

/** POST /app/uploads' and /app/uploads/gear's reply (its `state` is the device's). */
@Serializable
data class UploadReply(val upload: UploadStatus)

/** All of this watch's runs, newest first, saved as one file. */
@Serializable
data class UploadLog(
    val uploads: List<Upload> = emptyList(),
    /** The app version that last sent again what the server never took ('revive'). */
    val revivedFor: String? = null,
) {
    companion object {
        /** How many settled uploads are kept, so their reports can be read. */
        const val KEEP = 10

        /** How long a phone run waits for the watch's copy of the same run (seconds). */
    }

    operator fun get(id: String): Upload? = uploads.firstOrNull { it.id == id }

    fun accept(u: Upload): UploadLog = if (get(u.id) != null) this else copy(uploads = listOf(u) + uploads)

    /** Not on the server yet. */
    val unsent: List<Upload> get() = uploads.filter { it.state == UploadState.ACCEPTED }

    /** On the server, not finished (or a gear change not on the run yet). */
    val waiting: List<Upload> get() = uploads.filter {
        it.state == UploadState.QUEUED || it.state == UploadState.IMPORTING || it.retrying
            || (it.gearPending && it.state != UploadState.TRIAL)
    }

    /** "Try again"s the server hasn't heard about (dwp #84). */
    val retryUnsent: List<Upload> get() = uploads.filter { it.retryAsked }

    /**
     * Failed uploads the server has, still asked about: it tries them again
     * itself, and an import of a copy can settle one (dwp #84).
     */
    val failedOnServer: List<Upload> get() = uploads.filter { it.state == UploadState.FAILED && it.tries != 0 }

    /** "Try again" on a failed upload: the same upload, sent to the server's retry (dwp #84). */
    fun askRetry(id: String): UploadLog = copy(
        uploads = uploads.map { if (it.id == id && it.state == UploadState.FAILED) it.copy(retryAsked = true) else it },
    )

    /** The server took the "Try again": its word on the upload. */
    fun retrySent(s: UploadStatus, now: Double): UploadLog =
        copy(uploads = uploads.map { if (it.id == s.id) it.copy(retryAsked = false) else it }).heard(s, now)

    /** The server doesn't have it to try again: send it again, the same upload. */
    fun retryUnknown(id: String): UploadLog = copy(
        uploads = uploads.map {
            if (it.id != id) it
            else it.copy(state = UploadState.ACCEPTED, retryAsked = false, report = null, finished = null, retryAt = null, stuck = null)
        },
    )

    /**
     * Once a new version of the app is running: failed uploads the server
     * may never have taken (refused before it had them, or from before the
     * app kept count), and whose file is still here, go again under the same
     * id (dwp #84). One the server has is answered as it stands and changes
     * nothing; one it never took is imported.
     */
    fun revive(version: String, has: (String) -> Boolean): UploadLog =
        if (revivedFor == version) this
        else copy(
            revivedFor = version,
            uploads = uploads.map {
                if (it.state == UploadState.FAILED && (it.tries == null || it.tries == 0) && !it.retryAsked && has(it.id)) {
                    it.copy(state = UploadState.ACCEPTED, finished = null, retryAt = null, stuck = null)
                } else {
                    it
                }
            },
        )

    /** Gear changes the server hasn't heard about, for uploads it has. */
    val gearUnsent: List<Upload> get() = uploads.filter { it.gearChanged && it.state.rank > 0 }

    /**
     * Change an upload's foil and board, whatever state it's in. Unless it
     * can't have reached the server (held, backup), the change goes there
     * too: even an upload being sent right now, with the old gear, gets it
     * once it's in.
     */
    fun setGear(id: String, foil: String, board: String?): UploadLog = copy(
        uploads = uploads.map {
            if (it.id != id) it
            else it.copy(
                foil = foil, board = board, gearError = null,
                gearChanged = it.gearChanged || (it.state != UploadState.HELD && it.state != UploadState.BACKUP),
            )
        },
    )

    /** The server took a gear change (foil, board as sent): unless it was changed again meanwhile, nothing more to send. */
    fun gearSent(s: UploadStatus, foil: String, board: String?, now: Double): UploadLog =
        sentWith(s.id, foil, board).heard(s, now)

    /** The upload went to the server with this gear: a change made before that needn't go again. */
    fun sentWith(id: String, foil: String, board: String?): UploadLog = copy(
        uploads = uploads.map { if (it.id == id && it.foil == foil && it.board == board) it.copy(gearChanged = false) else it },
    )

    /** Finished, and nobody's been told (phone app notifications). */
    val untold: List<Upload> get() = uploads.filter { it.settled && !it.told }

    /** Phone runs waiting to hear about the watch's. */
    val held: List<Upload> get() = uploads.filter { it.state == UploadState.HELD }

    /** Kept for comparison: still asked about now and then, since the server may import one later. */
    val trials: List<Upload> get() = uploads.filter { it.state == UploadState.TRIAL }

    /**
     * What the server said. A state never goes backwards (a late reply to an
     * earlier ask can't undo a later one), except that a trial the server
     * imports after all moves on (and is told about again), and out of
     * failed: an import can be tried again, so a failed upload takes what
     * the server says about a newer try (dwp #84). The iPhone takes a
     * "queued" for a trial too; here only importing or later counts, so a
     * late reply from before the trial can't undo it.
     */
    fun heard(s: UploadStatus, now: Double): UploadLog = copy(
        uploads = uploads.map { u0 ->
            // The server's gear, unless a change of ours is on its way.
            val u = if (u0.id != s.id || s.gearPending == null) u0
            else u0.copy(
                gearPending = s.gearPending, gearError = s.gearError,
                foil = if (!u0.gearChanged && s.foil != null) s.foil else u0.foil,
                board = if (!u0.gearChanged && s.foil != null) s.board else u0.board,
            )
            // Importing or finished, not a late "queued" from before it became a trial.
            val promoted = u.state == UploadState.TRIAL && s.state != UploadState.TRIAL && s.state.rank >= 2
            // Which try the word is about, against the one last heard of: > 0 a
            // newer try, < 0 a late word about an older one, which changes
            // nothing (dwp #84). Unknown (an older server or log): as if newer
            // when it leaves failed.
            val order = if (s.tries != null && u.tries != null) s.tries - u.tries else null
            // A failed one may be tried again, on a schedule or because its
            // gear changed, so a newer try stands and the upload is told again
            // how it ends. The server always says stuck, so only news counts:
            // hearing the same failure again (a gear change's reply) tells no
            // one twice.
            val newer = order?.let { it > 0 } ?: (s.state != UploadState.FAILED)
            val retrying = u.state == UploadState.FAILED
                && (newer || (s.state == UploadState.FAILED && (s.retryAt != u.retryAt
                    || (s.stuck == true && u.stuck != true))))
            if (u.id != s.id || (order != null && order < 0)) u
            else if (!(promoted || retrying || s.state.rank > u.state.rank)) u.copy(tries = u.tries ?: s.tries)
            else u.copy(
                state = s.state,
                tries = s.tries ?: u.tries,
                report = s.report ?: u.report,
                retryAt = s.retryAt,
                stuck = s.stuck,
                finished = if (s.state.settled) now else if (promoted || retrying) null else u.finished,
                told = if (promoted || retrying) false else u.told,
            )
        },
    )

    fun told(id: String): UploadLog = copy(uploads = uploads.map { if (it.id == id) it.copy(told = true) else it })

    /**
     * Phone runs an older version held for the watch's copy: sent now. A
     * run recorded on both goes up from both, and the server makes one run
     * of the two (dwp #149).
     */
    fun release(): UploadLog = copy(
        uploads = uploads.map { u -> if (u.state == UploadState.HELD) u.copy(state = UploadState.ACCEPTED) else u },
    )

    /** The server refused it outright (not a GPX, too big): failed here, and the server never took it (tries 0). */
    fun refused(id: String, why: String, now: Double): UploadLog =
        heard(UploadStatus(id, UploadState.FAILED, UploadReport(why = why), tries = 0), now)

    /**
     * Keep the newest KEEP settled uploads (and every unsettled one); returns
     * the ids dropped too. One the server never took is kept, file and all,
     * for a later version to send again (dwp #84).
     */
    fun prune(): Pair<UploadLog, List<String>> {
        val old = uploads.filter { it.settled && !it.gearBusy && !(it.state == UploadState.FAILED && it.tries == 0) }
            .drop(KEEP).map { it.id }.toSet()
        return copy(uploads = uploads.filterNot { it.id in old }) to old.toList()
    }
}

/**
 * How a failure stands: the server is trying it again, it has tried enough
 * and a person has to look, or nothing will change it (dwp #84). @why@ is
 * the bot's word on it, after a colon if there is one.
 */
fun failedLine(u: Upload, why: String?): String = when {
    u.retryAsked -> "⏳ Trying again"
    u.retrying -> "⏳ Will try again" + why.suffix()
    u.stuck == true -> "❌ Needs a look" + why.suffix()
    else -> "❌ " + (why ?: "Failed")
}

/** ": the reason", for a line that already says what happened. */
private fun String?.suffix(): String = this?.takeIf { it.isNotBlank() }?.let { ": " + it } ?: ""

/** "⏳ Sending to downwind.pro" and so on, for the run lists. */
fun Upload.stateLine(notLinked: Boolean): String = when (state) {
    UploadState.ACCEPTED -> if (notLinked) "⏳ Waiting for your name to be linked" else "⏳ Sending to downwind.pro"
    UploadState.QUEUED -> "⏳ Waiting to import"
    UploadState.IMPORTING -> "⏳ Importing"
    UploadState.DONE -> "✅ " + (report?.text?.lineSequence()?.firstOrNull()?.takeIf { it.isNotBlank() } ?: "Imported")
    UploadState.TRIAL -> "🧪 Kept for comparison"
    UploadState.FAILED -> failedLine(this, report?.why)
    UploadState.HELD -> "⌚ Waiting for your watch's copy of this run"
    UploadState.BACKUP -> "📱 Kept on the phone: your watch's run went instead"
}

// The rider's gear, from their published runs.csv

/** The foils and boards a rider has used, most recent first: the first of each is the default. */
@Serializable
data class Gear(
    val foils: List<String> = emptyList(),
    val boards: List<String> = emptyList(),
    /** When the newest run in it started (epoch seconds). */
    val latest: Double? = null,
    /** Basic stats for the phone's You page: all runs, and this (Hawaii) year's. */
    val stats: RiderStats? = null,
    /** Where they last went from each start beach (#62): RunPrefs.destination. */
    val trips: Map<String, Trip> = emptyMap(),
    /** What they usually ride from each start beach: RunHabits, RunPrefs.activityAt. */
    val habits: Map<String, BeachHabit> = emptyMap(),
) {
    companion object {
        /**
         * From runs.csv (db/export-lists.sql: ts as epoch seconds, foil,
         * board, distance_km, distance_on_foil in meters). `now` picks this year.
         */
        fun fromCsv(csv: String, now: java.time.Instant = java.time.Instant.now()): Gear {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return Gear()
            val ts = head.indexOf("ts")
            val foil = head.indexOf("foil")
            val board = head.indexOf("board")
            if (ts < 0 || foil < 0 || board < 0) return Gear()
            val lastFoil = HashMap<String, Double>()
            val lastBoard = HashMap<String, Double>()
            val sb = head.indexOf("start_beach")
            val eb = head.indexOf("end_beach")
            val elat = head.indexOf("end_lat")
            val elon = head.indexOf("end_lon")
            val trips = HashMap<String, Trip>()
            val act = head.indexOf("activity")
            val dw = head.indexOf("downwind")
            val ran = ArrayList<RunHabits.Ran>()
            fun text(row: List<String>, i: Int): String? = if (i in row.indices) row[i].trim().ifEmpty { null } else null
            val km = head.indexOf("distance_km")
            val onFoil = head.indexOf("distance_on_foil")
            val year = now.atZone(FeedTime.hawaii).year
            var all = RiderStats.Tally()
            var thisYear = RiderStats.Tally()
            var newest: Double? = null
            fun num(row: List<String>, i: Int): Double = if (i in row.indices) row[i].toDoubleOrNull() ?: 0.0 else 0.0
            fun use(raw: String, t: Double, d: HashMap<String, Double>) {
                val name = raw.trim()
                if (name.isEmpty() || name.lowercase() == "unknown" || GearName.isUnspecified(name)) return
                d[name] = maxOf(d[name] ?: t, t)
            }
            for (row in rows.drop(1)) {
                if (row.size <= maxOf(ts, foil, board)) continue
                val t = row[ts].toDoubleOrNull() ?: continue
                use(row[foil], t, lastFoil)
                use(row[board], t, lastBoard)
                newest = maxOf(newest ?: t, t)
                val s = text(row, sb)
                val e = text(row, eb)
                val la = text(row, elat)?.toDoubleOrNull()
                val lo = text(row, elon)?.toDoubleOrNull()
                if (s != null && e != null && la != null && lo != null && t >= (trips[s]?.t ?: -1.0)) {
                    trips[s] = Trip(Destination(e, la, lo), t)
                }
                // Older exports: every run a SUP foil downwind.
                if (s != null) {
                    ran += RunHabits.Ran(t, s, ActivityChoice(text(row, act) ?: Activity.DEFAULT, text(row, dw)?.lowercase() != "false"))
                }
                val k = num(row, km)
                val f = num(row, onFoil) / 1000
                all = all.add(k, f)
                if (java.time.Instant.ofEpochSecond(t.toLong()).atZone(FeedTime.hawaii).year == year) thisYear = thisYear.add(k, f)
            }
            fun order(d: Map<String, Double>) =
                d.entries.sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { it.key }).map { it.key }
            return Gear(
                order(lastFoil), order(lastBoard), newest,
                if (all.runs == 0) null else RiderStats(all, year, thisYear),
                trips,
                RunHabits.habits(ran),
            )
        }
    }
}

/** Where a rider last went from a beach, and when (#62); to null: they picked None. */
@Serializable
data class Trip(val to: Destination?, val t: Double)

@Serializable
data class RiderStats(val all: Tally, val year: Int, val thisYear: Tally) {
    @Serializable
    data class Tally(val runs: Int = 0, val km: Double = 0.0, val foilKm: Double = 0.0) {
        fun add(km: Double, foilKm: Double) = Tally(runs + 1, this.km + km, this.foilKm + foilKm)
    }
}

/** Just enough RFC 4180 CSV: quoted fields with commas, quotes and newlines. */
object Csv {
    fun parse(text: String): List<List<String>> {
        val rows = ArrayList<List<String>>()
        var row = ArrayList<String>()
        val field = StringBuilder()
        var quoted = false
        var i = 0
        while (i < text.length) {
            val c = text[i]
            if (quoted) {
                if (c == '"') {
                    if (i + 1 < text.length && text[i + 1] == '"') {
                        field.append('"')
                        i++
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else when (c) {
                '"' -> quoted = true
                ',' -> {
                    row += field.toString()
                    field.clear()
                }
                '\r' -> {}
                '\n' -> {
                    row += field.toString()
                    field.clear()
                    rows += row
                    row = ArrayList()
                }
                else -> field.append(c)
            }
            i++
        }
        if (field.isNotEmpty() || row.isNotEmpty()) {
            row += field.toString()
            rows += row
        }
        return rows
    }
}

/** One of the rider's runs (epoch seconds), where it went, and whether dwp has a workout's Health extras on it. */
@Serializable
data class RunSpan(val start: Double, val end: Double, val label: String? = null, val health: Boolean = false)

/**
 * The rider's runs, from their runs.csv (ts, duration_sec, start_beach,
 * end_beach, health_source), so the phone sends Health extras only for
 * workouts that go with a run, and can say which run each went on. Same as
 * apps/apple RunWindows.
 */
@Serializable
data class RunWindows(val runs: List<RunSpan> = emptyList()) {
    /** The run a workout from start to end (epoch seconds) overlaps most, with SLACK either side. */
    fun run(start: Double, end: Double): RunSpan? =
        runs.filter { start < it.end + SLACK && end > it.start - SLACK }
            .maxByOrNull { minOf(end, it.end) - maxOf(start, it.start) }

    fun covers(start: Double, end: Double): Boolean = run(start, end) != null

    companion object {
        const val SLACK = 10 * 60.0

        fun fromCsv(csv: String): RunWindows {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return RunWindows()
            val ts = head.indexOf("ts").takeIf { it >= 0 } ?: return RunWindows()
            val dur = head.indexOf("duration_sec").takeIf { it >= 0 } ?: return RunWindows()
            fun text(r: List<String>, name: String) =
                head.indexOf(name).takeIf { it >= 0 }?.let { r.getOrNull(it)?.trim() }?.takeIf { it.isNotEmpty() }
            return RunWindows(rows.drop(1).mapNotNull { r ->
                val t = r.getOrNull(ts)?.toDoubleOrNull() ?: return@mapNotNull null
                val label = listOfNotNull(text(r, "start_beach"), text(r, "end_beach")).joinToString(" → ")
                RunSpan(t, t + (r.getOrNull(dur)?.toDoubleOrNull() ?: 0.0), label.ifEmpty { null }, text(r, "health_source") != null)
            })
        }
    }
}

/**
 * What the phone knows about the rider's water workouts and their Health
 * extras, saved so the You page draws from it alone, never from Health
 * Connect itself. Same as apps/apple HealthLog.
 */
@Serializable
data class HealthLog(
    val items: Map<String, Item> = emptyMap(),
    val checked: Long? = null,
    val backfill: Backfill? = null,
) {
    @Serializable
    data class Item(
        val id: String, val start: Double, val end: Double, val source: String? = null,
        val chips: List<String> = emptyList(), val hash: String = "", val sent: String? = null, val wanted: Boolean = false,
    )

    /** Sending workouts older than the usual look back, from `since` (epoch seconds), in batches. */
    @Serializable
    data class Backfill(val since: Double, val total: Int = 0, val done: Int = 0)

    enum class State { ON_RUN, WAITING_FOR_SITE, TO_SEND, NO_RUN }

    val sorted: List<Item> get() = items.values.sortedByDescending { it.start }

    fun take(i: Item): HealthLog {
        val next = items + (i.id to i.copy(sent = items[i.id]?.sent))
        val kept = if (next.size > CAP) next.values.sortedByDescending { it.start }.take(CAP).associateBy { it.id } else next
        return copy(items = kept)
    }

    fun markSent(id: String, hash: String) = items[id]?.let { copy(items = items + (id to it.copy(sent = hash))) } ?: this

    fun counts(runs: RunWindows): Map<State, Int> = items.values.groupingBy { state(it, runs) }.eachCount()

    /** By month ("2026-08", in `zone`), newest first, with how many are in each state. */
    fun months(runs: RunWindows, zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): List<Month> =
        sorted.groupBy {
            val d = java.time.Instant.ofEpochMilli((it.start * 1000).toLong()).atZone(zone)
            String.format(java.util.Locale.US, "%04d-%02d", d.year, d.monthValue)
        }.map { (m, items) -> Month(m, items, items.groupingBy { state(it, runs) }.eachCount()) }

    data class Month(val month: String, val items: List<Item>, val counts: Map<State, Int>)

    companion object {
        const val CAP = 3000

        fun state(i: Item, runs: RunWindows): State = when {
            !i.wanted -> State.NO_RUN
            i.sent != i.hash -> State.TO_SEND
            runs.run(i.start, i.end)?.health == true -> State.ON_RUN
            else -> State.WAITING_FOR_SITE
        }
    }
}
