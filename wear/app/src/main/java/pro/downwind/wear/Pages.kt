package pro.downwind.wear

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import pro.downwind.wear.ui.MainActivity

/**
 * Which page a complication or tile tap opens: a spot's file name
 * ("kihei", "maliko") or "pick". Opening the app any other way starts on
 * the pick page.
 */
object Pages {
    const val EXTRA = "page"
    const val PICK = "pick"
    const val OUT = "out"

    fun intent(context: Context, page: String): Intent =
        Intent(context, MainActivity::class.java)
            .putExtra(EXTRA, page)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    fun tap(context: Context, page: String): PendingIntent =
        PendingIntent.getActivity(
            context,
            page.hashCode(),
            intent(context, page),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
}
