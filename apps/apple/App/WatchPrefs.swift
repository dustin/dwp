import DwpFeed
import Foundation

/// What the start screen and run pages need from the phone (gear, the run
/// screen setup), plus the picks last used at each spot. Kept on the watch,
/// so a run starts with no phone around.
@MainActor
final class WatchPrefs: ObservableObject {
    static let shared = WatchPrefs()
    private let d = UserDefaults.standard

    @Published private(set) var foils: [String]
    @Published private(set) var boards: [String]
    @Published private(set) var screen: RunScreen
    /// The quick messages the Messages page offers (edited on the phone).
    @Published private(set) var messages: [QuickMessage]
    /// Escorts trusted or not here, until the phone has them (TrustEdit).
    @Published private(set) var trustEdits: [TrustEdit]

    /// Escorts trusted by name: the phone's list with this watch's changes on top.
    var listed: [String] { Trust.apply(screen.trustedEscorts, trustEdits) }
    /// Escorts whose hints show (#164): those, and with trustCrews anyone in the rider's crews.
    var trusted: [String] {
        Trust.effective(listed, crewRiders: LiveAlerts.shared.crewRiders, crews: screen.trustCrews)
    }
    /// Trusted for being in one of the rider's crews, not by name.
    func byCrew(_ name: String) -> Bool {
        Trust.byCrew(listed, name, crewRiders: LiveAlerts.shared.crewRiders, crews: screen.trustCrews)
    }

    func trust(_ name: String, _ on: Bool) {
        trustEdits = Trust.adding(trustEdits, TrustEdit(name: name, on: on))
        saveTrust()
        Pairing.shared.tellPhone()
    }

    private func saveTrust() {
        if let data = try? JSONEncoder().encode(trustEdits) { d.set(data, forKey: "trust-edits") }
    }

    init() {
        foils = d.stringArray(forKey: "gear-foils") ?? []
        boards = d.stringArray(forKey: "gear-boards") ?? []
        screen = (d.data(forKey: "run-screen")).flatMap { try? JSONDecoder().decode(RunScreen.self, from: $0) }
            ?? .standard
        messages = d.data(forKey: "quick-messages").flatMap { try? JSONDecoder().decode([QuickMessage].self, from: $0) }
            ?? QuickMessage.starting
        trustEdits = d.data(forKey: "trust-edits").flatMap { try? JSONDecoder().decode([TrustEdit].self, from: $0) } ?? []
        // Until the phone sends a gear list: the foils and boards it sent before.
        if RunChoiceStore.shared.gear.isEmpty, !foils.isEmpty || !boards.isEmpty {
            RunChoiceStore.shared.setGear(GearList.from(gear: Gear(foils: foils, boards: boards)))
        }
    }

    /// The phone's application context.
    func take(_ ctx: [String: Any]) {
        if let f = ctx["foils"] as? [String], !f.isEmpty {
            foils = f
            d.set(f, forKey: "gear-foils")
        }
        if let b = ctx["boards"] as? [String], !b.isEmpty {
            boards = b
            d.set(b, forKey: "gear-boards")
        }
        // The start screen's lists (#100). A phone from before them sends
        // only foils and boards: those are SUP foil gear.
        if let data = ctx["activities"] as? Data, let a = try? JSONDecoder().decode([Activity].self, from: data) {
            RunChoiceStore.shared.setActivities(a)
        }
        if let data = ctx["gear"] as? Data, let g = try? JSONDecoder().decode(GearList.self, from: data) {
            RunChoiceStore.shared.setGear(g)
        } else if !foils.isEmpty || !boards.isEmpty {
            RunChoiceStore.shared.setGear(GearList.from(gear: Gear(foils: foils, boards: boards)))
        }
        if let data = ctx["screen"] as? Data, let s = try? JSONDecoder().decode(RunScreen.self, from: data) {
            screen = s
            d.set(data, forKey: "run-screen")
        }
        // The phone has taken the trust changes up to here: its list has them.
        if let seen = ctx["trustSeen"] as? Double, trustEdits.contains(where: { $0.seq <= seen }) {
            trustEdits.removeAll { $0.seq <= seen }
            saveTrust()
        }
        if let data = ctx["trips"] as? Data, let t = try? JSONDecoder().decode([String: Trip].self, from: data) {
            DestinationMemory.setHistory(t)
        }
        if let data = ctx["liveAlerts"] as? Data { LiveAlerts.shared.mirror(data) }
        if let colors = ctx["riderColors"] as? [String: String] { d.set(colors, forKey: RiderHue.key) }
        if let emoji = ctx["mapEmoji"] as? String { d.set(emoji.isEmpty ? nil : emoji, forKey: MapEmoji.key) }
        if let data = ctx["messages"] as? Data, let m = try? JSONDecoder().decode([QuickMessage].self, from: data) {
            messages = m
            d.set(data, forKey: "quick-messages")
        }
    }

    var live: Bool {
        get { d.object(forKey: "live") as? Bool ?? true }
        set {
            d.set(newValue, forKey: "live")
            objectWillChange.send()
        }
    }
}
