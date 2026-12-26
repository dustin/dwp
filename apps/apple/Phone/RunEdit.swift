import Combine
import DwpFeed
import SwiftUI

// Edit run (the run page's Edit menu, and a done upload's Change activity):
// the activity, Downwind, and the gear of each kind the activity takes,
// offered as the gear's "for" says (gear.csv, !gearfor). Each change is an
// edit from what the run shows to what was picked, queued at once (dwp
// #175, Edits.swift) and shown on top of runs.csv for an hour, unless it
// comes to nothing (RunEdit in DwpFeed).
// Android: apps/android/phone/.../RunEdit.kt.

/// This phone's run changes, until runs.csv shows them.
@MainActor
final class RunEdits: ObservableObject {
    static let shared = RunEdits()
    private let key = "run-edits"
    @Published private(set) var pending: [RunEdit]
    private var watching: AnyCancellable?

    init() {
        pending = Walk.defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([RunEdit].self, from: $0) } ?? []
        // an edit that came to nothing stops showing as soon as the queue hears
        watching = EditQueue.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// run with this phone's changes on top (not those that came to nothing).
    func shown(_ run: RunSummary) -> RunSummary {
        let log = EditQueue.shared.log
        let live = RunEdit.live(pending, now: Date().timeIntervalSince1970, open: log.open).filter { !log.undone($0.id) }
        return RunEdit.apply(live, to: run)
    }

    /// Queue each change, from what run shows (the activity first, so the
    /// bot checks gear against it). Nothing waits on the network.
    func send(run: RunSummary, _ changes: [(kind: String, value: String)]) {
        var edits: [Edit] = []
        let now = Date().timeIntervalSince1970
        for c in changes {
            let e: Edit
            switch c.kind {
            case "activity":
                e = .activity(run: run.id, from: run.activity ?? Activity.defaultSlug, to: c.value)
            case "downwind":
                e = .downwind(run: run.id, from: run.downwind, to: c.value == "true")
            default:
                let to: String? = GearName.isUnspecified(c.value) ? nil
                    : c.value.hasPrefix("new ") ? String(c.value.dropFirst(4)).trimmingCharacters(in: .whitespaces) : c.value
                let from: EditValue? = RunEdit.published(c.kind) ? .name(RunEdit.current(run, kind: c.kind)) : nil
                e = .gear(run: run.id, kind: c.kind, from: from, to: to)
            }
            edits.append(e)
            pending.append(RunEdit(run: run.id, kind: c.kind, value: c.value, asked: now, id: e.id))
        }
        let log = EditQueue.shared.log, ids = Set(edits.map(\.id))
        pending = RunEdit.live(pending, now: now) { id in id.map(ids.contains) == true || log.open(id) }
        if let data = try? JSONEncoder().encode(pending) { Walk.defaults.set(data, forKey: key) }
        EditQueue.shared.add(edits)
    }
}

struct RunEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var choices = RunChoiceStore.shared
    @ObservedObject private var gearEdits = GearEdits.shared
    /// As shown (this phone's changes on top).
    let run: RunSummary
    /// false: only the activity and Downwind (an upload's equipment has its own editor).
    var withGear = true
    var onSent: () -> Void = {}

    @State private var slug = Activity.defaultSlug
    @State private var downwind = true
    /// kind -> pick: a name, "new <name>", GearName.unspecified, or "" (as it is).
    @State private var picks: [String: String] = [:]
    @State private var typed: [String: String] = [:]
    @State private var sending = false
    @State private var problem: String?

    private static let new = "\u{0}new"

    var body: some View { screenBody.screenName("edit-run") }

    @ViewBuilder private var screenBody: some View {
        let gear = gearEdits.shown(choices.gear)
        let activity = Activity.find(slug, in: choices.activities)
        NavigationStack {
            Form {
                Section {
                    Picker("Activity", selection: $slug) {
                        ForEach(activityList) { Text($0.name).tag($0.slug) }
                    }
                    Toggle("Downwind", isOn: $downwind)
                }
                if withGear {
                    Section("Equipment") {
                        ForEach(activity.shownKinds, id: \.self) { kind in
                            Picker(kind.capitalized, selection: selection(kind)) {
                                if !RunEdit.published(kind) { Text("As it is").tag("") }
                                ForEach(gear.options(kind: kind, for: slug, keeping: RunEdit.current(run, kind: kind),
                                                     fallback: ridden(kind)),
                                        id: \.self) { Text($0).tag($0) }
                                Text("New \(kind)…").tag(Self.new)
                                Text("None").tag(GearName.unspecified)
                            }
                            if (picks[kind] ?? "").hasPrefix("new ") {
                                TextField("Full name", text: name(kind))
                            }
                        }
                    }
                }
                Section {
                    Text(problem ?? "Shows here at once, and on downwind.pro in a minute or two. With no signal it goes when there is.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(withGear ? "Edit run" : "Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("Save", action: save).disabled(changes(activity).isEmpty || incomplete(activity))
                    }
                }
            }
        }
        .onAppear(perform: start)
    }

    /// The activities, with the run's own even if the list doesn't have it.
    private var activityList: [Activity] {
        let list = choices.activities
        return list.contains { $0.slug == slug } ? list : [Activity.find(slug, in: list)] + list
    }

    /// With no gear.csv list of kind on the phone: the names the rider's
    /// runs have, latest first, so the picker still offers them.
    private func ridden(_ kind: String) -> [String] {
        var seen = Set<String>()
        return RiderRuns.shared.runs.sorted { $0.start > $1.start }
            .compactMap { RunEdit.current($0, kind: kind) }
            .filter { GearPicks.isName($0) && seen.insert($0).inserted }
    }

    private func start() {
        slug = run.activity ?? Activity.defaultSlug
        downwind = run.downwind
        for kind in ["foil", "board", "tail"] {
            picks[kind] = RunEdit.current(run, kind: kind) ?? GearName.unspecified
        }
    }

    /// What's to send, the activity first so the bot checks gear against it.
    private func changes(_ activity: Activity) -> [(kind: String, value: String)] {
        var out: [(kind: String, value: String)] = []
        if slug != (run.activity ?? Activity.defaultSlug) { out.append(("activity", slug)) }
        if downwind != run.downwind { out.append(("downwind", downwind ? "true" : "false")) }
        guard withGear else { return out }
        for kind in activity.shownKinds {
            let p = (picks[kind] ?? "").trimmingCharacters(in: .whitespaces)
            if p.isEmpty { continue }
            let was = RunEdit.published(kind) ? (RunEdit.current(run, kind: kind) ?? GearName.unspecified) : nil
            if p != was { out.append((kind, p)) }
        }
        return out
    }

    /// A new one still without a name.
    private func incomplete(_ activity: Activity) -> Bool {
        withGear && activity.shownKinds.contains { (picks[$0] ?? "").trimmingCharacters(in: .whitespaces) == "new" }
    }

    private func selection(_ kind: String) -> Binding<String> {
        Binding {
            let p = picks[kind] ?? (RunEdit.published(kind) ? GearName.unspecified : "")
            return p.hasPrefix("new ") || p == "new" ? Self.new : p
        } set: { v in
            picks[kind] = v == Self.new ? "new " + (typed[kind] ?? "") : v
        }
    }

    private func name(_ kind: String) -> Binding<String> {
        Binding {
            typed[kind] ?? String((picks[kind] ?? "").dropFirst(4))
        } set: { v in
            typed[kind] = v
            picks[kind] = "new " + v
        }
    }

    private func save() {
        RunEdits.shared.send(run: run, changes(Activity.find(slug, in: choices.activities)))
        onSent()
        dismiss()
    }
}
