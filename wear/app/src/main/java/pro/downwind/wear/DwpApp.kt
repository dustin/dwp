package pro.downwind.wear

import android.app.Application
import pro.downwind.wear.feed.FeedCache

/** Before any screen, tile or complication: the last good feeds from disk. */
class DwpApp : Application() {
    override fun onCreate() {
        super.onCreate()
        FeedCache.attach(cacheDir)
    }
}
