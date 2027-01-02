package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Test

class MotionLogTest {
    @Test
    fun fixed() {
        assertEquals("0.0000", MotionLog.fixed4(-0.00001))
        assertEquals("-1.2346", MotionLog.fixed4(-1.23456))
        assertEquals("12.0500", MotionLog.fixed4(12.05))
        assertEquals("", MotionLog.fixed4(Double.NaN))
    }

    @Test
    fun rowInAppleUnits() {
        // at rest, face up: Android's gravity reads +g on z, Core Motion's -1
        val r = MotionLog.row(1_700_000_000_123, floatArrayOf(0f, 0f, 9.80665f), floatArrayOf(0f, 0f, 9.80665f), floatArrayOf(0.5f, 0f, -0.25f))
        assertEquals("1700000000123,0.0000,0.0000,1.0000,0.0000,0.0000,-1.0000,0.5000,0.0000,-0.2500\n", r)
    }
}
