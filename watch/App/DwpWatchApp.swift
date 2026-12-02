import DwpFeed
import SwiftUI
import WatchKit
import WidgetKit

@main
struct DwpWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(runs)
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                    if p == .active { Task { await runs.flush() } }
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
    }

    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            if let refresh = task as? WKApplicationRefreshBackgroundTask {
                WidgetCenter.shared.reloadAllTimelines()
                schedule()
                Task { @MainActor in
                    await Runs.shared.flush() // anything still in the run outbox
                    refresh.setTaskCompletedWithSnapshot(false)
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
