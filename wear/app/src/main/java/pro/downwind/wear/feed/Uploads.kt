package pro.downwind.wear.feed

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// Runs recorded on the watch go to dwp-api's /v1/uploads (live/app_uploads.py)
// and the Matrix bot imports them. Mirrors the state machine in
// watch/DwpFeed/Sources/DwpFeed/Uploads.swift:
//
//   accepted   saved on the watch; not sent yet
//   queued     dwp-api has it, waiting for the bot
//   importing  the bot is on it
//   done       imported; the report is the bot's summary
//   failed     the report says why
//   trial      kept on the server for comparison, never imported (runs
//              recorded by the app while it's on trial)

@Serializable
enum class UploadState(val rank: Int) {
    @SerialName("accepted") ACCEPTED(0),
    @SerialName("queued") QUEUED(1),
    @SerialName("importing") IMPORTING(2),
    @SerialName("done") DONE(3),
    @SerialName("failed") FAILED(3),
    @SerialName("trial") TRIAL(3);

    /** Finished one way or the other: nothing more to send or ask. */
    val settled: Boolean get() = rank == 3
}

/** What the bot said: a summary like its Matrix reply, or why it failed. */
@Serializable
data class UploadReport(val text: String? = null, val url: String? = null, val run: String? = null, val why: String? = null)

/** When a track starts and ends (epoch seconds) and how far it goes. */
@Serializable
data class GPXSummary(val start: Double? = null, val end: Double? = null, val meters: Double = 0.0, val points: Int = 0) {
    val duration: Double? get() = if (start != null && end != null) end - start else null
}

@Serializable
data class Upload(
    /** The run's session UUID: a resend finds the one already sent. */
    val id: String,
    val fileName: String,
    /** A known name, or "unknown". */
    val foil: String,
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
)

/** The server's word on an upload (the reply to the upload and to /v1/uploads/status). */
@Serializable
data class UploadStatus(val id: String, val state: UploadState, val report: UploadReport? = null)

@Serializable
data class UploadStatuses(val uploads: List<UploadStatus> = emptyList())

/** All of this watch's runs, newest first, saved as one file. */
@Serializable
data class UploadLog(val uploads: List<Upload> = emptyList()) {
    companion object {
        /** How many settled uploads are kept, so their reports can be read. */
        const val KEEP = 10
    }

    operator fun get(id: String): Upload? = uploads.firstOrNull { it.id == id }

    fun accept(u: Upload): UploadLog = if (get(u.id) != null) this else copy(uploads = listOf(u) + uploads)

    /** Not on the server yet. */
    val unsent: List<Upload> get() = uploads.filter { it.state == UploadState.ACCEPTED }

    /** On the server, not finished. */
    val waiting: List<Upload> get() = uploads.filter { it.state == UploadState.QUEUED || it.state == UploadState.IMPORTING }

    /** What the server said. A state never goes backwards. */
    fun heard(s: UploadStatus, now: Double): UploadLog = copy(
        uploads = uploads.map { u ->
            if (u.id != s.id || s.state.rank <= u.state.rank) u
            else u.copy(state = s.state, report = s.report ?: u.report, finished = if (s.state.settled) now else u.finished)
        },
    )

    /** The server refused it outright (not a GPX, too old): failed here. */
    fun refused(id: String, why: String, now: Double): UploadLog =
        heard(UploadStatus(id, UploadState.FAILED, UploadReport(why = why)), now)

    /** Keep the newest KEEP settled uploads (and every unsettled one); returns the ids dropped too. */
    fun prune(): Pair<UploadLog, List<String>> {
        val old = uploads.filter { it.state.settled }.drop(KEEP).map { it.id }.toSet()
        return copy(uploads = uploads.filterNot { it.id in old }) to old.toList()
    }
}

/** "⏳ Sending to downwind.pro" and so on, for the run lists. */
fun Upload.stateLine(notLinked: Boolean): String = when (state) {
    UploadState.ACCEPTED -> if (notLinked) "⏳ Waiting for your name to be linked" else "⏳ Sending to downwind.pro"
    UploadState.QUEUED -> "⏳ Waiting to import"
    UploadState.IMPORTING -> "⏳ Importing"
    UploadState.DONE -> "✅ " + (report?.text?.lineSequence()?.firstOrNull()?.takeIf { it.isNotBlank() } ?: "Imported")
    UploadState.TRIAL -> "🧪 Kept for comparison"
    UploadState.FAILED -> "❌ " + (report?.why ?: "Failed")
}

// The rider's gear, from their published runs.csv

/** The foils and boards a rider has used, most recent first: the first of each is the default. */
@Serializable
data class Gear(val foils: List<String> = emptyList(), val boards: List<String> = emptyList()) {
    companion object {
        /** From runs.csv (db/export-lists.sql: ts as epoch seconds, foil, board, ...). */
        fun fromCsv(csv: String): Gear {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return Gear()
            val ts = head.indexOf("ts")
            val foil = head.indexOf("foil")
            val board = head.indexOf("board")
            if (ts < 0 || foil < 0 || board < 0) return Gear()
            val lastFoil = HashMap<String, Double>()
            val lastBoard = HashMap<String, Double>()
            fun use(raw: String, t: Double, d: HashMap<String, Double>) {
                val name = raw.trim()
                if (name.isEmpty() || name.lowercase() == "unknown") return
                d[name] = maxOf(d[name] ?: t, t)
            }
            for (row in rows.drop(1)) {
                if (row.size <= maxOf(ts, foil, board)) continue
                val t = row[ts].toDoubleOrNull() ?: continue
                use(row[foil], t, lastFoil)
                use(row[board], t, lastBoard)
            }
            fun order(d: Map<String, Double>) =
                d.entries.sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { it.key }).map { it.key }
            return Gear(order(lastFoil), order(lastBoard))
        }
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
