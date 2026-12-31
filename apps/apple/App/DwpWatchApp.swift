import DwpFeed
import HealthKit
import SwiftUI
import UserNotifications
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
                .modifier(TestFrame())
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
                        LiveAlerts.shared.refresh()  // its own push token, for runs without the phone
                        LiveAlerts.shared.loadCrews()  // whose going the run cards pick out (#95)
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
        UNUserNotificationCenter.current().delegate = WatchNotifications.shared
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
    }

    /// This watch's push token, for live run notifications without the phone.
    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        Task { @MainActor in LiveAlerts.shared.got(token: deviceToken) }
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        Task { @MainActor in LiveAlerts.shared.noToken(error) }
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

/// A tapped notification: the phone's live run alerts show on the watch
/// too, and tapping one opens Out now.
final class WatchNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WatchNotifications()

    /// The page a tapped notification asks for ("out"); ContentView goes there.
    @MainActor static let opened = OpenedPage()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { completionHandler([.banner, .sound]) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String
        // a plan (going) or the conditions (dwp #139) opens its spot's page, a live run Out now
        let page = ["going", "not-going", "conditions"].contains(kind ?? "") ? info["spot"] as? String : kind != nil ? "out" : nil
        DispatchQueue.main.async {
            if let page { MainActor.assumeIsolated { WatchNotifications.opened.page = page } }
            completionHandler()
        }
    }
}

@MainActor
final class OpenedPage: ObservableObject {
    @Published var page: String?
}
