import DwpFeed
import SwiftUI

// The watch's admin pages (dwp #243): the few things an admin needs away from
// the phone. Answer requests, ban a recent rider from live sharing (or lift a
// ban), and turn notifications off for everyone. The rest (quiet, hide,
// admins, crews) stays on the phone's You → Admin (Phone/AdminViews.swift).
// Same store and calls as the phone (Shared/AdminStore.swift): the last view
// shows at once, and every change says it's sending until dwp-api answers.

/// The link on the You page, only on a device linked to an admin rider. Says
/// when notifications are off and how many requests wait, so a glance is enough.
struct AdminLink: View {
    @EnvironmentObject var runs: Runs
    @ObservedObject private var store = AdminStore.shared

    var body: some View {
        if runs.isAdmin {
            NavigationLink { AdminHome() } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text("Admin").font(.headline)
                        if let n = store.data?.requests.count, n > 0 { RequestCount(n: n) }
                    }
                    if store.pushOff {
                        Text("Notifications OFF").font(.caption2.bold()).foregroundStyle(.red)
                    }
                }
            }
            .accessibilityIdentifier("open-admin")
            .task { await store.refresh() }
        }
    }
}

/// The orange count of waiting requests.
private struct RequestCount: View {
    let n: Int

    var body: some View {
        Text("\(n)").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.orange, in: Capsule()).foregroundStyle(.black)
    }
}

/// What went wrong with the last change, until the next one.
private struct Problem: View {
    @ObservedObject private var store = AdminStore.shared

    var body: some View {
        if let p = store.problem {
            Label(p, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
    }
}

/// Notifications switch, then Requests and Ban.
struct AdminHome: View {
    @ObservedObject private var store = AdminStore.shared

    var body: some View {
        List {
            if store.pushOff {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Notifications are OFF for everyone").font(.footnote.bold())
                    Text((store.data?.push.since.map { "Since \(AdminTime.show($0)) · " } ?? "") + "Need help too")
                        .font(.caption2)
                }
                .foregroundStyle(.white)
                .listRowBackground(RoundedRectangle(cornerRadius: 10).fill(Color.red))
            }
            Toggle("Notifications", isOn: Binding(
                get: { !store.pushOff },
                set: { on in Task { await store.change("push", ["off": !on]) } }))
                .disabled(store.busy.contains(AdminStore.busyKey("push")))
            NavigationLink { AdminRequestsPage() } label: {
                HStack {
                    Text("Requests")
                    if let n = store.data?.requests.count, n > 0 { RequestCount(n: n) }
                }
            }
            .accessibilityIdentifier("open-admin-requests")
            NavigationLink { AdminBanPage() } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ban")
                    if let bans = store.data?.bans, !bans.isEmpty {
                        Text(bans.count == 1 ? "1 banned now" : "\(bans.count) banned now")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("open-admin-ban")
            Problem()
        }
        .navigationTitle("Admin")
        .task { await store.refresh() }
    }
}

/// Device claims waiting for an answer: add or link, link to another rider,
/// or decline.
struct AdminRequestsPage: View {
    @ObservedObject private var store = AdminStore.shared
    @ObservedObject private var alerts = LiveAlerts.shared
    @State private var adding: AdminData.Device?
    @State private var linking: AdminData.Device?

    var body: some View {
        List {
            if store.data?.requests.isEmpty ?? true {
                Text("No requests waiting.").foregroundStyle(.secondary)
            }
            ForEach(store.data?.requests ?? []) { d in row(d) }
            Problem()
        }
        .navigationTitle("Requests")
        .task { await store.refresh() }
        .onAppear { alerts.loadRiders() }
        .confirmationDialog("Add \(adding?.claim ?? "") as a new rider?", isPresented: Binding(
            get: { adding != nil }, set: { if !$0 { adding = nil } }), titleVisibility: .visible) {
            if let d = adding, let name = d.claim {
                Button("Add and link") {
                    Task { await store.change("link", target: d.device, ["rider": name, "new": true]) }
                }
            }
        }
        .sheet(item: $linking) { d in
            NavigationStack {
                List(alerts.riders, id: \.self) { r in
                    Button(r) {
                        linking = nil
                        Task { await store.change("link", target: d.device, ["rider": r]) }
                    }
                }
                .navigationTitle("Link to…")
            }
        }
    }

    @ViewBuilder private func row(_ d: AdminData.Device) -> some View {
        let name = d.claim ?? "?"
        let known = alerts.riders.contains(name)
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(name)”").font(.headline)
            Text(known ? "existing rider" : "new rider").font(.caption2).foregroundStyle(.secondary)
            let lines = [d.model, d.via.map { "Heard from: \($0)" },
                         AdminTime.show(iso: d.claimed).map { "Asked \($0)" }].compactMap { $0 }
            if !lines.isEmpty {
                Text(lines.joined(separator: "\n")).font(.caption2).foregroundStyle(.secondary)
            }
            if store.busy.contains(AdminStore.busyKey("link", d.device))
                || store.busy.contains(AdminStore.busyKey("refuse", d.device)) {
                ProgressView()
            } else {
                Button(known ? "Link" : "Add \(name)") {
                    if known { Task { await store.change("link", target: d.device, ["rider": name]) } } else { adding = d }
                }
                .tint(.green)
                Button("Link to…") { linking = d }
                Button("Decline", role: .destructive) {
                    Task { await store.change("refuse", target: d.device) }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Riders banned now (tap to lift), then recent riders to ban, newest first.
struct AdminBanPage: View {
    @ObservedObject private var store = AdminStore.shared
    @State private var banning: String?
    @State private var lifting: String?

    /// Riders of the devices heard from lately, once each, in dwp-api's order.
    private var recent: [String] {
        var seen = Set<String>()
        return (store.data?.devices ?? []).compactMap(\.rider).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let bans = store.data?.bans ?? []
        let banned = Set(bans.map(\.who))
        List {
            if !bans.isEmpty {
                Section("Banned now") {
                    ForEach(bans) { b in
                        Button { lifting = b.who } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(b.who)
                                Text("until \(AdminTime.show(b.until))").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section {
                if recent.isEmpty {
                    Text("Nobody heard from lately.").foregroundStyle(.secondary)
                }
                ForEach(recent.filter { !banned.contains($0) }, id: \.self) { r in
                    Button(r) { banning = r }
                }
            } header: {
                Text(store.days == 1 ? "Riders today" : "Riders, last \(store.days) days")
            } footer: {
                Text("A ban stops their live sharing and ends what's open. Their app keeps recording.")
            }
            Problem()
        }
        .navigationTitle("Ban")
        .task { await store.refresh() }
        .confirmationDialog("No live sharing from \(banning ?? "") for…", isPresented: Binding(
            get: { banning != nil }, set: { if !$0 { banning = nil } }), titleVisibility: .visible) {
            if let who = banning { BanChoices(who: who) }
        }
        .confirmationDialog("Lift \(lifting ?? "")'s ban?", isPresented: Binding(
            get: { lifting != nil }, set: { if !$0 { lifting = nil } }), titleVisibility: .visible) {
            if let who = lifting {
                Button("Lift ban") { Task { await store.change("unban", ["who": who]) } }
            }
        }
    }
}
