import Foundation

/// Private destination overrides (#136): someone watching a live run can say
/// where they think a rider is going, on their own phone. It changes only
/// what that person sees (the destination, distance to go and ETA); the
/// rider and everyone else keep the rider's own destination. An override
/// belongs to one session, so the rider's next run starts without it, and
/// it's dropped after `keep` either way.
///
/// The ETA comes from the trail the same way dwp-api's etaOver works it out
/// for the feed (api/src/Live/Feed.hs), rounded the same. Mirrors
/// web/lib/components/dest-override.js and apps/android/shared/.../feed/
/// DestinationOverride.kt; all three run testcases/destination-override.json.
public struct DestinationOverride: Codable, Sendable, Equatable {
    public var session: String
    public var to: Destination
    /// When it was picked (seconds since 1970).
    public var t: Double

    public init(session: String, to: Destination, t: Double) {
        self.session = session
        self.to = to
        self.t = t
    }
}

public enum DestinationOverrides {
    /// Seconds of track the closing speed comes from.
    public static let window: Double = 30
    /// Less track than this: distance only.
    public static let minSpan: Double = 15
    /// m/s: closing slower than this gets no minutes.
    public static let closing: Double = 0.3
    /// An override older than this is gone.
    public static let keep: Double = 24 * 3600

    static let key = "destinationOverrides"

    /// The feed's eta for a trail (oldest first) and a destination.
    public static func eta(_ points: [OutRider.Pt], to d: Destination) -> LiveFeed.Eta? {
        guard let last = points.last else { return nil }
        var i = points.count - 1
        while i > 0, points[i - 1].t >= last.t - window { i -= 1 }
        let first = points[i]
        let toGo = Geo.meters(last.lat, last.lon, d.lat, d.lon)
        let span = last.t - first.t
        guard span >= minSpan else { return LiveFeed.Eta(km: round(toGo / 1000, 2), kmh: nil, minutes: nil) }
        let v = (Geo.meters(first.lat, first.lon, d.lat, d.lon) - toGo) / span
        return LiveFeed.Eta(km: round(toGo / 1000, 2), kmh: round(v * 3.6, 1),
                            minutes: v > closing ? Int((toGo / v / 60).rounded()) : nil)
    }

    /// The override for this rider's session now, if any.
    public static func of(_ all: [String: DestinationOverride], rider: String, session: String,
                          now: Double) -> DestinationOverride? {
        guard let o = all[rider], o.session == session, now - o.t < keep else { return nil }
        return o
    }

    /// This phone's overrides, old ones dropped.
    public static func load(defaults: UserDefaults = .standard,
                            now: Double = Date().timeIntervalSince1970) -> [String: DestinationOverride] {
        let all = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: DestinationOverride].self, from: $0) } ?? [:]
        return all.filter { now - $0.value.t < keep }
    }

    /// Pick (or clear, nil) this phone's destination for a rider's session;
    /// returns the overrides now.
    @discardableResult
    public static func set(_ d: Destination?, rider: String, session: String,
                           defaults: UserDefaults = .standard,
                           now: Double = Date().timeIntervalSince1970) -> [String: DestinationOverride] {
        var all = load(defaults: defaults, now: now)
        all[rider] = d.map { DestinationOverride(session: session, to: $0, t: now) }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
        return all
    }

    /// A beach to pick, how far it is and whether it's the way they're going.
    public struct Choice: Sendable, Equatable, Identifiable {
        public var beach: Beach
        public var meters: Double
        public var ahead: Bool
        public var id: String { beach.name }
    }

    /// What the picker lists for a rider: beaches within `within` of where
    /// they are, those ahead (within 90° of their course over the last
    /// half minute) first, each part nearest first. Not moving: all by
    /// distance.
    public static func choices(_ t: LiveTrails.Trail, beaches: [Beach] = Beach.all,
                               within: Double = 30_000) -> [Choice] {
        choices(t.points, beaches: beaches, within: within)
    }

    /// The same from a rider's points (oldest first): the watch has only
    /// their last minute or so (OutRider.recent).
    public static func choices(_ points: [OutRider.Pt], beaches: [Beach] = Beach.all,
                               within: Double = 30_000) -> [Choice] {
        guard let b = points.last else { return [] }
        var course: Double?
        if let a = points.last(where: { b.t - $0.t >= 30 }) ?? points.first,
           Geo.meters(a.lat, a.lon, b.lat, b.lon) > 30 {
            course = Geo.bearing(a.lat, a.lon, b.lat, b.lon)
        }
        return beaches.compactMap { beach -> Choice? in
            let m = Geo.meters(b.lat, b.lon, beach.lat, beach.lon)
            guard m <= within else { return nil }
            let ahead = course.map {
                abs((Geo.bearing(b.lat, b.lon, beach.lat, beach.lon) - $0 + 540).truncatingRemainder(dividingBy: 360) - 180) <= 90
            } ?? true
            return Choice(beach: beach, meters: m, ahead: ahead)
        }.sorted { ($0.ahead ? 0 : 1, $0.meters) < ($1.ahead ? 0 : 1, $1.meters) }
    }

    static func round(_ x: Double, _ places: Double) -> Double {
        let m = pow(10, places)
        return (x * m).rounded() / m
    }
}

extension LiveTrails {
    /// Show this phone's overrides: a rider with one for their session gets
    /// it as `destination` and an ETA from their trail; the rest get their
    /// own back. Call after every `take` and when a pick changes.
    public mutating func applyPicks(_ overrides: [String: DestinationOverride],
                               now: Double = Date().timeIntervalSince1970) {
        for (rider, trail) in riders {
            var t = trail
            if let o = DestinationOverrides.of(overrides, rider: rider, session: t.session, now: now) {
                t.destination = o.to
                t.eta = t.finished ? nil : DestinationOverrides.eta(t.points, to: o.to)
                t.picked = true
            } else {
                t.destination = t.ridersDestination
                t.eta = t.ridersEta
                t.picked = nil
            }
            riders[rider] = t
        }
    }
}
