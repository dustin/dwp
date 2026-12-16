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

/// Notification management, its own page opened from the You page.
struct NotificationsView: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        List {
            Section {
                Toggle("When someone says they're going", isOn: $alerts.prefs.going)
                Toggle("When someone starts a run", isOn: $alerts.prefs.started)
                Toggle("When they finish", isOn: $alerts.prefs.ended)
                Toggle("Their messages from the water", isOn: $alerts.prefs.messages)
                NavigationLink {
                    NearlyThere()
                } label: {
                    let asked = alerts.prefs.asks.filter { $0.every || $0.day == LiveAlerts.today }
                    LabeledContent("When they're nearly there",
                                   value: asked.isEmpty ? "Nobody" : asked.map(\.rider.capitalized).joined(separator: ", "))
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
        .navigationTitle("Notifications")
    }
}

/// "When they're nearly there" (#75): each rider with their own bell.
private struct NearlyThere: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        List {
            Section {
                ForEach(choices, id: \.self) { r in
                    HStack {
                        Text(r.capitalized)
                        Spacer()
                        if let a = alerts.ask(r) {
                            Text(ArrivalBell.label(a)).font(.subheadline).foregroundStyle(.tint)
                        }
                        ArrivalBell(rider: r)
                    }
                }
            } header: {
                Text("Tell me when they're close")
            } footer: {
                Text("Only you are told. It needs a destination set on the run. \"Today\" is once for each time, and ends at midnight. Your phone and watch share this list.")
            }
        }
        .navigationTitle("Nearly there")
        .onAppear { alerts.loadRiders() }
    }

    private var choices: [String] { Array(Set(alerts.riders + alerts.prefs.asks.map(\.rider))).sorted() }
}

/// The bell on a rider (live map cards, Nearly there): blue once asked;
/// tap for the sheet.
struct ArrivalBell: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    let rider: String
    var showMinutes = false
    @State private var editing = false

    var body: some View {
        let a = alerts.ask(rider)
        Button { editing = true } label: {
            VStack(spacing: 1) {
                Image(systemName: a == nil ? "bell" : "bell.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(a == nil ? Color.secondary : Color.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(a == nil ? Color(.tertiarySystemFill) : Color.accentColor))
                if showMinutes, let a {
                    Text(a.times).font(.caption2.bold()).foregroundStyle(.tint)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a == nil ? "Tell me when \(rider.capitalized)'s close" : "Nearly there: " + Self.label(a!))
        .sheet(isPresented: $editing) { ArrivalSheet(rider: rider) }
    }

    static func label(_ a: LiveAlerts.Ask) -> String { a.times + " · " + (a.every ? "every run" : "today") }
}

/// Minutes out (any number of times), today or every run.
private struct ArrivalSheet: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    @Environment(\.dismiss) private var dismiss
    let rider: String
    @State private var minutes: Set<Int> = [15]
    @State private var every = false

    var body: some View {
        let asked = alerts.ask(rider)
        VStack(alignment: .leading, spacing: 14) {
            Text("Tell me when \(rider.capitalized)'s close").font(.title3.bold())
            Text("Minutes from the destination set on the run, by its ETA. Pick any. Only you are told.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(LiveAlerts.minuteChoices, id: \.self) { m in
                    let on = minutes.contains(m)
                    Button {
                        if on { minutes.remove(m) } else { minutes.insert(m) }
                    } label: {
                        Text("\(m)").font(.body.weight(on ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.accentColor : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Picker("When", selection: $every) {
                Text("Today").tag(false)
                Text("Every run").tag(true)
            }
            .pickerStyle(.segmented)
            Button {
                alerts.setAsk(rider, minutes: Array(minutes), every: every)
                dismiss()
            } label: {
                Text(asked == nil ? "Notify me" : "Update").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(minutes.isEmpty)
            if asked != nil {
                Button("Stop telling me", role: .destructive) {
                    alerts.setAsk(rider, minutes: [], every: false)
                    dismiss()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(20)
        .presentationDetents([.medium])
        .onAppear {
            if let a = asked { minutes = Set(a.minutes); every = a.every }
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
