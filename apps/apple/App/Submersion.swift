import CoreMotion
import DwpFeed
import Foundation

/// Under water during a run (dwp #237): Apple Watch Ultra's submersion
/// events, depth (to 6 m, the shallow entitlement) and water temperature.
/// Each time under goes in the run's events as "under" (start, seconds,
/// deepest, water temperature), so crashes and hold-downs show up with
/// the run's diagnostics. Nothing on other watches.
@MainActor
final class Submersion: NSObject {
    static let shared = Submersion()

    private var manager: CMWaterSubmersionManager?
    private var dives = Underwater()

    /// From the run's start (or recovery) to Stop.
    func start() {
        guard manager == nil, CMWaterSubmersionManager.waterSubmersionAvailable else { return }
        dives = Underwater()
        let m = CMWaterSubmersionManager()
        m.delegate = self
        manager = m
    }

    /// Stopped: the events still to go in the run (Recorder.stop writes
    /// them, since the run no longer takes events by then).
    func stop() -> [(String, String)] {
        guard let m = manager else { return [] }
        m.delegate = nil
        manager = nil
        var out: [(String, String)] = []
        if let d = dives.surfaced(at: Date().timeIntervalSince1970) {
            out.append(("under", Self.detail(d) + ", still under at stop"))
        }
        if dives.count > 0 || dives.waterC != nil {
            out.append(("underwater", "\(dives.count) times"
                + (dives.waterC.map { String(format: ", water %.1f °C", $0) } ?? "")))
        }
        return out
    }

    private static func detail(_ d: Underwater.Dive) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: d.start)) + " " + d.detail
    }

    private func say(_ d: Underwater.Dive) {
        Recorder.shared.log("under", Self.detail(d))
    }

    fileprivate func event(_ e: CMWaterSubmersionEvent) {
        let t = e.date.timeIntervalSince1970
        switch e.state {
        case .submerged: dives.submerged(at: t)
        case .notSubmerged: if let d = dives.surfaced(at: t) { say(d) }
        default: break
        }
    }

    fileprivate func measured(_ m: CMWaterSubmersionMeasurement) {
        if let d = m.depth { dives.depth(d.converted(to: .meters).value) }
    }

    fileprivate func temperature(_ w: CMWaterTemperature) {
        dives.temperature(w.temperature.converted(to: .celsius).value)
    }

    fileprivate func failed(_ e: Error) {
        // Not entitled (the App ID lacks Shallow Depth and Pressure) or
        // not allowed: said once, then no more data comes.
        Recorder.shared.log("underwater-failed", e.localizedDescription)
    }
}

extension Submersion: CMWaterSubmersionManagerDelegate {
    nonisolated func manager(_ manager: CMWaterSubmersionManager, didUpdate event: CMWaterSubmersionEvent) {
        Task { @MainActor in self.event(event) }
    }

    nonisolated func manager(_ manager: CMWaterSubmersionManager, didUpdate measurement: CMWaterSubmersionMeasurement) {
        Task { @MainActor in self.measured(measurement) }
    }

    nonisolated func manager(_ manager: CMWaterSubmersionManager, didUpdate measurement: CMWaterTemperature) {
        Task { @MainActor in self.temperature(measurement) }
    }

    nonisolated func manager(_ manager: CMWaterSubmersionManager, errorOccurred error: Error) {
        Task { @MainActor in self.failed(error) }
    }
}
