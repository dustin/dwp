package pro.downwind.wear

import android.content.Context
import com.google.android.gms.wearable.Asset
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataItem
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.feed.Gear
import pro.downwind.wear.feed.GearList
import pro.downwind.wear.feed.Activity
import kotlinx.serialization.builtins.ListSerializer
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.TrustEdit
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import java.io.File

/**
 * The watch and the Android phone app talking, over the Wearable Data Layer
 * (data items, synced whenever the two are in range; nothing waits on it).
 * The same conversation as the Apple Watch and iPhone (apps/apple/Shared/Pairing.swift):
 *
 * - /dwp/watch (watch → phone): this watch's device id, so the phone vouches
 *   for it and the watch follows the phone's link; and whether it's
 *   recording (session, live, since), so the phone recording the same run
 *   leaves live to the watch and holds its own copy back.
 * - /dwp/phone (phone → watch): the rider's gear and the run screen setup,
 *   and whether live run alerts are on (LiveAlert).
 * - /dwp/alert (phone → watch, a message): one live run alert to show.
 * - /dwp/run/<id> (watch → phone): each recorded run's GPX. The phone lists
 *   it with its uploads and sends it too if the server doesn't have it
 *   (same id, one upload); the watch still sends it itself. The phone
 *   deletes the item once it has the file.
 *
 * Both apps are pro.downwind.app signed with the same key, which the Data
 * Layer needs to pair them. Without a phone app, nothing here does anything.
 */
object Pairing {
    const val WATCH = "/dwp/watch"
    const val PHONE = "/dwp/phone"
    const val RUN = "/dwp/run/"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var ctx: Context

    /** Who this watch is and whether it's recording. Called at launch and when a run starts, stops or Live changes. */
    fun tellPhone(context: Context) {
        ctx = context.applicationContext
        scope.launch {
            runCatching {
                val req = PutDataMapRequest.create(WATCH)
                Runs.get(ctx).deviceId()?.let { req.dataMap.putString("device", it) }
                req.dataMap.putBoolean("alerts", LiveAlert.canShow(ctx)) // the phone sends live run alerts here
                req.dataMap.putBoolean("push", WearPush.registered(ctx)) // except arriving ones: they come straight here (#76)
                val rec = Recorder.ui.value
                val h = rec.header
                if (rec.phase == Recorder.Phase.RUNNING && h != null) {
                    req.dataMap.putString("recording", h.session)
                    req.dataMap.putBoolean("live", h.live)
                    req.dataMap.putDouble("since", h.started)
                }
                // Escorts trusted on the watch, for the phone's list.
                val edits = RunPrefs.trustEdits.value
                if (edits.isNotEmpty()) req.dataMap.putString("trust", recJson.encodeToString(ListSerializer(TrustEdit.serializer()), edits))
                Wearable.getDataClient(ctx).putDataItem(req.asPutDataRequest().setUrgent()).await()
                take(Wearable.getDataClient(ctx).getDataItems(android.net.Uri.parse("wear://*$PHONE")).await().let { b ->
                    try {
                        b.firstOrNull()?.freeze()
                    } finally {
                        b.release()
                    }
                })
            }
        }
    }

    /** A recorded run's GPX for the phone app. */
    fun sendRun(u: Upload, gpx: File) {
        if (!::ctx.isInitialized) return
        scope.launch {
            runCatching {
                val req = PutDataMapRequest.create(RUN + u.id)
                req.dataMap.putAsset("gpx", Asset.createFromBytes(gpx.readBytes()))
                req.dataMap.putString("upload", u.id)
                req.dataMap.putString("name", u.fileName)
                req.dataMap.putString("foil", u.foil)
                u.board?.let { req.dataMap.putString("board", it) }
                req.dataMap.putString("source", u.source ?: "wear")
                req.dataMap.putDouble("created", u.created)
                Wearable.getDataClient(ctx).putDataItem(req.asPutDataRequest().setUrgent()).await()
            }
        }
    }

    /** The phone's gear and run screen. */
    internal fun take(item: DataItem?) {
        if (item == null || item.uri.path != PHONE) return
        val m = DataMapItem.fromDataItem(item).dataMap
        if (::ctx.isInitialized) LiveAlert.setWanted(ctx, m.getBoolean("liveAlerts", false))
        m.getString("gear")?.let { j -> runCatching { recJson.decodeFromString(Gear.serializer(), j) }.getOrNull() }
            ?.takeIf { it.foils.isNotEmpty() || it.boards.isNotEmpty() }
            ?.let { RunPrefs.take(it) }
        m.getString("activities")?.let { j ->
            runCatching { recJson.decodeFromString(ListSerializer(Activity.serializer()), j) }.getOrNull()
        }?.let { RunPrefs.takeActivities(it) }
        m.getString("gearList")?.let { j -> runCatching { recJson.decodeFromString(GearList.serializer(), j) }.getOrNull() }
            ?.takeIf { !it.isEmpty() }
            ?.let { RunPrefs.takeGearList(it) }
        m.getString("screen")?.let { j -> runCatching { recJson.decodeFromString(RunScreen.serializer(), j) }.getOrNull() }
            ?.takeIf { it.pages.isNotEmpty() }
            ?.let { RunPrefs.setScreen(it) }
        if (m.containsKey("trustSeen")) RunPrefs.trustSeen(m.getLong("trustSeen"))
        m.getStringArray("crewRiders")?.let { RunPrefs.takeCrewRiders(it.toList()) }
        m.getString("riderColors")?.let { j ->
            runCatching { recJson.decodeFromString(MapSerializer(String.serializer(), String.serializer()), j) }.getOrNull()
        }?.let { RunPrefs.setRiderColors(it) }
        m.getString("mapEmoji")?.let { RunPrefs.setMapEmoji(it.ifEmpty { null }) }
    }
}

/** Wakes the watch app when the phone's data item changes, or it sends a live run alert. */
class PairingService : WearableListenerService() {
    override fun onMessageReceived(e: MessageEvent) {
        if (e.path == LiveAlert.ALERT) LiveAlert.show(this, e.data)
    }

    override fun onDataChanged(events: DataEventBuffer) {
        events.forEach { e ->
            if (e.type == DataEvent.TYPE_CHANGED) Pairing.take(e.dataItem)
        }
    }
}
