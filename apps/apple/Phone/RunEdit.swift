import DwpFeed
import SwiftUI

// Edit run (the run page's Edit menu, and a done upload's Change activity):
// the activity, Downwind, and the gear of each kind the activity takes,
// offered as the gear's "for" says (gear.csv, !gearfor). Each change is a
// POST /app/run-gear; the bot does it and republishes. Shown at once, kept
// on top of runs.csv for an hour (RunEdit in DwpFeed).
// Android: apps/android/phone/.../RunEdit.kt.

/// This phone's run changes, until runs.csv shows them.
@MainActor
final class RunEdits: ObservableObject {
    static let shared = RunEdits()
    private let key = "run-edits"
    @Published private(set) var pending: [RunEdit]

    init() {
        pending = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([RunEdit].self, from: $0) } ?? []
    }

    /// run with this phone's changes on top.
    func shown(_ run: RunSummary) -> RunSummary {
        RunEdit.apply(RunEdit.live(pending, now: Date().timeIntervalSince1970), to: run)
    }

    /// Send each change in order; false at the first not sent (no link, no
    /// network, or refused): the ones before it stand.
    func send(run: String, _ changes: [(kind: String, value: String)]) async -> Bool {
        struct Body: Encodable {
            var key: String
            var run: String
            var kind: String
            var name: String
        }
        for c in changes {
            let ok = await RunEditAPI.post("run-gear") { Body(key: $0, run: run, kind: c.kind, name: c.value) }
            guard ok else { return false }
            let now = Date().timeIntervalSince1970
            pending = RunEdit.live(pending + [RunEdit(run: run, kind: c.kind, value: c.value, asked: now)], now: now)
            if let data = try? JSONEncoder().encode(pending) { UserDefaults.standard.set(data, forKey: key) }
        }
        return true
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

    var body: some View {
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
                                ForEach(gear.options(kind: kind, for: slug, keeping: RunEdit.current(run, kind: kind)),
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
                    Text(problem ?? "Takes a minute or two to show on downwind.pro.")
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
        let list = changes(Activity.find(slug, in: choices.activities))
        sending = true
        problem = nil
        Task {
            let ok = await RunEdits.shared.send(run: run.id, list)
            sending = false
            if ok {
                onSent()
                dismiss()
            } else {
                problem = "Couldn't reach downwind.pro. Try again in a bit."
            }
        }
    }
}
