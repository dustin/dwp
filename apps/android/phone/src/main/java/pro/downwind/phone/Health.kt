package pro.downwind.phone

import android.annotation.SuppressLint
import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseRoute
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.metadata.Device
import androidx.health.connect.client.records.metadata.Metadata
import androidx.health.connect.client.units.Length
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import pro.downwind.wear.feed.RunStats
import pro.downwind.wear.feed.GPXTrack
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.UploadState
import java.time.Instant
import java.time.ZoneId

/**
 * Runs into Health Connect, as the Apple Watch saves them to Apple Health:
 * an exercise session (paddling) with its route, heart rate and distance.
 * Runs recorded on the phone or on the watch go in once each, from their
 * GPX; a phone run held for the watch's waits, and one kept only as a
 * backup never goes. Files shared to the app aren't written (they came from
 * some other app, which likely saved them itself). Record ids are the
 * upload's, so writing one again replaces it rather than adding a copy.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object Health {
    const val ROUTE = "android.permission.health.WRITE_EXERCISE_ROUTE"
    val PERMISSIONS = setOf(
        HealthPermission.getWritePermission(ExerciseSessionRecord::class),
        HealthPermission.getWritePermission(HeartRateRecord::class),
        HealthPermission.getWritePermission(DistanceRecord::class),
        ROUTE,
    ) + HealthExtras.PERMISSIONS

    enum class Status { UNAVAILABLE, NEEDS_INSTALL, OFF, ON }

    private lateinit var ctx: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Mutex()
    private val state = MutableStateFlow(Status.OFF)
    val status: StateFlow<Status> = state.asStateFlow()
    private val prefs by lazy { ctx.getSharedPreferences("health", Context.MODE_PRIVATE) }

    fun init(context: Context) {
        ctx = context.applicationContext
        HealthExtras.init(ctx)
        refresh()
    }

    private fun client(): HealthConnectClient? =
        if (HealthConnectClient.getSdkStatus(ctx) == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(ctx) else null

    /** After the permission screen, or when the app comes back: what's allowed now, then write what's waiting. */
    fun refresh() {
        if (!::ctx.isInitialized) return
        scope.launch {
            state.value = when (HealthConnectClient.getSdkStatus(ctx)) {
                HealthConnectClient.SDK_AVAILABLE -> {
                    val granted = runCatching { client()?.permissionController?.getGrantedPermissions() }.getOrNull().orEmpty()
                    // Off until the extras' reads are allowed too, so the You page asks again for them.
                    if (granted.contains(HealthPermission.getWritePermission(ExerciseSessionRecord::class)) &&
                        granted.containsAll(HealthExtras.PERMISSIONS)) Status.ON else Status.OFF
                }
                HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> Status.NEEDS_INSTALL
                else -> Status.UNAVAILABLE
            }
            sync()
            // Health extras for recent workouts (HealthExtras.kt).
            client()?.let { c ->
                val granted = runCatching { c.permissionController.getGrantedPermissions() }.getOrNull().orEmpty()
                val rider = pro.downwind.wear.Runs.get(ctx).log.value.account?.takeIf { it.status == "linked" }?.name
                lock.withLock { HealthExtras.step(ctx, c, granted, rider) }
            }
        }
    }

    /** Write the recorded runs not yet in Health Connect. Quietly does nothing when it isn't allowed. */
    fun sync() {
        if (!::ctx.isInitialized) return
        scope.launch {
            lock.withLock {
                val c = client() ?: return@withLock
                val granted = runCatching { c.permissionController.getGrantedPermissions() }.getOrNull() ?: return@withLock
                if (!granted.contains(HealthPermission.getWritePermission(ExerciseSessionRecord::class))) return@withLock
                val done = prefs.getStringSet("written", emptySet()).orEmpty().toMutableSet()
                // The recorded runs still in the list (the last 10) go in too, not only new ones.
                for (u in Uploads.log.value.uploads) {
                    if (u.id in done || !wanted(u)) continue
                    val data = Uploads.gpx(u.id) ?: continue
                    val ok = runCatching { c.insertRecords(records(u, GPXTrack.read(data), granted)) }.isSuccess
                    if (ok) {
                        done += u.id
                        prefs.edit().putStringSet("written", done.toSet()).apply()
                    }
                }
            }
        }
    }

    private fun wanted(u: Upload) =
        (u.fromWatch || u.fromPhone) && u.state != UploadState.HELD && u.state != UploadState.BACKUP

    private fun records(u: Upload, pts: List<GPXTrack.Pt>, granted: Set<String>): List<Record> {
        if (pts.size < 2) return emptyList()
        fun at(t: Double): Instant = Instant.ofEpochMilli((t * 1000).toLong())
        val start = at(pts.first().t)
        // The route's points must all come before the session's end.
        val end = at(pts.last().t + 1)
        val zone = ZoneId.systemDefault().rules.getOffset(start)
        val device = Device(type = if (u.fromWatch) Device.TYPE_WATCH else Device.TYPE_PHONE)
        fun meta(kind: String) = Metadata.autoRecorded(device = device, clientRecordId = "${u.id}/$kind", clientRecordVersion = 1)

        val route = if (ROUTE in granted) ExerciseRoute(pts.map {
            ExerciseRoute.Location(time = at(it.t), latitude = it.lat, longitude = it.lon, altitude = it.ele?.let { e -> Length.meters(e) })
        }) else null
        val out = mutableListOf<Record>(
            ExerciseSessionRecord(
                startTime = start, startZoneOffset = zone, endTime = end, endZoneOffset = zone,
                metadata = meta("session"),
                exerciseType = ExerciseSessionRecord.EXERCISE_TYPE_PADDLING,
                title = "Downwind run",
                exerciseRoute = route,
            ),
        )
        if (HealthPermission.getWritePermission(DistanceRecord::class) in granted) {
            val m = u.summary?.meters ?: pts.zipWithNext { a, b -> RunStats.meters(a.lat, a.lon, b.lat, b.lon) }.sum()
            out += DistanceRecord(
                startTime = start, startZoneOffset = zone, endTime = end, endZoneOffset = zone,
                distance = Length.meters(m), metadata = meta("distance"),
            )
        }
        if (HealthPermission.getWritePermission(HeartRateRecord::class) in granted) {
            // In pieces of up to 10 minutes, one record each.
            val beats = pts.filter { it.hr != null && it.hr!! in 1..300 }
            beats.groupBy { ((it.t - pts.first().t) / 600).toInt() }.forEach { (i, g) ->
                out += HeartRateRecord(
                    startTime = at(g.first().t), startZoneOffset = zone, endTime = at(g.last().t + 1), endZoneOffset = zone,
                    samples = g.map { HeartRateRecord.Sample(time = at(it.t), beatsPerMinute = it.hr!!.toLong()) },
                    metadata = meta("hr/$i"),
                )
            }
        }
        return out
    }
}
