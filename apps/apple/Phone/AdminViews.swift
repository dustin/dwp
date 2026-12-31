import DwpFeed
import SwiftUI

// Admin controls (api/src/API/Admin.hs): what the bot's room admins do with
// !push, !quiet, !hide, !refuse, !ban, !end and link requests, from a phone
// linked to an admin rider. Shown only when the state says `admin`.
//
// The data and the calls are in Shared/AdminStore.swift (the watch uses them too).

/// The red line that says notifications are off for everyone, Need help
/// included. On the You page and the admin page while they're off.
struct PushOffBanner: View {
    let since: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Notifications are OFF for everyone").font(.subheadline.bold())
            Text((since.map { "Since \(AdminTime.show($0)) · " } ?? "") + "Need help alerts are not going out either")
                .font(.caption)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.red, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// You → Admin.
struct AdminView: View {
    @ObservedObject private var store = AdminStore.shared

    var body: some View { screenBody.screenName("admin") }

    @ViewBuilder private var screenBody: some View {
        List {
            if store.pushOff {
                Section { PushOffBanner(since: store.data?.push.since) }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section {
                Toggle("Notifications for everyone", isOn: Binding(
                    get: { !store.pushOff },
                    set: { on in Task { await store.change("push", ["off": !on]) } }))
                    .disabled(store.busy.contains(AdminStore.busyKey("push")))
            } footer: {
                Text("Off: nothing goes to anyone's phone or watch, Need help included. Each one is posted to the admin room instead, never sent later.")
            }
            Section {
                NavigationLink { AdminRequestsView() } label: {
                    HStack {
                        Text("Requests")
                        if let n = store.data?.requests.count, n > 0 {
                            Text("\(n)").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 1)
                                .background(Color.orange, in: Capsule()).foregroundStyle(.black)
                        }
                    }
                }
                NavigationLink { AdminDevicesView() } label: {
                    LabeledContent("Recent devices", value: store.data.map { "\($0.devices.count)" } ?? "")
                }
                NavigationLink { AdminBansView() } label: {
                    LabeledContent("Bans", value: store.data.map { $0.bans.isEmpty ? "none" : "\($0.bans.count) now" } ?? "")
                }
                NavigationLink { AdminAdminsView() } label: {
                    LabeledContent("Admins", value: store.data?.admins.map(\.rider).joined(separator: ", ") ?? "")
                }
                NavigationLink { AdminCrewsView() } label: {
                    LabeledContent("Crews", value: store.data?.crews.map { "\($0.count)" } ?? "")
                }
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Admin")
        .refreshable { await store.refresh() }
        .task { await store.refresh() }
    }
}

/// Device claims waiting for an answer, as the bot posts them.
struct AdminRequestsView: View {
    @ObservedObject private var store = AdminStore.shared
    @ObservedObject private var alerts = LiveAlerts.shared
    @State private var adding: AdminData.Device?
    @State private var linking: AdminData.Device?

    var body: some View {
        List {
            if store.data?.requests.isEmpty ?? true {
                Text("No requests waiting.").foregroundStyle(.secondary)
            }
            ForEach(store.data?.requests ?? []) { d in
                let name = d.claim ?? "?"
                let known = alerts.riders.contains(name)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("“\(name)”").font(.headline)
                        Text(known ? "existing rider" : "new rider").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(d.short).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    let lines = [d.about.isEmpty ? nil : d.about,
                                 d.via.map { "Heard about it from: \($0)" },
                                 AdminTime.show(iso: d.claimed).map { "Asked \($0)" }].compactMap { $0 }
                    Text(lines.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                    if store.busy.contains(AdminStore.busyKey("link", d.device))
                        || store.busy.contains(AdminStore.busyKey("refuse", d.device)) {
                        ProgressView()
                    } else {
                        HStack {
                            Button(known ? "Link" : "Add \(name)") {
                                if known { Task { await store.change("link", target: d.device, ["rider": name]) } } else { adding = d }
                            }
                            .buttonStyle(.borderedProminent).tint(.green)
                            Button("Link to…") { linking = d }.buttonStyle(.bordered)
                            Button("Decline", role: .destructive) {
                                Task { await store.change("refuse", target: d.device) }
                            }
                            .buttonStyle(.bordered)
                        }
                        .font(.subheadline)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Text("A link is done by the bot, which edits the request's post in the admin room; the request goes from here once it has.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Requests")
        .refreshable { await store.refresh() }
        .onAppear { alerts.loadRiders() }
        .confirmationDialog("Add \(adding?.claim ?? "") as a new rider?", isPresented: Binding(
            get: { adding != nil }, set: { if !$0 { adding = nil } }), titleVisibility: .visible) {
            if let d = adding, let name = d.claim {
                Button("Add \(name) and link this device") {
                    Task { await store.change("link", target: d.device, ["rider": name, "new": true]) }
                }
            }
        } message: {
            Text("They get a page at \(adding?.claim ?? "").downwind.pro after the next publish.")
        }
        .sheet(item: $linking) { d in
            NavigationStack {
                List(alerts.riders, id: \.self) { r in
                    Button(r) {
                        linking = nil
                        Task { await store.change("link", target: d.device, ["rider": r]) }
                    }
                }
                .navigationTitle("Link \(d.short) to…")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { linking = nil } } }
            }
        }
    }
}

/// Devices heard from lately: quiet, hide, end and ban from here.
struct AdminDevicesView: View {
    @ObservedObject private var store = AdminStore.shared
    @State private var picked: AdminData.Device?
    @State private var banning: String?

    var body: some View {
        List {
            Picker("Days", selection: $store.days) {
                Text("Today").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)
            .onChange(of: store.days) { _, _ in Task { await store.refresh() } }
            ForEach(store.data?.devices ?? []) { d in
                Button { picked = d } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text([d.rider ?? d.claim.map { "asks: \($0)" } ?? "unlinked", d.model].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.primary)
                            Text([d.short, AdminTime.show(iso: d.seen ?? d.last).map { "seen \($0)" }, d.ver.map { "app \($0)" }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let r = d.rider, store.data?.bans.contains(where: { $0.who == r }) == true { tag("BANNED", .red) }
                        if d.isQuiet { tag("QUIET", .indigo) }
                        if d.isHidden { tag("HIDDEN", .gray) }
                    }
                }
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Recent devices")
        .refreshable { await store.refresh() }
        .confirmationDialog(picked.map { [$0.rider ?? "unlinked", $0.model].compactMap { $0 }.joined(separator: " · ") } ?? "",
                            isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                            titleVisibility: .visible) {
            if let d = picked {
                Button(d.isQuiet ? "Notify as usual" : "Quiet (notifies only like a guest)") {
                    Task { await store.change(d.isQuiet ? "unquiet" : "quiet", target: d.device) }
                }
                Button(d.isHidden ? "Count again" : "Hide from counts") {
                    Task { await store.change(d.isHidden ? "unhide" : "hide", target: d.device) }
                }
                if let r = d.rider {
                    Button("End \(r)'s live sessions now") { Task { await store.change("end", ["who": r]) } }
                    Button("Ban \(r) from live sharing…", role: .destructive) { banning = r }
                }
            }
        }
        .confirmationDialog("No live sharing from \(banning ?? "") for…", isPresented: Binding(
            get: { banning != nil }, set: { if !$0 { banning = nil } }), titleVisibility: .visible) {
            if let who = banning { BanChoices(who: who) }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Who can't share live right now, and lifting it; also banning a guest by
/// the name the live map shows.
struct AdminBansView: View {
    @ObservedObject private var store = AdminStore.shared
    @State private var name = ""
    @State private var banning: String?

    var body: some View {
        List {
            Section {
                if store.data?.bans.isEmpty ?? true {
                    Text("Nobody is banned from live sharing.").foregroundStyle(.secondary)
                }
                ForEach(store.data?.bans ?? []) { b in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(b.who)
                            Text("until \(AdminTime.show(b.until))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Lift") { Task { await store.change("unban", ["who": b.who]) } }
                            .disabled(store.busy.contains(AdminStore.busyKey("unban")))
                    }
                }
            }
            Section {
                TextField("Rider, or a guest's name (flying-ray-417)", text: $name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Ban from live sharing…", role: .destructive) { banning = name.trimmingCharacters(in: .whitespaces).lowercased() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Text("Ends their open live sessions too. Their app keeps recording.")
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Bans")
        .refreshable { await store.refresh() }
        .confirmationDialog("No live sharing from \(banning ?? "") for…", isPresented: Binding(
            get: { banning != nil }, set: { if !$0 { banning = nil } }), titleVisibility: .visible) {
            if let who = banning { BanChoices(who: who) }
        }
    }
}

/// Who has these controls; any admin adds or removes others, not themselves.
struct AdminAdminsView: View {
    @ObservedObject private var store = AdminStore.shared
    @ObservedObject private var alerts = LiveAlerts.shared
    @EnvironmentObject var runs: Runs
    @State private var picking = false

    private var me: String? { runs.log.account?.status == "linked" ? runs.log.account?.name : nil }

    var body: some View {
        List {
            Section {
                ForEach(store.data?.admins ?? []) { a in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(a.rider)
                            if let by = a.added_by {
                                Text("added by \(by)" + (a.added_at.map { ", \(AdminTime.show($0))" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if a.rider != me {
                            Button("Remove", role: .destructive) {
                                Task { await store.change("admin-remove", ["rider": a.rider]) }
                            }
                        }
                    }
                }
            }
            Section {
                Button("Make a rider an admin") { picking = true }
            } footer: {
                Text("Any admin can add or remove other admins, but not themselves. Everything an admin does here is also posted in the admin room.")
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Admins")
        .refreshable { await store.refresh() }
        .onAppear { alerts.loadRiders() }
        .sheet(isPresented: $picking) {
            NavigationStack {
                let have = Set(store.data?.admins.map(\.rider) ?? [])
                List(alerts.riders.filter { !have.contains($0) }, id: \.self) { r in
                    Button(r) {
                        picking = false
                        Task { await store.change("admin-add", ["rider": r]) }
                    }
                }
                .navigationTitle("Make an admin")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = false } } }
            }
        }
    }
}

/// Every crew: make one, or open one to rename, fill, empty or delete it.
struct AdminCrewsView: View {
    @ObservedObject private var store = AdminStore.shared
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        List {
            Section {
                if store.data?.crews?.isEmpty ?? true {
                    Text("No crews yet.").foregroundStyle(.secondary)
                }
                ForEach(store.data?.crews ?? []) { c in
                    NavigationLink { AdminCrewView(id: c.id) } label: {
                        LabeledContent(c.name, value: c.riders.count == 1 ? "1 rider" : "\(c.riders.count) riders")
                    }
                }
            }
            Section {
                Button("New crew") { name = ""; naming = true }
                    .disabled(store.busy.contains(AdminStore.busyKey("crew-new")))
            } footer: {
                Text("A rider you add hears about everyone in the crew (going, start, end and messages) until they change it on the crew's page under Notifications.")
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Crews")
        .refreshable { await store.refresh() }
        .alert("New crew", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Make it") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { Task { await store.change("crew-new", ["name": n]) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// One crew: who is in it, adding and removing riders, renaming and deleting.
struct AdminCrewView: View {
    let id: String
    @ObservedObject private var store = AdminStore.shared
    @ObservedObject private var alerts = LiveAlerts.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""

    private var crew: AdminData.Crew? { store.data?.crews?.first { $0.id == id } }

    var body: some View {
        List {
            if let crew {
                Section("Riders") {
                    if crew.riders.isEmpty {
                        Text("Nobody in it yet.").foregroundStyle(.secondary)
                    }
                    ForEach(crew.riders, id: \.self) { r in
                        HStack {
                            Text(r)
                            Spacer()
                            if store.busy.contains(AdminStore.busyKey("crew-remove", r)) {
                                ProgressView()
                            } else {
                                Button("Remove", role: .destructive) {
                                    Task { await store.change("crew-remove", key: r, ["crew": id, "rider": r]) }
                                }
                            }
                        }
                    }
                    Button("Add a rider") { picking = true }
                }
                Section {
                    Button("Rename") { name = crew.name; renaming = true }
                    Button("Delete crew", role: .destructive) { deleting = true }
                }
            } else {
                Text("This crew isn't there any more.").foregroundStyle(.secondary)
            }
            if let p = store.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle(crew?.name ?? "Crew")
        .refreshable { await store.refresh() }
        .onAppear { alerts.loadRiders() }
        .alert("Rename crew", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { Task { await store.change("crew-rename", ["crew": id, "name": n]) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(crew?.name ?? "this crew")?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete crew", role: .destructive) {
                Task { if await store.change("crew-delete", ["crew": id]) { dismiss() } }
            }
        } message: {
            Text("Everyone in it stops hearing about each other through it. Their other crews don't change.")
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                let have = Set(crew?.riders ?? [])
                List(alerts.riders.filter { !have.contains($0) }, id: \.self) { r in
                    Button(r) {
                        picking = false
                        Task { await store.change("crew-add", key: r, ["crew": id, "rider": r]) }
                    }
                }
                .navigationTitle("Add to \(crew?.name ?? "crew")")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = false } } }
            }
        }
    }
}
