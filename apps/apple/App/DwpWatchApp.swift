import DwpFeed
import HealthKit
import SwiftUI
import WatchKit
import WidgetKit

@main
struct DwpWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @StateObject private var recorder = Recorder.shared
    @StateObject private var uploads = RunUploads.shared
    @StateObject private var live = LiveSender.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(runs)
                .environmentObject(recorder)
                .environmentObject(uploads)
                .environmentObject(live)
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                    if p == .background { WhosOut.shared.stop() } // the page starts it again
                    if p == .active {
                        Task { await runs.flush() }
                        uploads.kick()
                    }
                }
        }
    }
}

/// Background refresh: every 15 minutes in daylight, nudge the
/// complications to reload and send any run events still waiting.
/// Nothing overnight.
final class AppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        schedule()
        Pairing.shared.start() // tell the phone this watch's id
        // A run whose app and workout both died (reboot, dead battery) is
        // saved from its journal, unless the workout comes back first.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            Recorder.shared.finishOrphans()
            RunUploads.shared.kick()
        }
        // Out now's first start stalled a swipe 3 s (making its location
        // manager, reading its cached list): do it while nothing's moving.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            _ = WhosOut.shared
        }
        // Out now's first start cost a 3 s stall mid-swipe (its location
        // manager, its cached list): get them ready while nothing's moving.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            WhosOut.shared.warm()
        }
    }

    /// The app died mid-run and watchOS relaunched it: take the workout back.
    func handleActiveWorkoutRecovery() {
        Recorder.shared.health.recoverActiveWorkoutSession { session, _ in
            guard let session else { return }
            Task { @MainActor in Recorder.shared.recover(session) }
        }
    }

    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            if let refresh = task as? WKApplicationRefreshBackgroundTask {
                WidgetCenter.shared.reloadAllTimelines()
                schedule()
                Task { @MainActor in
                    await Runs.shared.flush() // anything still in the run outbox
                    await RunUploads.shared.step()
                    refresh.setTaskCompletedWithSnapshot(false)
                }
            } else if let urlTask = task as? WKURLSessionRefreshBackgroundTask,
                      urlTask.sessionIdentifier == RunUploads.sessionId {
                Task { @MainActor in
                    // Touching the uploads wakes their session, which delivers what's done.
                    RunUploads.shared.backgroundDone = { urlTask.setTaskCompletedWithSnapshot(false) }
                    RunUploads.shared.kick()
                }
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }

    func schedule() {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: Self.next(after: Date()),
                                                         userInfo: nil) { _ in }
    }

    /// 15 minutes on between 05:30 and 19:30 Hawaii time, else 05:30 next.
    static func next(after now: Date) -> Date { FeedTime.nextFetch(after: now, every: 15 * 60) }
}
