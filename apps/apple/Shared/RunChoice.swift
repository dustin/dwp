import DwpFeed
import HealthKit
import SwiftUI

// The start screen's activity and gear (dwp #100; mockup
// /mnt/project-files/activity-picker): one line for the activity with
// Downwind folded in ("SUP foil downwind ›"), one unlabelled line for the
// gear guess ("Orca 685 · Gator 95 ›", "Gear ›" when there's no guess).
// The same on the watch and the phone.

/// The activities, the rider's gear and what the start screen last used.
/// The phone fetches the lists (GearStore) and sends them to the watch;
/// both keep them, so a run starts with no network.
@MainActor
final class RunChoiceStore: ObservableObject {
    static let shared = RunChoiceStore()
    private let d = Walk.defaults

    @Published private(set) var activities: [Activity]
    @Published private(set) var gear: GearList
    /// The start screen's activity. A run starts as the rider's usual at
    /// the beach they're at (RunHabits); away from any, the last one used.
    @Published var choice: ActivityChoice {
        didSet { if let data = try? JSONEncoder().encode(choice) { d.set(data, forKey: "run-activity") } }
    }
    /// They changed the activity on this start screen: it's theirs, not the usual.
    @Published var picked = false

    /// A start screen opens.
    func opened(at start: String?) {
        picked = false
        at(start)
    }

    /// The beach they're at, once known or when it changes: its usual,
    /// unless they've picked.
    func at(_ start: String?) {
        guard !picked, let start, let c = RunHabits.get(start), c != choice else { return }
        choice = c
    }

    /// The run starts: a pick at a beach stands there where it has no clear usual.
    func starting(at start: String?) {
        if picked, let start { RunHabits.set(choice, for: start) }
    }

    init() {
        activities = d.data(forKey: "run-activities").flatMap { try? JSONDecoder().decode([Activity].self, from: $0) }
            ?? Activity.builtIn
        gear = d.data(forKey: "run-gear").flatMap { try? JSONDecoder().decode(GearList.self, from: $0) } ?? GearList()
        choice = d.data(forKey: "run-activity").flatMap { try? JSONDecoder().decode(ActivityChoice.self, from: $0) }
            ?? ActivityChoice()
    }

    var activity: Activity { Activity.find(choice.slug, in: activities) }

    func setActivities(_ list: [Activity]) {
        guard !list.isEmpty, list != activities else { return }
        activities = list
        if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: "run-activities") }
    }

    func setGear(_ list: GearList) {
        guard list != gear else { return }
        gear = list
        if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: "run-gear") }
    }

    /// The gear to start with at spot: what was used last for this activity
    /// there, else anywhere, else the latest ridden for it.
    func guess(spot: Spot?) -> [String: String] {
        GearPicks.guess(for: activity, spot: spot?.rawValue, gear: gear) { [d] key in
            d.string(forKey: key) ?? Self.legacy(key, spot: spot, d)
        }
    }

    /// Before activities: the watch kept a foil and board per spot
    /// ("foil-kihei", "other" for no spot) and the phone one of each
    /// ("run-foil"). Those were all SUP foil runs.
    private static func legacy(_ key: String, spot: Spot?, _ d: UserDefaults) -> String? {
        for kind in ["foil", "board"] {
            if key == GearMemory.key(Activity.defaultSlug, kind, spot?.rawValue) {
                return d.string(forKey: "\(kind)-\(spot?.rawValue ?? "other")")
            }
            if key == GearMemory.key(Activity.defaultSlug, kind, nil) {
                return d.string(forKey: "run-\(kind)").flatMap { GearPicks.isName($0) && !$0.hasPrefix("\u{0}") ? $0 : nil }
            }
        }
        return nil
    }

    /// Remember what a run started with. Unspecified and new names aren't:
    /// they're for this run.
    func used(_ picks: [String: String], spot: Spot?) {
        for (key, name) in GearMemory.saves(picks, activity: choice.slug, spot: spot?.rawValue) {
            d.set(name, forKey: key)
        }
    }
}

/// "SUP foil downwind ›": opens the activities, Downwind on top.
struct ActivityLine: View {
    @ObservedObject private var store = RunChoiceStore.shared

    var body: some View {
        NavigationLink {
            ActivityPickList()
        } label: {
            Text(store.choice.label(store.activities)).font(.headline).lineLimit(1)
        }
    }
}

struct ActivityPickList: View {
    @ObservedObject private var store = RunChoiceStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Toggle("Downwind", isOn: Binding(get: { store.choice.downwind }, set: {
                store.choice.downwind = $0
                store.picked = true
            }))
            Section {
                ForEach(store.activities) { a in
                    Button {
                        store.choice.slug = a.slug
                        store.picked = true
                        dismiss()
                    } label: {
                        HStack {
                            Text(a.name)
                            Spacer()
                            if a.slug == store.choice.slug { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle("Activity")
    }
}

/// The gear guess on one line, no label ("Gear" only with nothing to
/// show); opens a picker per gear kind the activity takes.
struct GearLine: View {
    let activity: Activity
    let gear: GearList
    @Binding var picks: [String: String]
    /// The phone can type a new name; the watch can't.
    var allowNew = false

    var body: some View {
        NavigationLink {
            GearPickList(activity: activity, gear: gear, picks: $picks, allowNew: allowNew)
        } label: {
            let s = GearPicks.summary(picks, for: activity)
            Text(s ?? "Gear").lineLimit(1).truncationMode(.tail).foregroundStyle(s == nil ? .secondary : .primary)
        }
    }
}

struct GearPickList: View {
    let activity: Activity
    let gear: GearList
    @Binding var picks: [String: String]
    var allowNew = false
    @State private var typed: [String: String] = [:]

    /// The picker's tag for a new one.
    private static let new = "\u{0}new"

    var body: some View {
        List {
            ForEach(activity.shownKinds, id: \.self) { kind in
                Picker(kind.capitalized, selection: selection(kind)) {
                    ForEach(options(kind), id: \.self) { Text($0).tag($0) }
                    if allowNew { Text("New \(kind)…").tag(Self.new) }
                    Text("Unspecified").tag(GearName.unspecified)
                }
                if allowNew, (picks[kind] ?? "").hasPrefix("new ") {
                    TextField("Full name", text: name(kind))
                }
            }
        }
        .navigationTitle("Gear")
    }

    /// Its kind's gear for the activity, plus the current pick if it's not
    /// among them (remembered gear since retired, say).
    private func options(_ kind: String) -> [String] {
        let names = gear.names(kind: kind, for: activity.slug)
        guard let p = picks[kind], GearPicks.isName(p), !p.hasPrefix("new "), !names.contains(p) else { return names }
        return [p] + names
    }

    private func selection(_ kind: String) -> Binding<String> {
        Binding {
            let p = picks[kind] ?? GearName.unspecified
            return p.hasPrefix("new ") ? Self.new : p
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
}

extension Activity {
    /// The Health workout for it.
    var workoutType: HKWorkoutActivityType {
        switch health {
        case "sail": .sailing
        case "surf": .surfingSports
        case "water": .waterSports
        default: .paddleSports
        }
    }
}
