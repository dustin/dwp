package pro.downwind.wear.record

import android.os.Build

/**
 * Test runs (2026-12-25, after a test sent Need help to everyone): the
 * emulator's live runs say `test: true`, so dwp-api sends their messages only
 * to the rider's other devices (marked "Test") and keeps them off everyone
 * else's maps and the bot. A real watch or phone is never a test, whatever
 * the build: CI's debug APKs are what riders install.
 */
object TestMode {
    val on: Boolean by lazy {
        Build.FINGERPRINT.startsWith("generic") || Build.FINGERPRINT.contains("emulator") ||
            Build.HARDWARE == "goldfish" || Build.HARDWARE == "ranchu" || Build.PRODUCT.contains("sdk")
    }
}
