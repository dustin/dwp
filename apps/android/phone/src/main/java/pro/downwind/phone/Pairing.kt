package pro.downwind.phone

import kotlinx.serialization.builtins.ListSerializer
import pro.downwind.wear.feed.TrustEdit
import android.annotation.SuppressLint
import android.content.Context
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataItem
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.tasks.await
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.RunPrefs

/**
 * The phone and the Wear OS watch talking, over the Wearable Data Layer.
 * The watch's side is apps/android/wear/.../Pairing.kt, which lists the paths;
 * this is the same conversation as apps/apple/Shared/Pairing.swift on iPhone:
 *
 * - The watch's device id: the phone vouches for it with its next send to
 *   dwp-api, and from then on the watch follows the phone's link.
 * - Whether the watch is recording: the phone, recording the same run,
 *   leaves live to the watch and holds its own copy back until the
 *   watch's run arrives (Uploads.accept).
 * - Each run the watch records: into the uploads list (same id).
 * - The gear and the run screen, from here to the watch, whenever either
 *   changes (the latest wins), and whether live run alerts are on.
 * - Live run alerts, as messages to a watch that shows them (LiveAlerts).
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Pairing {
    const val WATCH = "/dwp/watch"
    const val PHONE = "/dwp/phone"
    const val RUN = "/dwp/run/"

    /** What the watch last said about recording. Times are epoch seconds. */
    data class WatchState(val device: String? = null, val recording: String? = null, val live: Boolean = false, val since: Double = 0.0)

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val state = MutableStateFlow(WatchState())
    val watch: StateFlow<WatchState> = state.asStateFlow()

    /** The watch is recording now. A word left saying so by a watch that died stops counting after 8 hours. */
    val watchRecordingNow: Boolean
        get() = state.value.let { it.recording != null && System.currentTimeMillis() / 1000.0 - it.since < 8 * 3600 }

    /** …with Live on: it sends the live track, not the phone. */
    val watchLive: Boolean get() = watchRecordingNow && state.value.live

    /** The watch's live session while it sends the live track: the phone fills it (dwp #149). */
    val watchLiveSession: String? get() = if (watchLive) state.value.recording else null

    fun start(context: Context) {
        ctx = context.applicationContext
        // Catch up on what the watch said while the app wasn't running.
        scope.launch {
            runCatching {
                val items = Wearable.getDataClient(ctx).dataItems.await()
                try {
                    items.map { it.freeze() }
                } finally {
                    items.release()
                }.forEach { take(it) }
            }
            sendToWatch(ctx)
        }
    }

    /** A data item from the watch. Blocks while it reads a run's file (the listener service runs off the main thread). */
    internal suspend fun take(item: DataItem) {
        val path = item.uri.path ?: return
        val m = DataMapItem.fromDataItem(item).dataMap
        when {
            path == WATCH -> {
                val s = WatchState(
                    device = m.getString("device"),
                    recording = m.getString("recording"),
                    live = m.getBoolean("live", false),
                    since = m.getDouble("since", 0.0),
                )
                state.value = s
                s.device?.let { Runs.get(ctx).vouch(it) }
                // Escorts trusted on the watch.
                m.getString("trust")?.let { j ->
                    runCatching { recJson.decodeFromString(ListSerializer(TrustEdit.serializer()), j) }.getOrNull()
                }?.let { RunPrefs.takeWatchTrust(it) }
            }
            path.startsWith(RUN) -> {
                val asset = m.getAsset("gpx") ?: return
                val data = runCatching {
                    Wearable.getDataClient(ctx).getFdForAsset(asset).await().inputStream.use { it.readBytes() }
                }.getOrNull() ?: return
                val id = m.getString("upload") ?: path.removePrefix(RUN)
                Uploads.acceptWatchRun(
                    WatchRun(
                        id = id,
                        name = m.getString("name") ?: "$id.gpx",
                        foil = m.getString("foil") ?: GearName.UNSPECIFIED,
                        board = m.getString("board"),
                        source = m.getString("source") ?: "wear",
                        created = m.getDouble("created", System.currentTimeMillis() / 1000.0),
                    ),
                    data,
                )
                // Taken: the item can go (on the watch too).
                runCatching { Wearable.getDataClient(ctx).deleteDataItems(item.uri).await() }
            }
        }
    }

    /** The gear and the run screen, for the watch's start screen and run pages. */
    fun sendToWatch(context: Context) {
        val c = context.applicationContext
        scope.launch {
            runCatching {
                val req = PutDataMapRequest.create(PHONE)
                val g = RunPrefs.gear.value
                if (g.foils.isNotEmpty() || g.boards.isNotEmpty()) {
                    // Only what the start screen needs.
                    req.dataMap.putString("gear", recJson.encodeToString(Gear.serializer(), Gear(g.foils, g.boards)))
                }
                // The start screen's lists (#100).
                req.dataMap.putString("activities", RunPrefs.activitiesJson())
                if (!RunPrefs.gearList.value.isEmpty()) req.dataMap.putString("gearList", RunPrefs.gearListJson())
                req.dataMap.putString("screen", recJson.encodeToString(RunScreen.serializer(), RunPrefs.screen.value))
                req.dataMap.putString("riderColors", RunPrefs.riderColorsJson())
                req.dataMap.putString("mapEmoji", RunPrefs.mapEmoji.value ?: "")
                req.dataMap.putLong("trustSeen", RunPrefs.trustTaken)
                // Whose escorts Trust my crews covers (the watch has no crew list of its own).
                req.dataMap.putStringArray("crewRiders", RunPrefs.crewRiders.value.sorted().toTypedArray())
                // Live run alerts are on: the watch asks to show notifications (LiveAlerts).
                req.dataMap.putBoolean("liveAlerts", LiveAlerts.prefs.value.on)
                Wearable.getDataClient(c).putDataItem(req.asPutDataRequest().setUrgent()).await()
            }
        }
    }
}

/** Wakes the phone app when the watch's data items change. */
class PairingService : WearableListenerService() {
    override fun onDataChanged(events: DataEventBuffer) {
        val items = events.filter { it.type == DataEvent.TYPE_CHANGED }.map { it.dataItem.freeze() }
        // The listener runs on its own thread; the buffer is only good until this returns.
        runBlocking { items.forEach { Pairing.take(it) } }
    }
}
