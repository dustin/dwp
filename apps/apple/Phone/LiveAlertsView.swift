import SwiftUI
import UIKit

/// For the APNs token, which only an app delegate hears.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in LiveAlerts.shared.got(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in LiveAlerts.shared.noToken(error) }
    }
}

/// "Notify me" on the You page.
struct LiveAlertsView: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        Toggle("When someone says they're going", isOn: $alerts.prefs.going)
        Toggle("When someone starts a run", isOn: $alerts.prefs.started)
        Toggle("When they finish", isOn: $alerts.prefs.ended)
        Toggle("Their messages from the water", isOn: $alerts.prefs.messages)
        Picker("When they're nearly there", selection: $alerts.prefs.arriving) {
            Text("Off").tag(0)
            ForEach([5, 10, 15, 20, 30], id: \.self) { Text("\($0) min out").tag($0) }
        }
        if alerts.prefs.follows {
            NavigationLink {
                LiveAlertRiders()
            } label: {
                LabeledContent("Riders", value: alerts.prefs.everyone ? "Everyone"
                               : alerts.prefs.riders.isEmpty ? "Nobody"
                               : alerts.prefs.riders.map(\.capitalized).joined(separator: ", "))
            }
            Toggle("Replays too", isOn: $alerts.prefs.replays)
            Toggle("Unknown riders too", isOn: $alerts.prefs.guests)
        }
        Toggle("Help requests from any rider", isOn: $alerts.prefs.help)
        if alerts.prefs.on {
            Text("This phone: \(alerts.status)").font(.footnote).foregroundStyle(.secondary)
        }
        if alerts.denied && alerts.prefs.on {
            Button("Notifications are off for Downwind Pro. Turn them on in Settings.") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(.footnote)
        }
    }
}

private struct LiveAlertRiders: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        List {
            Toggle("Everyone", isOn: $alerts.prefs.everyone)
            if !alerts.prefs.everyone {
                Section {
                    ForEach(choices, id: \.self) { r in
                        Toggle(r.capitalized, isOn: Binding(
                            get: { alerts.prefs.riders.contains(r) },
                            set: { on in
                                var rs = Set(alerts.prefs.riders)
                                if on { rs.insert(r) } else { rs.remove(r) }
                                alerts.prefs.riders = rs.sorted()
                            }))
                    }
                }
            }
        }
        .navigationTitle("Riders")
        .onAppear { alerts.loadRiders() }
    }

    /// The published riders, plus any picked before (so one can be unpicked).
    private var choices: [String] { Array(Set(alerts.riders + alerts.prefs.riders)).sorted() }
}
