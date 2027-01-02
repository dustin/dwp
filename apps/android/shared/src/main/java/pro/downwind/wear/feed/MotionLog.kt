package pro.downwind.wear.feed

import kotlin.math.abs
import kotlin.math.roundToLong

/**
 * Raw watch motion during a run (dwp #253), in the same gzipped CSV as the
 * Apple Watch's (apps/apple/DwpFeed/Sources/DwpFeed/MotionLog.swift), so
 * the dwp database reads both the same way. Columns:
 *
 * - `t_ms`: epoch milliseconds
 * - `ax, ay, az`: user acceleration in g (gravity taken out)
 * - `gx, gy, gz`: gravity in g, pointing down (Core Motion's sign, so the
 *   opposite of Android's gravity sensor: face up reads z = -1)
 * - `rx, ry, rz`: rotation rate in rad/s
 *
 * in the watch's own axes, which Android and Apple share.
 */
object MotionLog {
    const val HEADER = "t_ms,ax,ay,az,gx,gy,gz,rx,ry,rz\n"
    const val G = 9.80665

    /** One line from Android's sensors: linear acceleration and gravity in m/s², gyro in rad/s. */
    fun row(tMs: Long, linear: FloatArray, gravity: FloatArray, gyro: FloatArray): String = buildString {
        append(tMs)
        for (i in 0..2) append(',').append(fixed4(linear[i] / G))
        for (i in 0..2) append(',').append(fixed4(-gravity[i] / G))
        for (i in 0..2) append(',').append(fixed4(gyro[i].toDouble()))
        append('\n')
    }

    /** 4 decimals, no exponent, "-0.0000" written as "0.0000"; nothing for NaN. */
    fun fixed4(x: Double): String {
        if (!x.isFinite()) return ""
        val n = (x * 10_000).roundToLong()
        val a = abs(n)
        val s = "${a / 10_000}.${(a % 10_000).toString().padStart(4, '0')}"
        return if (n < 0) "-$s" else s
    }
}
