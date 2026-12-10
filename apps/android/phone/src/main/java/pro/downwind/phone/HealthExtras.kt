package pro.downwind.phone

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.serialization.Serializable
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.RunWindows
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.Net
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/**
 * Health extras per water workout from Health Connect, sent to dwp-api
 * (POST /v1/health/extras, live/app_health.py), which puts them on the run
 * the workout overlaps, like the iPhone's (apps/apple Phone/HealthExtras.swift).
 * Health Connect has less than Apple Health: that day's resting heart rate
 * and the session's active calories. Every pass looks at the last
 * LOOKBACK days of sessions, whatever recorded them, and sends those whose
 * extras changed since last sent. Runs with Health.refresh, in the
 * foreground; a phone not linked to a rider yet keeps them until it is.
 * Only sessions that go with a run are sent: ones that overlap one of the
 * rider's runs (their published runs.csv, RunWindows) or a run in the
 * app's uploads, and the latest water session of the last FRESH_MS
 * (today's run, before it's imported). Nothing about other workouts
 * leaves the phone.
 */
object HealthExtras {
    const val API = "https://api.downwind.pro/v1/health/extras"
    private const val LOOKBACK_DAYS = 14L
    private const val FRESH_MS = 12 * 3_600_000L
    val PERMISSIONS = setOf(
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
        HealthPermission.getReadPermission(RestingHeartRateRecord::class),
        HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class),
    )
    private val WATER = setOf(
        ExerciseSessionRecord.EXERCISE_TYPE_PADDLING,
        ExerciseSessionRecord.EXERCISE_TYPE_SURFING,
        ExerciseSessionRecord.EXERCISE_TYPE_SAILING,
    )

    @Serializable
    data class Extras(val resting_hr: Double? = null, val active_kcal: Double? = null)

    @Serializable
    data class Workout(val id: String, val start: String, val end: String, val source: String? = null, val extras: Extras)

    @Serializable
    private data class Body(val key: String, val workouts: List<Workout>)

    @Serializable
    private data class Problem(val error: String? = null)

    private var notLinkedUntil = 0L

    /** Send what changed. Quietly does nothing without Health Connect or its permission. */
    suspend fun step(ctx: Context, c: HealthConnectClient, granted: Set<String>, rider: String?) {
        if (!granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) return
        if (System.currentTimeMillis() < notLinkedUntil) return
        val prefs = ctx.getSharedPreferences("health-extras", Context.MODE_PRIVATE)
        val now = Instant.now()
        val sessions = runCatching {
            c.readRecords(ReadRecordsRequest(ExerciseSessionRecord::class,
                TimeRangeFilter.between(now.minus(LOOKBACK_DAYS, ChronoUnit.DAYS), now))).records
        }.getOrNull() ?: return
        val published = runWindows(prefs, rider ?: return) ?: return
        // Runs the app has (recorded or shared), imported or not yet.
        val windows = published.copy(spans = published.spans + Uploads.log.value.uploads.mapNotNull { u ->
            val st = u.summary?.start
            val en = u.summary?.end
            if (u.state == UploadState.FAILED || st == null || en == null) null else listOf(st, en)
        })
        val water = sessions.filter { it.exerciseType in WATER }
        val latest = water.maxByOrNull { it.endTime }
            ?.takeIf { it.endTime.toEpochMilli() > System.currentTimeMillis() - FRESH_MS }?.metadata?.id
        val changed = mutableListOf<Pair<Workout, String>>()
        for (s in water.filter {
            it.metadata.id == latest || windows.covers(it.startTime.epochSecond.toDouble(), it.endTime.epochSecond.toDouble())
        }) {
            val w = Workout(
                id = s.metadata.id, start = s.startTime.toString(), end = s.endTime.toString(),
                source = s.metadata.dataOrigin.packageName.takeIf { it != ctx.packageName } ?: "Downwind Pro",
                extras = Extras(resting(c, s, granted), kcal(c, s, granted)),
            )
            val hash = MessageDigest.getInstance("SHA-256")
                .digest(recJson.encodeToString(Workout.serializer(), w).toByteArray()).joinToString("") { "%02x".format(it) }
            if (prefs.getString(w.id, null) != hash) changed += w to hash
        }
        for (chunk in changed.chunked(25)) {
            if (!send(ctx, chunk.map { it.first })) break
            prefs.edit().apply { chunk.forEach { (w, h) -> putString(w.id, h) } }.apply()
        }
    }

    /** The rider's runs (runs.csv on the CDN), or the last copy when it can't be fetched. */
    private suspend fun runWindows(prefs: android.content.SharedPreferences, rider: String): RunWindows? {
        val r = Net.get("${RunPrefs.BASE}rider=$rider/runs.csv", 10_000)
        if (r != null && r.status == 200) {
            val w = RunWindows.fromCsv(r.body)
            prefs.edit().putString("windows/$rider", recJson.encodeToString(RunWindows.serializer(), w)).apply()
            return w
        }
        return prefs.getString("windows/$rider", null)
            ?.let { runCatching { recJson.decodeFromString(RunWindows.serializer(), it) }.getOrNull() }
    }

    private suspend fun resting(c: HealthConnectClient, s: ExerciseSessionRecord, granted: Set<String>): Double? {
        if (HealthPermission.getReadPermission(RestingHeartRateRecord::class) !in granted) return null
        val zone = s.startZoneOffset ?: ZoneId.systemDefault().rules.getOffset(s.startTime)
        val day = s.startTime.atOffset(zone).toLocalDate()
        val from = day.atStartOfDay().toInstant(zone)
        val r = runCatching {
            c.aggregate(AggregateRequest(setOf(RestingHeartRateRecord.BPM_AVG),
                TimeRangeFilter.between(from, from.plus(1, ChronoUnit.DAYS))))
        }.getOrNull()
        return r?.get(RestingHeartRateRecord.BPM_AVG)?.toDouble()
    }

    private suspend fun kcal(c: HealthConnectClient, s: ExerciseSessionRecord, granted: Set<String>): Double? {
        if (HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class) !in granted) return null
        val r = runCatching {
            c.aggregate(AggregateRequest(setOf(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL),
                TimeRangeFilter.between(s.startTime, s.endTime)))
        }.getOrNull()
        return r?.get(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL)?.inKilocalories
    }

    /** true: the server has them (or refused them for good). */
    private suspend fun send(ctx: Context, ws: List<Workout>): Boolean {
        val signer = Runs.get(ctx).signer() ?: return false
        val body = recJson.encodeToString(Body.serializer(), Body(signer.publicKey, ws)).toByteArray()
        val r = Net.post(API, body, signer.sign(body), 8_000) ?: return false
        if (r.status == 400) {
            val why = runCatching { recJson.decodeFromString(Problem.serializer(), r.body).error }.getOrNull() ?: ""
            if (why.contains("linked")) {
                notLinkedUntil = System.currentTimeMillis() + 3_600_000
                return false
            }
        }
        return r.status == 200 || r.status == 400
    }

    /** The name was just linked: send what waited. */
    fun linked() { notLinkedUntil = 0L }
}
