import DwpFeed
import SwiftUI

// Admin controls (api/src/API/Admin.hs): what the bot's room admins do with
// !push, !quiet, !hide, !refuse, !ban, !end and link requests, from a phone
// linked to an admin rider. Shown only when the state says `admin`.
//
// Never blocks (Dustin's rule for API calls): the last view is kept on disk
// and shown at once, the push switch flips before dwp-api answers (and flips
// back if it says no), and every change says it's sending until it's done.

/// What POST /app/admin answers.
struct AdminData: Codable, Equatable {
    struct Push: Codable, Equatable {
        var off: Bool
        var since: Double?
    }

    struct Device: Codable, Equatable, Identifiable {
        var device: String
        var rider: String?
        var claim: String?
        var claimed: String?
        var model: String?
        var os: String?
        var ver: String?
        var via: String?
        var kind: String?
        var seen: String?
        var last: String?
        var hidden: Int?
        var quiet: Int?
        var n: Int?
        var id: String { device }
        var short: String { String(device.prefix(8)) }
        var isQuiet: Bool { (quiet ?? 0) != 0 }
        var isHidden: Bool { (hidden ?? 0) != 0 }
        /// "iPhone17,1 · iOS 26.2 · app 1.0.58"
        var about: String {
            [model, os, ver.map { "app \($0)" }].compactMap { $0 }.joined(separator: " · ")
        }
    }

    struct Ban: Codable, Equatable, Identifiable {
        var who: String
        var until: Double
        var id: String { who }
    }

    struct Admin: Codable, Equatable, Identifiable {
        var rider: String
        var added_by: String?
        var added_at: Double?
        var id: String { rider }
    }

    /// A real crew and who is in it; each rider's own flags aren't here.
    struct Crew: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var riders: [String]
    }

    var push: Push
    var requests: [Device]
    var devices: [Device]
    var bans: [Ban]
    var admins: [Admin]
    /// Missing from a view kept by an older build.
    var crews: [Crew]?
}

@MainActor
final class AdminStore: ObservableObject {
    static let shared = AdminStore()

    /// The last view dwp-api sent, kept so the page has something at once.
    @Published private(set) var data: AdminData?
    /// The push switch as tapped, until dwp-api answers.
    @Published private(set) var pushTapped: Bool?
    /// Changes on their way: keys from [busyKey].
    @Published private(set) var busy = Set<String>()
    /// The last thing that went wrong, shown until the next change.
    @Published var problem: String?
    @Published var days = 7

    private let file: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = dir.appendingPathComponent("admin.json")
        data = try? JSONDecoder().decode(AdminData.self, from: Data(contentsOf: file))
    }

    var pushOff: Bool { pushTapped ?? data?.push.off ?? false }

    static func busyKey(_ op: String, _ target: String = "") -> String { op + ":" + target }

    func refresh() async {
        if let got = await post("admin", [:]) { take(got) }
    }

    /// One change (live/API.md POST /app/admin/change): true once done.
    /// [key] tells apart changes of one kind on different things (a crew's
    /// riders) without sending it, as [target] is sent.
    @discardableResult
    func change(_ op: String, target: String = "", key extra: String = "", _ fields: [String: Any] = [:]) async -> Bool {
        let key = Self.busyKey(op, target.isEmpty ? extra : target)
        guard !busy.contains(key) else { return false }
        busy.insert(key)
        problem = nil
        if op == "push", let off = fields["off"] as? Bool { pushTapped = off }
        defer {
            busy.remove(key)
            if op == "push" { pushTapped = nil }
        }
        var body = fields
        body["op"] = op
        if !target.isEmpty { body["target"] = target }
        guard let got = await post("admin/change", body) else { return false }
        take(got)
        return true
    }

    private func take(_ got: AdminData) {
        data = got
        try? JSONEncoder().encode(got).write(to: file, options: .atomic)
    }

    private struct Reply: Decodable {
        var state: State?
        struct State: Decodable { var admin: Bool? }
    }

    private struct Refusal: Decodable { var error: String }

    /// A signed POST; the view, or nil with [problem] saying why.
    private func post(_ path: String, _ fields: [String: Any]) async -> AdminData? {
        var all = fields
        all["days"] = days
        guard let id = Identity.load() else { problem = "This device has no key yet."; return nil }
        all["key"] = id.publicKey
        guard let body = try? JSONSerialization.data(withJSONObject: all),
              let sig = try? id.key.signature(for: body) else { problem = "Couldn't sign that."; return nil }
        var req = URLRequest(url: AppAPI.app(path))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (got, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else {
            problem = "Couldn't reach downwind.pro. Try again in a bit."
            return nil
        }
        switch status {
        case 200:
            if let admin = (try? JSONDecoder().decode(Reply.self, from: got))?.state?.admin {
                Runs.shared.heardAdmin(admin)
            }
            guard let d = try? JSONDecoder().decode(AdminData.self, from: got) else {
                problem = "downwind.pro answered with something this app doesn't understand."
                return nil
            }
            return d
        case 403:
            Runs.shared.heardAdmin(false)
            problem = "This device isn't an admin's any more."
        case 400:
            problem = (try? JSONDecoder().decode(Refusal.self, from: got))?.error ?? "downwind.pro said no."
        default:
            problem = "downwind.pro said \(status). Try again in a bit."
        }
        return nil
    }
}

/// Times as the admin views show them: 24-hour, the date only when it isn't today.
enum AdminTime {
    static func show(_ t: Double) -> String { show(Date(timeIntervalSince1970: t)) }

    static func show(iso: String?) -> String? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        return f.date(from: iso).map(show)
    }

    static func show(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}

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

/// How long a ban lasts: the bot's 30m, 2h, 1d, and a week.
struct BanChoices: View {
    let who: String

    var body: some View {
        ForEach([("30 minutes", 30), ("2 hours", 120), ("1 day", 1440), ("7 days", 10080)], id: \.1) { label, minutes in
            Button(label, role: .destructive) {
                Task { await AdminStore.shared.change("ban", ["who": who, "minutes": minutes]) }
            }
        }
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
                TextField("Rider, or a guest's name (flying-ray)", text: $name)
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
