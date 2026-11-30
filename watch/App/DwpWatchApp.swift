import DwpFeed
import SwiftUI
import WatchKit
import WidgetKit

@main
struct DwpWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                }
        }
    }
}

/// Background refresh: every 15 minutes in daylight, nudge the
/// complications to reload. Nothing overnight.
final class AppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() { schedule() }

    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            if let refresh = task as? WKApplicationRefreshBackgroundTask {
                WidgetCenter.shared.reloadAllTimelines()
                schedule()
                refresh.setTaskCompletedWithSnapshot(false)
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
    static func next(after now: Date) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = FeedTime.hawaii
        let soon = now.addingTimeInterval(15 * 60)
        let c = cal.dateComponents([.hour, .minute], from: soon)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if minutes >= 5 * 60 + 30 && minutes <= 19 * 60 + 30 { return soon }
        let start = cal.date(bySettingHour: 5, minute: 30, second: 0, of: soon) ?? soon
        return start > soon ? start : cal.date(byAdding: .day, value: 1, to: start) ?? soon
    }
}
