import Foundation

/// A made-up escort for trying escort messages and places without a second
/// phone (Dustin 2026-12-25: a simulated run where you can pop in avoid and
/// seek messages). Debug builds' run screen has a Fake escort button: each
/// pick adds a hint placed from where the run is and the way it's going, and
/// Nearby feeds the escort straight into the rider's HintTracker, so the
/// takeover, the guidance page, cues and pins work as on the water. Nothing
/// goes to dwp-api. Mirrors apps/android shared feed/FakeEscort.kt.
public struct FakeEscort: Sendable {
    /// Its name, trusted for its hints whatever the rider trusts.
    public static let name = "fake-escort"
    public static let session = "fake-escort-session"

    public enum Pick: String, CaseIterable, Sendable, Identifiable {
        case hazardAhead, hazardLeft, hazardRight, goAhead, goRight, goLeft, boat, stop
        public var id: String { rawValue }

        /// What the panel's button says.
        public var words: String {
            switch self {
            case .hazardAhead: return "⚠️ Hazard 300 m ahead"
            case .hazardLeft: return "⚠️ Hazard 250 m ahead, a bit left"
            case .hazardRight: return "🦈 Shark 400 m ahead, a bit right"
            case .goAhead: return "📍 Go here, 800 m ahead"
            case .goRight: return "📍 Go here, 600 m to the right"
            case .goLeft: return "📍 Meet here, 500 m behind left"
            case .boat: return "🛥️ Come to the boat (acknowledge)"
            case .stop: return "✋ STOP (acknowledge)"
            }
        }
    }

    public private(set) var hints: [EscortHint] = []
    /// Where the boat sits: set by the first pick, 400 m behind and to the left.
    public private(set) var boat: (lat: Double, lon: Double)?

    public init() {}

    /// The ids of its hints, to keep out of what the run tells dwp-api.
    public var ids: [String] { hints.map(\.id) }

    /// Add a pick at t, placed from (lat, lon) going `course` (north when not moving).
    public mutating func add(_ p: Pick, t: Double, lat: Double, lon: Double, course: Double?) {
        let c = course ?? 0
        if boat == nil { boat = Self.moved(lat, lon, bearing: c + 225, meters: 400) }
        func at(_ off: Double, _ m: Double) -> (lat: Double, lon: Double) { Self.moved(lat, lon, bearing: c + off, meters: m) }
        let id = "fake-\(Int(t))-\(hints.count)"
        let h: EscortHint
        switch p {
        case .hazardAhead:
            h = EscortHint(id: id, t: t, kind: .hazard, text: "Hazard here", emoji: "⚠️", color: HintColor.orange.rawValue, at: at(0, 300), aim: .avoid)
        case .hazardLeft:
            h = EscortHint(id: id, t: t, kind: .hazard, text: "Hazard here", emoji: "⚠️", color: HintColor.orange.rawValue, at: at(-12, 250), aim: .avoid)
        case .hazardRight:
            h = EscortHint(id: id, t: t, text: "Shark", emoji: "🦈", color: HintColor.red.rawValue, at: at(10, 400), aim: .avoid)
        case .goAhead:
            h = EscortHint(id: id, t: t, kind: .here, text: "Head here", emoji: "📍", color: HintColor.blue.rawValue, at: at(0, 800), aim: .go)
        case .goRight:
            h = EscortHint(id: id, t: t, kind: .here, text: "Head here", emoji: "📍", color: HintColor.blue.rawValue, at: at(90, 600), aim: .go)
        case .goLeft:
            h = EscortHint(id: id, t: t, text: "Meet here", emoji: "📍", color: HintColor.teal.rawValue, at: at(225, 500), aim: .go)
        case .boat:
            h = EscortHint(id: id, t: t, kind: .boat, text: "Come to the boat", emoji: "🛥️", color: HintColor.blue.rawValue, ack: true, point: "escort")
        case .stop:
            h = EscortHint(id: id, t: t, text: "STOP", emoji: "✋", color: HintColor.red.rawValue, ack: true)
        }
        hints.append(h)
    }

    /// The escort as a reply would list it at t, with this rider (`me`), or nil before the first pick.
    public func escort(t: Double, me: String) -> LiveFeed.Escort? {
        guard let b = boat else { return nil }
        return LiveFeed.Escort(name: Self.name, session: Self.session, label: "Fake escort", picked: "🛥️", riders: [me],
                               last: t, points: [[t, b.lat, b.lon, 0]], hints: hints.filter { t - $0.t < HintTracker.shown })
    }

    /// (lat, lon) moved `meters` toward `bearing` (degrees true).
    public static func moved(_ lat: Double, _ lon: Double, bearing: Double, meters: Double) -> (lat: Double, lon: Double) {
        let r = 6_371_000.0, rad = Double.pi / 180
        let d = meters / r, b = bearing * rad, p1 = lat * rad, l1 = lon * rad
        let p2 = asin(sin(p1) * cos(d) + cos(p1) * sin(d) * cos(b))
        let l2 = l1 + atan2(sin(b) * sin(d) * cos(p1), cos(d) - sin(p1) * sin(p2))
        return (p2 / rad, l2 / rad)
    }
}
