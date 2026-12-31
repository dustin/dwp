package pro.downwind.phone

import android.app.Application
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import pro.downwind.wear.ApiAgent
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs

/**
 * The Android phone companion, like the iPhone app (apps/apple/Phone/): the same
 * conditions as the watch with a spot picker, You (name, stats, uploads),
 * GPX upload by sharing a file to it, recording runs, the live map, and
 * talking to the Wear OS watch (Pairing). The recorder, live sending, Who's
 * out and the feeds are the Wear OS app's (apps/android/shared).
 *
 * Before any screen: the last good feeds from disk, the uploads, and a run
 * cut short by the app dying is picked up or saved.
 */
class PhoneApp : Application() {
    override fun onCreate() {
        super.onCreate()
        ApiAgent.init(this, "phone")
        FeedCache.attach(cacheDir)
        Uploads.init(this)
        Health.init(this)
        RunPrefs.init(this)
        // the person's units (dwp #255) before anything draws
        pro.downwind.wear.feed.Units.current = pro.downwind.wear.Runs.get(this).units.value
        EditQueue.init(this)
        GearEdits.init(this)
        RunEdits.init(this)
        RecentlyDeleted.init(this)
        RunChecks.init(this)
        // the phone's own runs and their checks (dwp #176, #195), off the main thread
        LocalRuns.start(this)
        RunChecks.kick()
        RunPrefs.onChange = { Pairing.sendToWatch(this) }
        LiveSender.init(this)
        Escort.init(this)
        OutNow.init(this, trails = true)
        Recorder.init(
            this,
            Recorder.Config(
                app = "phone", device = "phone", activity = MainActivity::class.java, icon = R.drawable.ic_wind,
                heartRate = false, sink = Uploads,
                liveElsewhere = { Pairing.watchLive },
                liveSession = { Pairing.watchLiveSession },
                speaks = true,
            ),
        )
        LiveAlerts.init(this)
        // Who's in the rider's crews (the Crew badge), here and on the watch.
        MainScope().launch { LiveAlerts.crews.collect { cs -> RunPrefs.takeCrewRiders(cs.filter { it.real }.flatMap { it.riders }) } }
        DataExport.init(this)
        Pairing.start(this)
        UploadWorker.schedule(this)
    }
}
