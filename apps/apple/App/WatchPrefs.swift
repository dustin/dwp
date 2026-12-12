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
        if let data = ctx["screen"] as? Data, let s = try? JSONDecoder().decode(RunScreen.self, from: data) {
            screen = s
            d.set(data, forKey: "run-screen")
        }
        if let data = ctx["trips"] as? Data, let t = try? JSONDecoder().decode([String: Trip].self, from: data) {
            DestinationMemory.setHistory(t)
        }
        if let data = ctx["liveAlerts"] as? Data { LiveAlerts.shared.mirror(data) }
        if let colors = ctx["riderColors"] as? [String: String] { d.set(colors, forKey: RiderHue.key) }
        if let data = ctx["messages"] as? Data, let m = try? JSONDecoder().decode([QuickMessage].self, from: data) {
            messages = m
            d.set(data, forKey: "quick-messages")
        }
    }

    /// Last used at this spot, else the most recently used overall.
    func foil(at spot: Spot?) -> String? { d.string(forKey: "foil-\(spot?.rawValue ?? "other")") ?? foils.first }
    func board(at spot: Spot?) -> String? { d.string(forKey: "board-\(spot?.rawValue ?? "other")") ?? boards.first }

    var live: Bool {
        get { d.object(forKey: "live") as? Bool ?? true }
        set {
            d.set(newValue, forKey: "live")
            objectWillChange.send()
        }
    }

    /// Unspecified isn't remembered: it's for a one-off (new gear).
    func used(spot: Spot?, foil: String?, board: String?) {
        let key = spot?.rawValue ?? "other"
        if let foil, !GearName.isUnspecified(foil) { d.set(foil, forKey: "foil-\(key)") }
        if let board, !GearName.isUnspecified(board) { d.set(board, forKey: "board-\(key)") }
    }
}
