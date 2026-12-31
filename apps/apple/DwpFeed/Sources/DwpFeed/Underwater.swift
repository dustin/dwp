import Foundation

/// Times under water during a run (dwp #237): from the watch's submerged
/// and surfaced events, with the deepest depth and the water temperature
/// heard in between. Each one goes in the run's events as "under".
public struct Underwater: Equatable {
    public struct Dive: Equatable {
        public var start: Double
        public var seconds: Double
        public var maxDepth: Double?
        public var waterC: Double?

        /// The event's detail, e.g. "4.2 s, max 1.3 m, water 24.8 °C".
        public var detail: String {
            var s = String(format: "%.1f s", seconds)
            if let d = maxDepth { s += String(format: ", max %.1f m", d) }
            if let c = waterC { s += String(format: ", water %.1f °C", c) }
            return s
        }
    }

    private var since: Double?
    private var deepest: Double?
    public private(set) var waterC: Double?
    public private(set) var count = 0

    public init() {}

    public var under: Bool { since != nil }

    public mutating func submerged(at t: Double) {
        guard since == nil else { return }
        since = t
        deepest = nil
    }

    public mutating func depth(_ m: Double) {
        guard since != nil, m.isFinite, m >= 0 else { return }
        deepest = max(deepest ?? 0, m)
    }

    public mutating func temperature(_ c: Double) {
        guard c.isFinite, c > -5, c < 45 else { return }
        waterC = c
    }

    /// Back at the surface: the time under, if it was under.
    public mutating func surfaced(at t: Double) -> Dive? {
        guard let s = since else { return nil }
        since = nil
        count += 1
        return Dive(start: s, seconds: max(0, t - s), maxDepth: deepest, waterC: waterC)
    }
}
