package pro.downwind.wear

import android.app.Application
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.RunUploads

/**
 * Before any screen, tile or complication: the last good feeds from disk,
 * and the recorder's pieces (a run cut short by a crash or a dead battery
 * is picked up or saved here).
 */
class DwpApp : Application() {
    override fun onCreate() {
        super.onCreate()
        FeedCache.attach(cacheDir)
        RunUploads.init(this)
        RunPrefs.init(this)
        LiveSender.init(this)
        OutNow.init(this)
        Recorder.init(this)
    }
}
