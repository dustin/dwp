import Foundation

/// Arrival at the destination, worked out on the device (no signal needed)
/// the same way dwp-api's eta() does for followers (live/app_live.py):
/// straight-line distance to go, and how fast that shrank over the last
/// `window` seconds; no minutes unless they're closing faster than about
/// 1 km/h. Mirrors apps/android/shared/.../feed/Eta.kt.
public struct Eta: Sendable, Equatable {
    public var name: String
    public var meters: Double
    public var kmh: Double?
    public var minutes: Int?

    public init(name: String, meters: Double, kmh: Double?, minutes: Int?) {
        self.name = name
        self.meters = meters
        self.kmh = kmh
        self.minutes = minutes
    }

    public static let window: Double = 30

    public static func of(_ fixes: [Fix], dest: Destination?) -> Eta? {
        guard let dest, let last = fixes.last else { return nil }
        let toGo = Geo.meters(last.lat, last.lon, dest.lat, dest.lon)
        // The oldest fix in the window, from the end (a run has thousands).
        var i = fixes.count - 1
        while i > 0, fixes[i - 1].t >= last.t - window { i -= 1 }
        let first = fixes[i]
        let dt = last.t - first.t
        guard dt >= 15 else { return Eta(name: dest.name, meters: toGo, kmh: nil, minutes: nil) }
        let closing = (Geo.meters(first.lat, first.lon, dest.lat, dest.lon) - toGo) / dt
        let minutes = closing > 0.3 ? Int((toGo / closing / 60).rounded()) : nil
        return Eta(name: dest.name, meters: toGo, kmh: closing * 3.6, minutes: minutes)
    }
}
