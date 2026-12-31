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

    init() {
        foils = d.stringArray(forKey: "gear-foils") ?? []
        boards = d.stringArray(forKey: "gear-boards") ?? []
        screen = (d.data(forKey: "run-screen")).flatMap { try? JSONDecoder().decode(RunScreen.self, from: $0) }
            ?? .standard
        messages = d.data(forKey: "quick-messages").flatMap { try? JSONDecoder().decode([QuickMessage].self, from: $0) }
            ?? QuickMessage.starting
        d.removeObject(forKey: "trust-edits")  // escorts aren't trusted any more: the crews decide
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
        if let data = ctx["trips"] as? Data, let t = try? JSONDecoder().decode([String: Trip].self, from: data) {
            DestinationMemory.setHistory(t)
        }
        if let data = ctx["habits"] as? Data,
           let h = try? JSONDecoder().decode([String: BeachHabit].self, from: data) {
            RunHabits.setHistory(h)
        }
        if let data = ctx["liveAlerts"] as? Data { LiveAlerts.shared.mirror(data) }
        if let colors = ctx["riderColors"] as? [String: String] { d.set(colors, forKey: RiderHue.key) }
        if let emoji = ctx["mapEmoji"] as? String { d.set(emoji.isEmpty ? nil : emoji, forKey: MapEmoji.key) }
        if let m = ctx["motionCapture"] as? Bool { d.set(m, forKey: MotionCapture.key) }
        if let data = ctx["messages"] as? Data, let m = try? JSONDecoder().decode([QuickMessage].self, from: data) {
            messages = m
            d.set(data, forKey: "quick-messages")
        }
    }
}
