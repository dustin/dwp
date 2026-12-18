package pro.downwind.wear.record

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper

/**
 * Which way the device faces (degrees from true north, once a position is
 * known for the declination), from the rotation-vector sensor, as Nearby's
 * compass does it; a change under 5° is not passed on. For the buoy rose
 * (dwp #87): start() when it's on screen, stop() when it leaves. No sensor
 * (or none yet): no calls, and the rose stays north-up. With onPosition,
 * also where the device is (coarse, with location permission only), for the
 * arrow to the buoy.
 */
class HeadingSensor(
    private val context: Context,
    private val onPosition: ((Double, Double) -> Unit)? = null,
    private val onHeading: (Double) -> Unit,
) : SensorEventListener {
    private val sm = context.getSystemService(SensorManager::class.java)
    private var here: Pair<Double, Double>? = null
    private val located = object : LocationListener {
        override fun onLocationChanged(l: Location) = took(l)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
    }

    private fun took(l: Location) {
        here = l.latitude to l.longitude
        onPosition?.invoke(l.latitude, l.longitude)
    }
    private val rotation = FloatArray(9)
    private val orientation = FloatArray(3)
    private var last: Double? = null
    private var declination: Float? = null

    fun start() {
        sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_UI) }
        if (onPosition == null) return
        val granted = listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
            .any { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        if (!granted) return
        val lm = context.getSystemService(LocationManager::class.java) ?: return
        runCatching {
            lm.getProviders(true).mapNotNull { lm.getLastKnownLocation(it) }.maxByOrNull { it.time }?.let { took(it) }
            // Buoys are kilometers away: a fix a minute (or 500 m) is plenty.
            val p = if (lm.allProviders.contains("fused")) "fused" else LocationManager.NETWORK_PROVIDER
            lm.requestLocationUpdates(p, 60_000L, 500f, located, Looper.getMainLooper())
        }
    }

    fun stop() {
        runCatching { sm?.unregisterListener(this) }
        if (onPosition != null) runCatching { context.getSystemService(LocationManager::class.java)?.removeUpdates(located) }
    }

    override fun onSensorChanged(e: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(rotation, e.values)
        SensorManager.getOrientation(rotation, orientation)
        var deg = Math.toDegrees(orientation[0].toDouble())
        val d = declination ?: (here ?: OutNow.position())?.let { (lat, lon) ->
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
