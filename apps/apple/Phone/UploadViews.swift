import DwpFeed
import SwiftUI

/// A GPX file shared to the app, read in full the moment it arrives.
struct SharedFile: Identifiable {
    let id = UUID()
    let data: Data
    let name: String

    /// Read a file opened from the share sheet ("Open in Downwind Pro").
    static func read(_ url: URL) -> SharedFile? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        return SharedFile(data: data, name: url.lastPathComponent)
    }
}

enum UploadText {
    static func when(_ d: Date?) -> String? {
        guard let d else { return nil }
        let f = DateFormatter()
        f.timeZone = FeedTime.hawaii
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm"
        return f.string(from: d)
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = FeedTime.hawaii
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func facts(_ s: GPXSummary?) -> [String] {
        guard let s else { return [] }
        var out = [String(format: "%.1f km", s.meters / 1000)]
        if let d = s.duration { out.append("\(Int((d / 60).rounded())) min") }
        return out
    }

    static func gear(_ u: Upload) -> String {
        ([u.foil.replacingOccurrences(of: "new ", with: "")] + [u.board].compactMap { $0 }
            .map { $0.replacingOccurrences(of: "new ", with: "") }).joined(separator: " · ")
    }

    @MainActor
    static func state(_ u: Upload) -> String {
        switch u.state {
        case .accepted:
            return Uploads.shared.waitingForName ? "⏳ Waiting for your name to be linked" : "⏳ Waiting to send"
        case .queued: return "⏳ Waiting to import"
        case .importing: return "⏳ Importing"
        case .done: return "✅ Imported"
        case .failed: return "❌ Failed"
        case .trial: return "🧪 Kept for comparison (trial, not imported)"
        case .held: return "⌚︎ Waiting for your watch's copy of this run"
        case .backup: return "📱 Kept on the phone: your watch's run went instead"
        }
    }
}

/// Pick the foil and board for a shared GPX, then upload it. The lists are
/// the rider's gear, most recently used first, with that as the default.
struct UploadForm: View {
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @ObservedObject private var gearStore = GearStore.shared
    let file: SharedFile
    var preset: (foil: String, board: String?)?
    @Binding var sent: String?
    @Environment(\.dismiss) private var dismiss

    private static let new = "\u{0}new"
    @State private var foil = ""
    @State private var board = ""
    @State private var newFoil = ""
    @State private var newBoard = ""
    @State private var account = false

    private var rider: String? {
        guard let a = runs.log.account, a.status == "linked" else { return nil }
        return a.name
    }

    var body: some View {
        let summary = GPXSummary.read(file.data)
        let gear = gearStore.gear ?? Gear()
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(UploadText.when(summary?.start) ?? file.name).font(.title2.bold())
                    Text(([file.name] + UploadText.facts(summary) + [rider?.capitalized].compactMap { $0 })
                        .joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if summary == nil {
                Section { Text("That isn't a GPX track.") }
            } else if rider == nil {
                Section {
                    Text("Uploads need your name linked to a rider.")
                    Button("Your name") { account = true }
                }
            } else {
                Section {
                    Picker("Foil", selection: $foil) {
                        ForEach(gear.foils, id: \.self) { Text($0).tag($0) }
                        Text("New foil…").tag(Self.new)
                    }
                    if foil == Self.new {
                        TextField("Full name, e.g. Axis Spitfire 1180", text: $newFoil)
                    }
                    Picker("Board", selection: $board) {
                        ForEach(gear.boards, id: \.self) { Text($0).tag($0) }
                        Text("New board…").tag(Self.new)
                    }
                    if board == Self.new {
                        TextField("Full name", text: $newBoard)
                    }
                } header: {
                    Text("Equipment")
                } footer: {
                    if let latest = gear.latest { Text("Defaults are from your latest run (\(UploadText.day(latest))).") }
                }
                Section {
                    Button("Upload", action: upload)
                        .frame(maxWidth: .infinity)
                        .disabled(pickedFoil == nil)
                }
            }
        }
        .navigationTitle("Upload run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .onAppear {
            if let rider { gearStore.load(rider: rider) }
            pickDefaults(gear)
        }
        .onChange(of: gearStore.gear) { _, g in pickDefaults(g ?? Gear()) }
        .sheet(isPresented: $account) {
            AccountView().padding().environmentObject(runs).presentationDetents([.medium])
        }
    }

    /// The preset (a retry) or the latest run's gear, until something's picked.
    private func pickDefaults(_ gear: Gear) {
        if foil.isEmpty || (foil == Self.new && newFoil.isEmpty && preset == nil) {
            if let p = preset?.foil {
                if p.hasPrefix("new ") || !gear.foils.contains(p) {
                    foil = Self.new
                    newFoil = p.hasPrefix("new ") ? String(p.dropFirst(4)) : p
                } else {
                    foil = p
                }
            } else {
                foil = gear.foils.first ?? Self.new
            }
        }
        if board.isEmpty || (board == Self.new && newBoard.isEmpty && preset == nil) {
            if let p = preset?.board {
                if p.hasPrefix("new ") || !gear.boards.contains(p) {
                    board = Self.new
                    newBoard = p.hasPrefix("new ") ? String(p.dropFirst(4)) : p
                } else {
                    board = p
                }
            } else {
                board = gear.boards.first ?? Self.new
            }
        }
    }

    private var pickedFoil: String? {
        if foil == Self.new {
            let n = newFoil.trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? nil : "new \(n)"
        }
        return foil.isEmpty ? nil : foil
    }

    /// nil: the latest run's board (none known yet, nothing typed).
    private var pickedBoard: String? {
        if board == Self.new {
            let n = newBoard.trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? nil : "new \(n)"
        }
        return board.isEmpty ? nil : board
    }

    private func upload() {
        guard let f = pickedFoil else { return }
        sent = uploads.accept(file.data, fileName: file.name, foil: f, board: pickedBoard)
    }
}

/// A shared file: the form, then (once it's accepted) how the upload stands.
struct ShareSheet: View {
    let file: SharedFile
    @State private var sent: String?

    var body: some View {
        NavigationStack {
            if let sent {
                UploadDetail(id: sent)
            } else {
                UploadForm(file: file, sent: $sent)
            }
        }
    }
}

/// How one upload stands, and the bot's report once it's imported.
struct UploadDetail: View {
    @EnvironmentObject var uploads: Uploads
    let id: String
    @State private var retry: SharedFile?
    @State private var retried: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let retried {
                UploadDetail(id: retried)
            } else if let retry, let u = uploads.log[id] {
                UploadForm(file: retry, preset: (u.foil, u.board), sent: $retried)
            } else if let u = uploads.log[id] {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(UploadText.when(u.summary?.start) ?? u.fileName).font(.title2.bold())
                            Text(([UploadText.gear(u)] + (u.fromWatch ? ["Apple Watch"] : u.fromPhone ? ["Recorded on the phone"] : []))
                                .joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        if u.state == .done, let text = u.report?.text {
                            Text("✅ " + text)
                            if u.report?.published == false {
                                Text("Not published yet: \(u.report?.publishError ?? "publish failed")")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else if u.state == .failed {
                            Text("❌ " + (u.report?.why ?? "Failed"))
                        } else {
                            Text(UploadText.state(u))
                        }
                    }
                    if u.state == .done, let url = u.report?.url.flatMap(URL.init(string:)) {
                        Section { Link("Open run on downwind.pro", destination: url) }
                    }
                    if u.state == .failed, let data = uploads.gpx(u.id) {
                        Section {
                            Button("Try again") { retry = SharedFile(data: data, name: u.fileName) }
                        }
                    }
                }
                .navigationTitle("Upload run")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                Text("That upload is gone.")
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

/// The phone's "You" page: who this device is, then the last few uploads,
/// newest first, with what's waiting and how each went.
struct YouView: View {
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @ObservedObject private var gearStore = GearStore.shared
    let start: String?
    @State private var path: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section { AccountView() }
                Section {
                    NavigationLink("Run screen") { RunScreenEditor() }
                }
                Section("Notify me") { LiveAlertsView() }
                if let rider = linkedRider {
                    Section("Your runs") {
                        if let st = gearStore.gear?.stats {
                            Text(String(format: "%d runs · %.0f km · %.0f km on foil",
                                        st.all.runs, st.all.km, st.all.foilKm))
                            Text(String(format: "%d: %d runs · %.0f km · %.0f km on foil", st.year,
                                        st.thisYear.runs, st.thisYear.km, st.thisYear.foilKm))
                            if let latest = gearStore.gear?.latest {
                                Text("Latest run \(UploadText.day(latest))")
                            }
                        }
                        if let site = URL(string: "https://\(rider).downwind.pro/") {
                            Link("\(rider).downwind.pro", destination: site)
                        }
                    }
                    Section("Your data") { DataExportView() }
                }
                Section("Uploads") {
                    if uploads.log.uploads.isEmpty {
                        Text("Record a run on the watch, or share a GPX file to Downwind Pro, to upload a run.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(uploads.log.uploads) { u in
                        NavigationLink(value: u.id) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(UploadText.when(u.summary?.start) ?? u.fileName).font(.headline)
                                Text(([UploadText.gear(u)] + (u.fromWatch ? ["⌚︎"] : u.fromPhone ? ["📱"] : [])).joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Text(u.state == .done
                                     ? (u.report?.text?.components(separatedBy: "\n").first ?? UploadText.state(u))
                                     : UploadText.state(u))
                                    .font(.footnote)
                            }
                        }
                    }
                }
            }
            .navigationTitle("You")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(for: String.self) { UploadDetail(id: $0) }
        }
        .onAppear {
            if let start { path = [start] }
            uploads.kick()
            if let rider = linkedRider { gearStore.load(rider: rider) }
        }
    }

    private var linkedRider: String? {
        guard let a = runs.log.account, a.status == "linked" else { return nil }
        return a.name
    }
}
