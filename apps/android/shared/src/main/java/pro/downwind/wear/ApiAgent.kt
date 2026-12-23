package pro.downwind.wear

import android.content.Context
import android.os.Build

/**
 * The User-Agent on every call to dwp-api: which app, its build and the
 * device, so the bot's !people can tell a live device from a stale one and
 * show what each build is doing. Android's own ("Dalvik/2.1.0 ...") says
 * nothing about the app; iOS's already carries the build.
 */
object ApiAgent {
    @Volatile
    var value: String = "DownwindPro"
        private set

    /** "DownwindPro-phone/1.0.12341 (Android 14; Google Pixel 8)": `app` is "phone" or "wear". */
    fun init(context: Context, app: String) {
        val p = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        val ver = "${p?.versionName ?: "?"}.${p?.longVersionCode ?: 0}"
        value = ascii("DownwindPro-$app/$ver (Android ${Build.VERSION.RELEASE}; ${Build.MANUFACTURER} ${Build.MODEL})")
    }

    /** Header values must be plain ASCII. */
    private fun ascii(s: String) = s.map { if (it.code in 32..126) it else '?' }.joinToString("")
}
