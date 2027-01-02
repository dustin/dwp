package pro.downwind.wear.record

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import pro.downwind.wear.feed.MotionLog
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.zip.GZIPOutputStream

/**
 * The watch's motion during a run, 200 times a second, when "Record motion"
 * is on (dwp #253, the Wear OS half of #235): linear acceleration, gravity
 * and the gyro, one CSV row per acceleration sample with the latest of the
 * other two. Written to the app's own storage on the watch
 * (files/motion/<run>.csv.gz), one gzip member per 256 KB of rows, so a
 * crash loses only what's in memory. MotionUploads takes it from there.
 * Runs on a thread of its own; the recorder's wake lock keeps it going with
 * the screen off. Mirrors apps/apple/App/MotionCapture.swift.
 */
@SuppressLint("StaticFieldLeak") // the application context only
object MotionCapture : SensorEventListener {
    private const val PREFS = "motion-capture"
    private const val FLUSH = 256 * 1024

    private lateinit var ctx: Context
    private val thread by lazy { HandlerThread("motion").apply { start() } }
    private val handler by lazy { Handler(thread.looper) }

    private var file: File? = null
    private val rows = StringBuilder()
    private var samples = 0L
    private var bytes = 0L
    private var offsetMs = 0L
    private val gravity = FloatArray(3)
    private val gyro = FloatArray(3)

    fun dir(context: Context) = File(context.filesDir, "motion")
    fun file(context: Context, run: String) = File(dir(context), "$run.csv.gz")

    fun enabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("on", false)

    fun setEnabled(context: Context, on: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("on", on).apply()
    }

    /** A run began (or came back after the app died: the same file goes on). null: not started, and why. */
    fun start(context: Context, run: String): String? {
        ctx = context.applicationContext
        if (!enabled(ctx)) return null
        val sm = ctx.getSystemService(SensorManager::class.java) ?: return "no sensors"
        val linear = sm.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION) ?: return "no linear acceleration sensor"
        val f = file(ctx, run)
        handler.post {
            dir(ctx).mkdirs()
            file = f
            rows.setLength(0)
            if (!f.exists()) rows.append(MotionLog.HEADER)
            samples = 0
            bytes = f.length()
            // sensor time is elapsedRealtimeNanos
            offsetMs = System.currentTimeMillis() - SystemClock.elapsedRealtime()
        }
        // 200 Hz, delivered a second at a time so the watch isn't woken for each
        val us = 5_000
        val ok = sm.registerListener(this, linear, us, 1_000_000, handler)
        sm.getDefaultSensor(Sensor.TYPE_GRAVITY)?.let { sm.registerListener(this, it, us, 1_000_000, handler) }
        sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)?.let { sm.registerListener(this, it, us, 1_000_000, handler) }
        return if (ok) null else "motion sensors refused"
    }

    /** The run ended: the rest is written; a summary for the run's events, or null if it wasn't on. */
    fun stop(): String? {
        if (!::ctx.isInitialized) return null
        runCatching { ctx.getSystemService(SensorManager::class.java)?.unregisterListener(this) }
        var summary: String? = null
        val done = java.util.concurrent.CountDownLatch(1)
        handler.post {
            file?.let { f ->
                flush()
                summary = String.format(Locale.US, "%d samples, %.1f MB", samples, f.length() / 1e6)
            }
            file = null
            done.countDown()
        }
        done.await(5, java.util.concurrent.TimeUnit.SECONDS)
        return summary
    }

    override fun onSensorChanged(e: SensorEvent) {
        when (e.sensor.type) {
            Sensor.TYPE_GRAVITY -> e.values.copyInto(gravity, endIndex = 3)
            Sensor.TYPE_GYROSCOPE -> e.values.copyInto(gyro, endIndex = 3)
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                if (file == null) return
                rows.append(MotionLog.row(offsetMs + e.timestamp / 1_000_000, e.values, gravity, gyro))
                samples++
                if (rows.length >= FLUSH) flush()
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun flush() {
        val f = file ?: return
        if (rows.isEmpty()) return
        runCatching {
            GZIPOutputStream(FileOutputStream(f, true)).use { it.write(rows.toString().toByteArray()) }
        }
        rows.setLength(0)
        bytes = f.length()
    }
}
