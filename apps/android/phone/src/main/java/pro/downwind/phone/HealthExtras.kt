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
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.HealthLog
import pro.downwind.wear.feed.RunSpan
import pro.downwind.wear.feed.RunWindows
import pro.downwind.wear.feed.UploadState
import pro.downwind.wear.feed.recJson
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.Net
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import kotlin.math.roundToInt

/**
 * Health extras per water workout from Health Connect, sent to dwp-api
 * (POST /app/health-extras, live/app_health.py), which puts them on the run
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
    val API = AppApi.app("health-extras")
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
    private const val BATCH = 25

    private lateinit var file: java.io.File
    private val state = kotlinx.coroutines.flow.MutableStateFlow(HealthLog())
    /** Every workout seen and where it stands: the You page draws from this. */
    val log: kotlinx.coroutines.flow.StateFlow<HealthLog> = state
    private val runsState = kotlinx.coroutines.flow.MutableStateFlow(RunWindows())
    /** The rider's published runs, for "on run" in the list. */
    val runs: kotlinx.coroutines.flow.StateFlow<RunWindows> = runsState
    private val workingState = kotlinx.coroutines.flow.MutableStateFlow(false)
    val working: kotlinx.coroutines.flow.StateFlow<Boolean> = workingState

    fun init(ctx: Context) {
        file = java.io.File(ctx.filesDir, "health-log.json")
        state.value = runCatching { recJson.decodeFromString(HealthLog.serializer(), file.readText()) }.getOrNull() ?: HealthLog()
        runCatching { ctx.getSharedPreferences("health-extras", Context.MODE_PRIVATE).getString("windows", null) }
            .getOrNull()?.let { runCatching { recJson.decodeFromString(RunWindows.serializer(), it) }.getOrNull() }
            ?.let { runsState.value = it }
    }

    private fun save() {
        if (::file.isInitialized) runCatching { file.writeText(recJson.encodeToString(HealthLog.serializer(), state.value)) }
    }

    /** Send sessions from `days` back (null: all of them) that go with a run, a batch at a time; resumes if stopped. */
    fun sendOlder(days: Int?) {
        val since = days?.let { Instant.now().minus(it.toLong(), ChronoUnit.DAYS).epochSecond.toDouble() } ?: 0.0
        state.value = state.value.copy(backfill = HealthLog.Backfill(since))
        save()
        Health.refresh()
    }

    fun cancelOlder() {
        state.value = state.value.copy(backfill = null)
        save()
    }

    /** One pass: the last LOOKBACK_DAYS, then Send older workouts if one is going. Quietly does nothing without permission. */
    suspend fun step(ctx: Context, c: HealthConnectClient, granted: Set<String>, rider: String?) {
        if (!granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) return
        if (System.currentTimeMillis() < notLinkedUntil) return
        workingState.value = true
        try {
            pass(ctx, c, granted, rider ?: return)
        } finally {
            workingState.value = false
            save()
        }
    }

    private suspend fun pass(ctx: Context, c: HealthConnectClient, granted: Set<String>, rider: String) {
        val prefs = ctx.getSharedPreferences("health-extras", Context.MODE_PRIVATE)
        val now = Instant.now()
        val recentStart = now.minus(LOOKBACK_DAYS, ChronoUnit.DAYS)
        val published = runWindows(prefs, rider) ?: return
        runsState.value = published
        // Runs the app has (recorded or shared), imported or not yet.
        val windows = published.copy(runs = published.runs + Uploads.log.value.uploads.mapNotNull { u ->
            val st = u.summary?.start
            val en = u.summary?.end
            if (u.state == UploadState.FAILED || st == null || en == null) null else RunSpan(st, en)
        })
        val recent = sessions(c, recentStart, now) ?: return
        val latest = recent.maxByOrNull { it.endTime }
            ?.takeIf { it.endTime.toEpochMilli() > System.currentTimeMillis() - FRESH_MS }?.metadata?.id
        if (!process(ctx, c, granted, recent, windows, latest)) return
        state.value = state.value.copy(checked = System.currentTimeMillis())
        save()
        while (true) {
            val b = state.value.backfill ?: break
            val older = sessions(c, Instant.ofEpochSecond(b.since.toLong()), recentStart)?.sortedBy { it.startTime } ?: return
            val next = older.drop(b.done).take(BATCH)
            if (next.isEmpty()) {
                state.value = state.value.copy(backfill = null)
                save()
                break
            }
            if (!process(ctx, c, granted, next, windows, null)) return
            state.value = state.value.copy(backfill = b.copy(total = older.size, done = b.done + next.size))
            save()
        }
    }

    /** Water sessions from `from` to `to`, every page. */
    private suspend fun sessions(c: HealthConnectClient, from: Instant, to: Instant): List<ExerciseSessionRecord>? {
        val out = mutableListOf<ExerciseSessionRecord>()
        var token: String? = null
        do {
            val r = runCatching {
                c.readRecords(ReadRecordsRequest(ExerciseSessionRecord::class, TimeRangeFilter.between(from, to), pageToken = token))
            }.getOrNull() ?: return null
            out += r.records.filter { it.exerciseType in WATER }
            token = r.pageToken
        } while (token != null)
        return out
    }

    /** Note each session in the log and send those that go with a run and changed. false: try again later. */
    private suspend fun process(
        ctx: Context, c: HealthConnectClient, granted: Set<String>,
        sessions: List<ExerciseSessionRecord>, windows: RunWindows, latest: String?,
    ): Boolean {
        val changed = mutableListOf<Workout>()
        for (s in sessions) {
            val st = s.startTime.epochSecond.toDouble()
            val en = s.endTime.epochSecond.toDouble()
            val wanted = s.metadata.id == latest || windows.covers(st, en)
            val source = s.metadata.dataOrigin.packageName.takeIf { it != ctx.packageName } ?: "Downwind Pro"
            val w = if (wanted) Workout(
                id = s.metadata.id, start = s.startTime.toString(), end = s.endTime.toString(), source = source,
                extras = Extras(resting(c, s, granted), kcal(c, s, granted)),
            ) else null
            val hash = w?.let {
                MessageDigest.getInstance("SHA-256")
                    .digest(recJson.encodeToString(Workout.serializer(), it).toByteArray()).joinToString("") { b -> "%02x".format(b) }
            } ?: ""
            val chips = listOfNotNull(
                w?.extras?.resting_hr?.let { "Resting ${it.roundToInt()}" },
                w?.extras?.active_kcal?.let { "${it.roundToInt()} kcal" },
            )
            state.value = state.value.take(HealthLog.Item(s.metadata.id, st, en, source, chips, hash, null, wanted))
            if (w != null && state.value.items[w.id]?.sent != hash) changed += w
        }
        for (chunk in changed.chunked(BATCH)) {
            if (!send(ctx, chunk)) return false
            chunk.forEach { w -> state.value = state.value.markSent(w.id, state.value.items[w.id]?.hash ?: "") }
        }
        return true
    }

    /** The rider's runs (runs.csv on the CDN), or the last copy when it can't be fetched. */
    private suspend fun runWindows(prefs: android.content.SharedPreferences, rider: String): RunWindows? {
        val r = Net.get("${RunPrefs.BASE}rider=$rider/runs.csv", 10_000)
        if (r != null && r.status == 200) {
            val w = RunWindows.fromCsv(r.body)
            prefs.edit().putString("windows", recJson.encodeToString(RunWindows.serializer(), w)).apply()
            return w
        }
        return prefs.getString("windows", null)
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
