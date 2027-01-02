package pro.downwind.wear

import android.app.Application
import androidx.wear.ongoing.OngoingActivity
import androidx.wear.ongoing.Status
import pro.downwind.wear.feed.FeedCache
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.MotionUploads
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.RunUploads
import pro.downwind.wear.ui.MainActivity

/**
 * Before any screen, tile or complication: the last good feeds from disk,
 * and the recorder's pieces (a run cut short by a crash or a dead battery
 * is picked up or saved here), and a word to the phone app if there is one.
 */
class DwpApp : Application() {
    override fun onCreate() {
        super.onCreate()
        ApiAgent.init(this, "wear")
        FeedCache.attach(cacheDir)
        RunUploads.init(this)
        MotionUploads.init(this)
        RunPrefs.init(this)
        // the person's units (dwp #255) before anything draws
        pro.downwind.wear.feed.Units.current = pro.downwind.wear.Runs.get(this).units.value
        LiveSender.init(this)
        OutNow.init(this)
        Recorder.init(
            this,
            Recorder.Config(
                app = "wear", device = "watch", activity = MainActivity::class.java, icon = R.drawable.ic_wind,
                heartRate = true, motion = true, sink = RunUploads,
                onChange = { Pairing.tellPhone(this) },
                ongoing = { ctx, id, note, open ->
                    // Keeps the run screen up rather than the watch face, and puts a
                    // one-tap way back on the watch face when it isn't.
                    OngoingActivity.Builder(ctx, id, note)
                        .setStaticIcon(R.drawable.ic_wind)
                        .setTouchIntent(open)
                        .setStatus(Status.Builder().addTemplate("Recording").build())
                        .build()
                        .apply(ctx)
                },
            ),
        )
        WearPush.init(this)
        Pairing.tellPhone(this)
    }
}
