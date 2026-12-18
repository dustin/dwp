package pro.downwind.wear.record

import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager

/**
 * Which way the device faces (degrees from true north, once a position is
 * known for the declination), from the rotation-vector sensor, as Nearby's
 * compass does it; a change under 5° is not passed on. For the buoy rose
 * (dwp #87): start() when it's on screen, stop() when it leaves. No sensor
 * (or none yet): no calls, and the rose stays north-up.
 */
class HeadingSensor(context: Context, private val onHeading: (Double) -> Unit) : SensorEventListener {
    private val sm = context.getSystemService(SensorManager::class.java)
    private val rotation = FloatArray(9)
    private val orientation = FloatArray(3)
    private var last: Double? = null
    private var declination: Float? = null

    fun start() {
        sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_UI) }
    }

    fun stop() {
        runCatching { sm?.unregisterListener(this) }
    }

    override fun onSensorChanged(e: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(rotation, e.values)
        SensorManager.getOrientation(rotation, orientation)
        var deg = Math.toDegrees(orientation[0].toDouble())
        val d = declination ?: OutNow.position()?.let { (lat, lon) ->
            GeomagneticField(lat.toFloat(), lon.toFloat(), 0f, System.currentTimeMillis()).declination
        }?.also { declination = it }
        if (d != null) deg += d
        val h = (deg + 360) % 360
        val old = last
        if (old == null || Math.abs(((h - old + 540) % 360) - 180) > 5) {
            last = h
            onHeading(h)
        }
    }

    override fun onAccuracyChanged(s: Sensor?, accuracy: Int) {}
}
