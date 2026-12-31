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

/// Notification management, its own page opened from the You page. A list of
/// crews — the ones this device's rider is in, then the two that cover
/// everyone — each opening what that crew says. All three say the same five
/// kinds (help, on unless turned off, is one of them); the two virtual ones are this device's own switches, which
/// POST /app/push carries. Only a real crew is changed through
/// POST /app/crews/flags.
struct NotificationsView: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View { screenBody.screenName("notifications") }

    @ViewBuilder private var screenBody: some View {
        List {
            Section("Crews") {
                ForEach(alerts.crews) { crew in
                    NavigationLink {
                        CrewNotifications(id: crew.id)
                    } label: {
                        LabeledContent(crew.name, value: summary(crew))
                    }
                }
                if alerts.crews.isEmpty {
                    // An empty list is a failure, not an empty crew: say which.
                    Text(alerts.crewNote ?? "Asking dwp-api which crews you're in…")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let note = alerts.crewNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(LiveAlerts.conditionSides, id: \.key) { side in
                    NavigationLink {
                        ConditionsPick(side: side.key, name: side.name)
                    } label: {
                        LabeledContent(side.name, value: LiveAlerts.conditionLevels
                            .first { $0.key == alerts.prefs.conditions[side.key] }?.name ?? "Off")
                    }
                }
            } header: {
                Text("Conditions")
            } footer: {
                Text("Once as a run shapes up, at the level you pick or higher, and once when it drops off. Before 11:00 only a run that's already looking good.")
            }
            Section {
                NavigationLink {
                    NearlyThere()
                } label: {
                    let asked = alerts.prefs.asks.filter { $0.every || $0.day == LiveAlerts.today }
                    LabeledContent("When they're nearly there",
                                   value: asked.isEmpty ? "Nobody" : asked.map(\.rider).joined(separator: ", "))
                }
            }
            Section {
                // Shown whether or not anything is on: this is where a phone
                // that isn't getting anywhere says why, and "everything is off"
                // is exactly when that matters.
                if !alerts.status.isEmpty {
                    Text("This phone: \(alerts.status)").font(.footnote).foregroundStyle(.secondary)
                }
                if alerts.denied && alerts.something {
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
        .onAppear { alerts.loadCrews() }
    }

    /// What a crew tells this device, in a word: On, Off, Help only or Some of the five.
    /// A real crew also says how many riders it has.
    private func summary(_ crew: LiveAlerts.Crew) -> String {
        let f = alerts.flags(crew)
        let on = [f.going, f.started, f.ended, f.messages, f.help].filter { $0 }.count
        let says = on == 0 ? "Off" : on == 5 ? "On" : f.help && on == 1 ? "Help only" : "Some"
        guard crew.real else { return says }
        let n = crew.riders.count
        return (n == 1 ? "1 rider" : "\(n) riders") + " · " + says
    }
}

/// What one crew says: the five kinds, as this device's rider wants them in
/// it. A real crew's go to dwp-api; the two that cover everyone are this
/// device's own switches.
struct CrewNotifications: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    /// Which crew, by id. Not the crew itself: a `Crew` is a value, so a copy
    /// handed in here would keep the flags it was opened with and every toggle
    /// on this page would snap back. Looked up instead, so the page follows
    /// `alerts.crews` as it is patched and as dwp-api answers.
    let id: String

    private var crew: LiveAlerts.Crew? {
        alerts.crews.first { $0.id == id }
    }

    var body: some View {
        if let crew {
            flags(crew)
        } else {
            Text("That crew is gone.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func flags(_ crew: LiveAlerts.Crew) -> some View {
        List {
            Section {
                Toggle("When someone says they're going", isOn: toggle(crew, \.going))
                Toggle("When someone starts a run", isOn: toggle(crew, \.started))
                Toggle("When they finish", isOn: toggle(crew, \.ended))
                Toggle("Their messages from the water", isOn: toggle(crew, \.messages))
            } header: {
                Text(crew.name)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(roster(crew))
                    if let note = alerts.crewNote {
                        Text(note).foregroundStyle(.secondary)
                    }
                }
            }
            WhichRuns(crew: crew)
            Section {
                Toggle("When someone asks for help", isOn: toggle(crew, \.help))
            } footer: {
                Text(Self.helpNote(crew))
            }
        }
        .navigationTitle(crew.name)
    }

    /// What turning help off here does. Crews add up: off here stops Need help
    /// coming through this crew only, and it still comes through any other
    /// crew that covers that rider and has it on.
    static func helpNote(_ crew: LiveAlerts.Crew) -> String {
        let only = "Need help comes at once, as a time-sensitive alert. Off here stops it coming through "
        switch crew.virtual {
        case "registered":
            return only + "this one only: you still hear it from riders in your crews that have it on."
        case "unregistered":
            return only + "this one only: it covers riders who aren't linked or are live under a made-up name."
        default:
            return only + "this crew only: you still hear these riders through Any Registered User, or another crew, if help is on there."
        }
    }

    /// The crew's riders, or what a virtual crew stands for when it has none.
    private func roster(_ crew: LiveAlerts.Crew) -> String {
        let names = crew.riders.joined(separator: ", ")
        return names.isEmpty ? crew.standsFor : names
    }

    /// One toggle: this kind, read and written back with the rest as they are.
    /// Both come from alerts.flags, so a toggle doesn't snap back.
    private func toggle(_ crew: LiveAlerts.Crew,
                        _ kind: WritableKeyPath<LiveAlerts.Flags, Bool>) -> Binding<Bool> {
        Binding(
            get: { alerts.flags(crew)[keyPath: kind] },
            set: { v in
                var f = alerts.flags(crew)
                f[keyPath: kind] = v
                alerts.setCrewFlags(crew, f)
            })
    }
}

/// Which runs a crew hears about (dwp #116): downwinds only, or any run, and
/// of those any activity or the ones picked. Starts, finishes and messages go
/// by it; a call for help never does.
private struct WhichRuns: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    @ObservedObject private var choices = RunChoiceStore.shared
    let crew: LiveAlerts.Crew

    var body: some View {
        let f = alerts.flags(crew)
        Section {
            Toggle("Downwind runs only", isOn: Binding(
                get: { alerts.flags(crew).downwindOnly },
                set: { v in change { $0.downwindOnly = v } }))
            Toggle("Every activity", isOn: Binding(
                get: { (alerts.flags(crew).activities ?? []).isEmpty },
                set: { v in change { $0.activities = v ? nil : choices.activities.map(\.slug) } }))
            if let picked = f.activities, !picked.isEmpty {
                ForEach(choices.activities) { a in
                    Button {
                        change { f in
                            var set = Set(f.activities ?? [])
                            if set.contains(a.slug) { set.remove(a.slug) } else { set.insert(a.slug) }
                            // none picked would hear nothing: that's every activity
                            f.activities = set.isEmpty ? nil : choices.activities.map(\.slug).filter(set.contains)
                        }
                    } label: {
                        HStack {
                            Text(a.name).foregroundStyle(.primary)
                            Spacer()
                            if picked.contains(a.slug) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }
        } header: {
            Text("Which runs")
        } footer: {
            Text("Starts, finishes and messages only for these runs. Going says no activity, so it always comes through, and so does a call for help.")
        }
    }

    private func change(_ edit: (inout LiveAlerts.Flags) -> Void) {
        var f = alerts.flags(crew)
        edit(&f)
        alerts.setCrewFlags(crew, f)
    }
}

/// One side's conditions alerts (dwp #139): off, or the lowest level to hear.
private struct ConditionsPick: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    let side: String
    let name: String

    var body: some View {
        List {
            Section {
                row(nil, "Off", "")
                ForEach(LiveAlerts.conditionLevels, id: \.key) { l in row(l.key, l.name, l.from) }
            } header: {
                Text("\(name), tell me at")
            } footer: {
                Text("The same run rating the conditions pages show. A higher level is told too.")
            }
        }
        .navigationTitle(name)
    }

    private func row(_ key: String?, _ label: String, _ from: String) -> some View {
        Button {
            alerts.prefs.conditions[side] = key
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if !from.isEmpty { Text(from).foregroundStyle(.secondary) }
                if alerts.prefs.conditions[side] == key { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}

/// "When they're nearly there" (#75): each rider with their own bell. The
/// riders in this device's crews first, then the rest who ride (#254).
private struct NearlyThere: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        let crew = alerts.crewRiders
        let mates = alerts.askChoices.filter { crew.contains($0.lowercased()) }
        let others = alerts.askChoices.filter { !crew.contains($0.lowercased()) }
        List {
            if !mates.isEmpty {
                Section("Your crews") { ForEach(mates, id: \.self) { rider($0) } }
            }
            Section {
                ForEach(others, id: \.self) { rider($0) }
            } header: {
                Text(mates.isEmpty ? "Tell me when they're close" : "Other riders")
            } footer: {
                Text("Only you are told. It needs a destination set on the run. \"Today\" is once for each time, and ends at midnight. Your phone and watch share this list.")
            }
        }
        .navigationTitle("Nearly there")
        .onAppear {
            alerts.loadCrews()
            alerts.loadRiders()
        }
    }

    private func rider(_ r: String) -> some View {
        HStack {
            Text(r)
            Spacer()
            if let a = alerts.ask(r) {
                Text(ArrivalBell.label(a)).font(.subheadline).foregroundStyle(.tint)
            }
            ArrivalBell(rider: r)
        }
    }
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
        .accessibilityLabel(a == nil ? "Tell me when \(rider)'s close" : "Nearly there: " + Self.label(a!))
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
            Text("Tell me when \(rider)'s close").font(.title3.bold())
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

