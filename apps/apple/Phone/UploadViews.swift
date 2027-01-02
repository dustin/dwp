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
        f.dateFormat = Units.current.datePattern
        return f.string(from: d)
    }

    static func facts(_ s: GPXSummary?) -> [String] {
        guard let s else { return [] }
        var out = [Units.current.distanceKm(s.meters / 1000, 1)]
        if let d = s.duration { out.append("\(Int((d / 60).rounded())) min") }
        return out
    }

    /// "F4 Hammerhead 585 · Kalama Gator" for a SUP foil downwind; anything
    /// else says what it was first, and leaves out a foil it doesn't take:
    /// "SUP · Naish Nalu 9 106L" (dwp #118).
    static func gear(_ u: Upload, activities: [Activity] = Activity.builtIn) -> String {
        let a = Activity.find(u.summary?.activity, in: activities)
        let choice = ActivityChoice(slug: a.slug, downwind: u.summary?.downwind ?? true)
        let label = a.slug == Activity.defaultSlug && choice.downwind ? [] : [choice.label(activities)]
        let foil = takesFoil(u, activities: activities) ? [GearName.shown(u.foil)] : []
        return (label + foil + [u.board].compactMap { $0 }.map { GearName.shown($0) }).joined(separator: " · ")
    }

    /// Whether the upload's activity rides a foil (yes when it doesn't say).
    static func takesFoil(_ u: Upload, activities: [Activity] = Activity.builtIn) -> Bool {
        takesFoil(u.summary, activities: activities)
    }
    /// Whether the run's activity rides a foil; a GPX that doesn't say
    /// (older apps, other apps) is taken to, as every run once was.
    static func takesFoil(_ s: GPXSummary?, activities: [Activity] = Activity.builtIn) -> Bool {
        s?.activity == nil || Activity.find(s?.activity, in: activities).kinds.contains("foil")
    }

    /// How a gear change stands, if there is one.
    static func gearState(_ u: Upload) -> String? {
        if u.gearBusy { return u.state == .done || u.state == .importing ? "⏳ Changing the run's equipment" : nil }
        if let why = u.gearError { return "❌ Couldn't change the equipment: \(why)" }
        return nil
    }

    /// How a failure stands: the server is trying it again, it has tried
    /// enough and a person has to look, or nothing will change it (dwp #84).
    /// @why@ is the bot's word on it, for the detail.
    static func failed(_ u: Upload, why: String? = nil) -> String {
        let end = why.map { ": " + $0 } ?? ""
        if u.retryAsked == true { return "⏳ Trying again" }
        if u.retryAt != nil { return "⏳ Will try again\(end)" }
        if u.stuck == true { return "❌ Needs a look\(end)" }
        return "❌ Failed\(end)"
    }

    @MainActor
    static func state(_ u: Upload) -> String {
        switch u.state {
        case .accepted:
            return Uploads.shared.waitingForName ? "⏳ Waiting for your name to be linked" : "⏳ Waiting to send"
        case .queued: return "⏳ Waiting to import"
        case .importing: return "⏳ Importing"
        case .done: return "✅ Imported"
        case .failed: return UploadText.failed(u)
        case .trial: return "🧪 Kept for comparison (trial, not imported)"
        case .held: return "⌚︎ Waiting for your watch's copy of this run"
        case .backup: return "📱 Kept on the phone: your watch's run went instead"
        }
    }
}

/// The foil and board pickers: the rider's gear, most recently used first,
/// then a new one (typed in) or Unspecified (the run goes in without one,
/// to be set later). With `keep`, a board row for leaving it as it is.
/// Without `showFoil` (an activity that rides no foil, like a SUP), only
/// the board. Only gear that's for the run's activity (gear.csv's "for",
/// !gearfor) is offered, with what's picked kept on top.
struct GearPickers: View {
    let gear: Gear
    /// The run's activity (the GPX's), nil when it doesn't say.
    let activity: String?
    @Binding var foil: String
    @Binding var board: String
    @Binding var newFoil: String
    @Binding var newBoard: String
    var keepBoard = false
    var showFoil = true

    /// The picker's tag for a new foil or board.
    static let new = "\u{0}new"

    var body: some View {
        if showFoil {
            Picker("Foil", selection: $foil) {
                ForEach(Self.names("foil", gear, activity, keeping: foil), id: \.self) { Text($0).tag($0) }
                Text("New foil…").tag(Self.new)
                Text("Unspecified").tag(GearName.unspecified)
            }
            if foil == Self.new {
                TextField("Full name, e.g. Axis Spitfire 1180", text: $newFoil)
            }
        }
        Picker("Board", selection: $board) {
            if keepBoard { Text("As it is").tag("") }
            ForEach(Self.names("board", gear, activity, keeping: board), id: \.self) { Text($0).tag($0) }
            Text("New board…").tag(Self.new)
            Text("Unspecified").tag(GearName.unspecified)
        }
        if board == Self.new {
            TextField("Full name", text: $newBoard)
        }
    }

    /// kind's names for activity: the rider's gear that's for it, else
    /// (no gear.csv yet) runs.csv's; keeping on top if it's a name.
    @MainActor
    static func names(_ kind: String, _ gear: Gear, _ activity: String?, keeping: String? = nil) -> [String] {
        RunChoiceStore.shared.gear.options(kind: kind, for: activity, keeping: keeping == new ? nil : keeping,
                                           fallback: kind == "foil" ? gear.foils : gear.boards)
    }

    /// The name to send for a picker's selection and what's typed: nil
    /// while a new one has no name yet (or, for "", nothing picked).
    static func picked(_ selection: String, typed: String) -> String? {
        if selection == new {
            let n = typed.trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? nil : "new \(n)"
        }
        return selection.isEmpty ? nil : selection
    }

    /// The selection and typed name that show a saved name.
    static func select(_ name: String, known: [String]) -> (selection: String, typed: String) {
        if GearName.isUnspecified(name) { return (GearName.unspecified, "") }
        if name.hasPrefix("new ") { return (new, String(name.dropFirst(4))) }
        return known.contains(name) ? (name, "") : (new, name)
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

    private static let new = GearPickers.new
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
                    Text(([file.name] + UploadText.facts(summary) + [rider].compactMap { $0 })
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
                    GearPickers(gear: gear, activity: summary?.activity, foil: $foil, board: $board,
                                newFoil: $newFoil, newBoard: $newBoard, showFoil: UploadText.takesFoil(summary))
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
        let activity = GPXSummary.read(file.data)?.activity
        if foil.isEmpty || (foil == Self.new && newFoil.isEmpty && preset == nil) {
            if let p = preset?.foil {
                let s = GearPickers.select(p, known: GearPickers.names("foil", gear, activity, keeping: p))
                foil = s.selection
                newFoil = s.typed
            } else {
                foil = GearPickers.names("foil", gear, activity).first ?? Self.new
            }
        }
        if board.isEmpty || (board == Self.new && newBoard.isEmpty && preset == nil) {
            if let p = preset?.board {
                let s = GearPickers.select(p, known: GearPickers.names("board", gear, activity, keeping: p))
                board = s.selection
                newBoard = s.typed
            } else {
                board = GearPickers.names("board", gear, activity).first ?? Self.new
            }
        }
    }

    /// Unspecified for an activity with no foil (a SUP): there's none to pick.
    private var pickedFoil: String? {
        UploadText.takesFoil(GPXSummary.read(file.data)) ? GearPickers.picked(foil, typed: newFoil) : GearName.unspecified
    }

    /// nil: the latest run's board (none known yet, nothing typed).
    private var pickedBoard: String? { GearPickers.picked(board, typed: newBoard) }

    private func upload() {
        guard let f = pickedFoil else { return }
        sent = uploads.accept(file.data, fileName: file.name, foil: f, board: pickedBoard)
    }
}

/// Change an upload's foil and board, whatever state it's in: before it's
/// sent, while it's importing, or once it's on the site (the run changes).
struct GearEditor: View {
    @EnvironmentObject var uploads: Uploads
    @ObservedObject private var gearStore = GearStore.shared
    let upload: Upload
    @State private var foil = ""
    @State private var board = ""
    @State private var newFoil = ""
    @State private var newBoard = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let gear = gearStore.gear ?? Gear()
        NavigationStack {
            Form {
                Section {
                    GearPickers(gear: gear, activity: upload.summary?.activity, foil: $foil, board: $board,
                                newFoil: $newFoil, newBoard: $newBoard,
                                keepBoard: upload.board == nil, showFoil: UploadText.takesFoil(upload))
                } footer: {
                    Text(upload.state == .done || upload.state == .importing
                         ? "The run on downwind.pro changes too."
                         : "The run goes in with this.")
                }
            }
            .navigationTitle("Equipment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let f = pickedFoil else { return }
                        uploads.setGear(upload.id, foil: f, board: GearPickers.picked(board, typed: newBoard))
                        dismiss()
                    }
                    .disabled(pickedFoil == nil
                              || (board == GearPickers.new && GearPickers.picked(board, typed: newBoard) == nil))
                }
            }
        }
        .onAppear {
            let activity = upload.summary?.activity
            let s = GearPickers.select(upload.foil, known: GearPickers.names("foil", gear, activity, keeping: upload.foil))
            foil = s.selection
            newFoil = s.typed
            if let b = upload.board {
                let s = GearPickers.select(b, known: GearPickers.names("board", gear, activity, keeping: b))
                board = s.selection
                newBoard = s.typed
            }
        }
    }
}

extension GearEditor {
    /// The foil to send: the picked one, or for an activity with no foil
    /// the upload's own (Unspecified when it has none), left as it is.
    var pickedFoil: String? {
        guard UploadText.takesFoil(upload) else {
            return upload.foil.isEmpty ? GearName.unspecified : upload.foil
        }
        return GearPickers.picked(foil, typed: newFoil)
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
    @State private var editGear = false
    @State private var editActivity: RunSummary?
    @ObservedObject private var runs = RiderRuns.shared
    @ObservedObject private var runEdits = RunEdits.shared
    /// Its stats worked out on this phone until downwind.pro has the run (dwp #176).
    @ObservedObject private var localRuns = LocalRuns.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View { screenBody.screenName("upload:\(id)") }

    @ViewBuilder private var screenBody: some View {
        detail
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
    }

    @ViewBuilder private var detail: some View {
        Group {
            if let u = uploads.log[id] {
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
                            Text(UploadText.failed(u, why: u.report?.why))
                        } else {
                            Text(UploadText.state(u))
                        }
                    }
                    // Its stats until downwind.pro has the run, with this phone's edits on top (dwp #176).
                    if let r = localRun(u) {
                        LocalStatsSection(run: r)
                    }
                    if u.state != .backup {
                        Section("Equipment") {
                            if UploadText.takesFoil(u) {
                                LabeledContent("Foil", value: GearName.shown(u.foil))
                            }
                            LabeledContent("Board", value: u.board.map { GearName.shown($0) }
                                           ?? (u.state == .done ? "As imported" : "Your latest run's"))
                            if let s = UploadText.gearState(u) { Text(s).font(.footnote) }
                            Button("Change equipment") { editGear = true }
                        }
                    }
                    // Its activity and Downwind: the run's once it's on downwind.pro, this
                    // phone's until then (an edit then waits on the server for the import).
                    if let run = (u.state == .done ? importedRun(u) : nil) ?? localRun(u) {
                        Section("Activity") {
                            LabeledContent("Activity", value: ActivityChoice(slug: run.activity ?? Activity.defaultSlug,
                                                                             downwind: run.downwind)
                                .label(RunChoiceStore.shared.activities))
                            Button("Change activity") { editActivity = run }
                        }
                    }
                    // #71: the rating sits by the equipment; went came from the run itself.
                    if let start = u.summary?.start, let went = Runs.shared.log.went(near: start) {
                        Section { RateRun(run: went.run) }
                    }
                    if u.state == .done, let url = u.report?.url.flatMap(URL.init(string:)) {
                        Section { Link("Open run on downwind.pro", destination: url) }
                    }
                    // The same upload, tried again: nothing is imported twice (dwp #84).
                    if u.state == .failed && u.retryAt == nil && u.retryAsked != true {
                        Section {
                            Button("Try again") { uploads.retry(u.id) }
                        }
                    }
                }
                .onAppear { localRuns.start() }
                .navigationTitle("Upload run")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $editGear) {
                    GearEditor(upload: u).environmentObject(uploads)
                }
                .sheet(item: $editActivity) { run in
                    RunEditSheet(run: run, withGear: false)
                }
            } else {
                Text("That upload is gone.")
            }
        }
    }
}

/// A run's stats from its GPX on this phone; wind, swell and tides come once it's on downwind.pro.
struct LocalStatsSection: View {
    let run: RunSummary

    var body: some View {
        Section {
            LabeledContent("Where", value: run.startBeach == run.endBeach ? run.startBeach : "\(run.startBeach) → \(run.endBeach)")
            LabeledContent("Distance", value: Units.current.distanceKm(run.distanceKm, 2))
            LabeledContent("Time", value: RunText.duration(run.durationSec))
            if let v = run.maxSpeedKmh { LabeledContent("Top speed", value: RunText.speed(v)) }
            if let v = run.bestKmKmh { LabeledContent("Best km", value: RunText.pace(kmh: v)) }
            if let v = run.courseSec { LabeledContent("Course", value: RunText.duration(v)) }
            if let v = run.distanceOnFoil { LabeledContent("On foil", value: Units.current.distanceKm(v / 1000, 2)) }
            if let v = run.paddleUps { LabeledContent("Paddle-ups", value: "\(v)") }
            if let v = run.avgFoilingHr { LabeledContent("Foiling HR", value: String(format: "%.0f bpm", v)) }
            if let v = run.maxDistanceFromLand { LabeledContent("From land", value: Units.current.distanceKm(v / 1000, 1)) }
        } header: {
            Text("Stats")
        } footer: {
            Text("Worked out on this phone. Wind, swell and tides come once it's on downwind.pro.")
        }
    }
}

extension UploadDetail {
    /// Its run as this phone worked it out, until downwind.pro has it.
    func localRun(_ u: Upload) -> RunSummary? {
        if u.state == .done, importedRun(u) != nil { return nil }
        return localRuns.runs[u.id].map { runEdits.shown($0) }
    }

    /// The run an imported upload made, from its report's link (run.html?id=…), as shown.
    func importedRun(_ u: Upload) -> RunSummary? {
        guard let url = u.report?.url, let id = URLComponents(string: url)?.queryItems?
            .first(where: { $0.name == "id" })?.value?.lowercased(),
              let r = runs.run(id) else { return nil }
        return runEdits.shown(r)
    }
}

/// A link's name with a line on what it opens.
struct StatLink: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// One upload in a list: when, gear and device, and how it went. A
/// destination link, not a value one: the Uploads list is itself pushed by a
/// destination link, and a value pushed onto the You page's path would land
/// beneath it (tap showed the list again, Back then showed the upload).
struct UploadRow: View {
    let u: Upload

    var body: some View {
        NavigationLink { UploadDetail(id: u.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(UploadText.when(u.summary?.start) ?? u.fileName).font(.headline)
                Text(([UploadText.gear(u)] + (u.fromWatch ? ["⌚︎"] : u.fromPhone ? ["📱"] : [])).joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(u.state == .done
                     // The route only: the bot's line ends with the time the title has.
                     ? (u.report?.text?.components(separatedBy: "\n").first?
                        .components(separatedBy: " · ").first ?? UploadText.state(u))
                     : UploadText.state(u))
                    .font(.footnote)
                if let g = UploadText.gearState(u) { Text(g).font(.footnote) }
            }
        }.opens("upload:\(u.id)")
    }
}

/// Every upload, newest first.
struct AllUploadsView: View {
    @EnvironmentObject var uploads: Uploads

    var body: some View { screenBody.screenName("uploads") }

    @ViewBuilder private var screenBody: some View {
        List {
            if uploads.log.uploads.isEmpty {
                Text("Record a run on the watch, or share a GPX file to Downwind Pro, to upload a run.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(uploads.log.uploads) { UploadRow(u: $0) }
        }
        .navigationTitle("Uploads")
    }
}

/// The phone's "You" page, the likely things high and the rarely used low:
/// the rider home (totals, calendar, distance, achievements, dwp #106), then
/// Equipment, Courses and Versus, Settings, Health, and Your data last (who
/// this device is, edits, uploads, your site, the export). Unlinked, Your
/// data comes first.
struct YouView: View {
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @ObservedObject private var gearStore = GearStore.shared
    @ObservedObject private var editQueue = EditQueue.shared
    @ObservedObject private var admin = AdminStore.shared
    /// An upload to open (a tapped notification); cleared once it's open.
    @Binding var start: String?
    let record: RecordButton
    @State private var path: [String] = []

    /// Who this device is, the edit log, uploads, the rider's site and the
    /// export: at the bottom once linked, first until then.
    @ViewBuilder private var yourData: some View {
        Section("Your data") {
            AccountView()
            if let rider = linkedRider {
                NameRow(rider: rider)
            }
            if !editQueue.log.rows.isEmpty {
                NavigationLink("Edits") { EditsView() }.opens("edits")
            }
            NavigationLink("Uploads") { AllUploadsView() }.opens("uploads")
            if let rider = linkedRider {
                if let site = URL(string: "https://\(rider).downwind.pro/") {
                    Link("\(rider).downwind.pro", destination: site)
                }
                NavigationLink("Link a browser") { LinkBrowserView(rider: rider) }.opens("link-browser")
                DataExportView()
            }
        }
    }

    /// You's Settings section, on its own so the page's List type-checks quickly.
    private var settings: some View {
        Section("Settings") {
            NavigationLink { UnitsView() } label: {
                StatLink(title: "Units", detail: UnitsView.summary(runs.units))
            }.opens("units")
            NavigationLink("Run screen") { RunScreenEditor() }.opens("run-screen")
            NavigationLink("Rider colors") { RiderColorsEditor() }.opens("rider-colors")
            NavigationLink("Map emoji") { MapEmojiEditor(rider: linkedRider) }.opens("map-emoji")
            NavigationLink("Messages") { QuickMessagesEditor() }.opens("messages")
            NavigationLink("Notifications") { NotificationsView() }.opens("notifications")
            MotionCaptureToggle()
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // Off silences Need help too, so an admin can't miss it.
                if runs.isAdmin && admin.pushOff {
                    Section {
                        NavigationLink { AdminView() } label: { PushOffBanner(since: admin.data?.push.since) }.opens("admin")
                    }
                }
                if linkedRider != nil {
                    RiderHomeSections()
                    Section("Your stats") {
                        NavigationLink { EquipmentView() } label: {
                            StatLink(title: "Equipment", detail: "Your foils and boards: stats, and add, rename or retire gear.")
                        }.opens("equipment")
                        NavigationLink { CoursesView() } label: {
                            StatLink(title: "Courses", detail: "Your times from start line to finish line, best and median.")
                        }.opens("courses")
                        NavigationLink { VersusView() } label: {
                            StatLink(title: "Versus", detail: "You against another rider, as on downwind.pro/versus.")
                        }.opens("versus")
                    }
                } else {
                    yourData
                }
                settings
                if runs.isAdmin {
                    Section("Admin") {
                        NavigationLink { AdminView() } label: {
                            StatLink(title: "Admin", detail: "Notifications for everyone, requests, quiet and bans, admins.")
                        }.opens("admin")
                    }
                }
                if linkedRider != nil {
                    HealthSections()
                    RecentlyDeletedSection()
                    yourData
                }
            }
            .navigationTitle("You")
            .screenName("you")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { record } }
            .navigationDestination(for: String.self) { UploadDetail(id: $0) }
        }
        .onChange(of: start) { _, s in show(s) }
        .task { if runs.isAdmin { await admin.refresh() } }
        .onAppear {
            show(start)
            uploads.kick()
            loadRider(linkedRider)
        }
        // Linking while this tab is open: load the rider's runs, summary and
        // gear now, or Equipment etc. stay empty until the Runs tab loads them.
        .onChange(of: linkedRider) { _, r in loadRider(r) }
    }

    private func loadRider(_ rider: String?) {
        guard let rider else { return }
        gearStore.load(rider: rider)
        RiderRuns.shared.load(rider: rider)
        EditQueue.shared.kick()
        EditQueue.shared.refresh()
    }

    private func show(_ id: String?) {
        guard let id else { return }
        path = [id]
        start = nil
    }

    private var linkedRider: String? {
        guard let a = runs.log.account, a.status == "linked" else { return nil }
        return a.name
    }
}

/// Test setting (dwp #235): the watch records its raw motion during runs,
/// and each run's capture lands in iCloud Drive/Downwind Pro/Runs/ next to
/// its GPX, and goes to the dwp database when dwp-api takes it (dwp #265).
struct MotionCaptureToggle: View {
    @AppStorage("motion-capture") private var on = false

    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Record watch motion")
                Text("Test: saves the watch's motion during runs to iCloud Drive, about 20 MB an hour, and sends it to downwind.pro when that's turned on for you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: on) { _, _ in Pairing.shared.sendToWatch() }
    }
}
