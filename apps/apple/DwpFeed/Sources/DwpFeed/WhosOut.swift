import Foundation

// Who's out: the riders live now (dwp-api GET /v1/live, the follow page's
// data), how far and which way from here, and where along the coast
// ("passing Ka'a"), from the beaches in db/beaches.kml (apps/apple/beaches-json
// writes Resources/beaches.json). The watch app polls and draws it
// (App/WhosOut.swift); this part is the data and the geometry.

/// GET /v1/live: {now, riders: [{rider, session, spot, started, last, ended,
/// points: [[t, lat, lon, spd, hr], ...], replay, message}]}. `replay` is
/// null for a real run, else {of, started}: a run played again
/// (dwp-live-replay), with the original's start. `message` is the rider's
/// latest quick message from the run, or null.
public struct LiveFeed: Codable, Sendable {
    public var now: Double
    public var riders: [Session]

    public struct Session: Codable, Sendable {
        public var rider: String
        public var session: String
        public var spot: String?
        public var started: Double?
        public var last: Double?
        public var ended: Double?
        public var points: [[Double?]]
        public var replay: Replay?
        public var message: LiveMessage?
    }

    public struct Replay: Codable, Sendable, Equatable {
        public var of: String?
        public var started: Double?
    }
}

/// One rider's latest known point and a little before it (for direction).
public struct OutRider: Codable, Sendable, Identifiable, Equatable {
    public var rider: String
    public var session: String
    public var started: Double?
    public var ended: Double?
    /// A replay of a run that started then (nil: a real run).
    public var replayOf: Double?
    /// The last minute or so of points, oldest first: t, lat, lon, spd, hr.
    public var recent: [Pt]
    /// Their latest quick message from the run.
    public var message: LiveMessage?

    /// Rider and session: a rider can show twice (a replay beside a real
    /// run), and a list with two of one id is undefined in SwiftUI.
    public var id: String { "\(rider)/\(session)" }
    public var isReplay: Bool { replayOf != nil }

    public struct Pt: Codable, Sendable, Equatable {
        public var t: Double
        public var lat: Double
        public var lon: Double
        public var spd: Double?
        public var hr: Int?
    }

    public var latest: Pt? { recent.last }

    /// Course over ground (degrees) from the last ~10 s, if they've moved.
    public var course: Double? {
        guard let b = recent.last,
              let a = recent.last(where: { b.t - $0.t >= 8 }) ?? recent.first, a != b else { return nil }
        let d = Geo.meters(a.lat, a.lon, b.lat, b.lon)
        return d > 15 ? Geo.bearing(a.lat, a.lon, b.lat, b.lon) : nil
    }

    /// m/s: the GPS's, else from positions over the last ~3 s.
    public var speed: Double? {
        guard let b = recent.last else { return nil }
        if let s = b.spd { return s }
        guard let a = recent.last(where: { b.t - $0.t >= 3 }), b.t > a.t else { return nil }
        return Geo.meters(a.lat, a.lon, b.lat, b.lon) / (b.t - a.t)
    }
}

/// Everyone out, kept up to date from polls: the first poll asks for
/// everything (after=0), later ones only for points after the newest seen.
public struct OutBoard: Codable, Sendable {
    public var riders: [OutRider] = []
    /// The newest point seen: the next poll's `after`.
    public var after: Double = 0
    /// Server time of the last poll.
    public var asOf: Double?

    static let keep = 90.0  // seconds of points kept per rider

    public init() {}

    /// Merge a poll. Riders missing from it are no longer out.
    public mutating func take(_ feed: LiveFeed) {
        var next: [OutRider] = []
        for s in feed.riders {
            var r = riders.first { $0.rider == s.rider && $0.session == s.session }
                ?? OutRider(rider: s.rider, session: s.session, started: s.started, ended: s.ended, recent: [])
            r.ended = s.ended
            r.replayOf = s.replay.map { $0.started ?? 0 }
            r.started = s.started ?? r.started
            r.message = s.message
            for p in s.points where p.count >= 3 {
                guard let t = p[0], let lat = p[1], let lon = p[2], t > (r.recent.last?.t ?? 0) else { continue }
                r.recent.append(.init(t: t, lat: lat, lon: lon, spd: p.count > 3 ? p[3] : nil,
                                      hr: p.count > 4 ? p[4].map { Int($0) } : nil))
            }
            if let last = r.recent.last { r.recent.removeAll { last.t - $0.t > Self.keep } }
            if r.latest != nil { next.append(r) }
            after = max(after, r.latest?.t ?? 0)
        }
        riders = next
        asOf = feed.now
    }
}

/// A rider as the watch shows them from here.
public struct OutRow: Sendable, Identifiable, Equatable {
    public var rider: String
    public var session: String = ""
    public var meters: Double?
    /// From here to them, degrees from north.
    public var bearing: Double?
    public var place: String
    public var toward: String?
    public var speed: Double?
    public var hr: Int?
    public var age: Double
    public var ended: Bool
    public var minutesOut: Int?
    /// A replay of a run that started then (epoch seconds; 0 if unknown).
    public var replayOf: Double?
    /// Their latest quick message; an urgent one puts them first.
    public var message: LiveMessage?

    public var needsHelp: Bool { message?.urgent == true }

    /// Unique even with a replay of the same rider beside the real run.
    public var id: String { "\(rider)/\(session)" }
}

extension OutBoard {
    /// Rows for the list: everyone but `me` (rider name), anyone asking for
    /// help first, live ones nearest first, then the ones that ended, then
    /// replays (nobody's out there).
    public func rows(from here: (lat: Double, lon: Double)?, now: Double, me: String?,
                     beaches: [Beach] = Beach.all) -> [OutRow] {
        riders.filter { $0.rider != me }.compactMap { r -> OutRow? in
            guard let p = r.latest else { return nil }
            let moving = (r.speed ?? 0) >= 1
            let place = Beach.describe(lat: p.lat, lon: p.lon, course: moving ? r.course : nil, moving: moving,
                                       beaches: beaches)
            return OutRow(rider: r.rider, session: r.session,
                          meters: here.map { Geo.meters($0.lat, $0.lon, p.lat, p.lon) },
                          bearing: here.map { Geo.bearing($0.lat, $0.lon, p.lat, p.lon) },
                          place: place.here, toward: place.toward, speed: r.speed, hr: p.hr,
                          age: max(0, now - p.t), ended: r.ended != nil,
                          minutesOut: r.started.map { Int((p.t - $0) / 60) }, replayOf: r.replayOf,
                          message: r.message)
        }
        .sorted { a, b in
            if a.needsHelp != b.needsHelp { return a.needsHelp }
            if (a.replayOf != nil) != (b.replayOf != nil) { return a.replayOf == nil }
            if a.ended != b.ended { return !a.ended }
            return (a.meters ?? .infinity, a.rider) < (b.meters ?? .infinity, b.rider)
        }
    }
}

// MARK: - Beaches as place names

public struct Beach: Codable, Sendable, Equatable {
    public var name: String
    public var region: String?
    public var lat: Double
    public var lon: Double

    public init(name: String, region: String?, lat: Double, lon: Double) {
        self.name = name
        self.region = region
        self.lat = lat
        self.lon = lon
    }

    public static let all: [Beach] = {
        guard let url = Bundle.module.url(forResource: "beaches", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Beach].self, from: data)) ?? []
    }()

    /// "passing Ka'a" (moving, within 500 m), "at Ka'a" (stopped there),
    /// "off Ka'a" (within 5 km), else "12 km from Ka'a"; and, when moving,
    /// the next beach ahead in the same region ("toward Kanaha").
    public static func describe(lat: Double, lon: Double, course: Double?, moving: Bool,
                                beaches: [Beach]) -> (here: String, toward: String?) {
        let dist = beaches.map { ($0, Geo.meters(lat, lon, $0.lat, $0.lon)) }
        guard let best = dist.min(by: { $0.1 < $1.1 }) else { return ("", nil) }
        let (near, d) = best
        let here: String
        if d < 500 { here = moving ? "passing \(near.name)" : "at \(near.name)" }
        else if d < 5000 { here = "off \(near.name)" }
        else { here = "\(Int((d / 1000).rounded())) km from \(near.name)" }
        var toward: String?
        if let course {
            toward = dist.filter { b, m in
                guard b.region == near.region, b != near || d >= 500, m > 500 else { return false }
                let off = abs((Geo.bearing(lat, lon, b.lat, b.lon) - course + 540).truncatingRemainder(dividingBy: 360) - 180)
                return off <= 40
            }.min { $0.1 < $1.1 }?.0.name
        }
        return (here, toward)
    }
}

public enum Geo {
    public static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        RunStats.meters(Fix(t: 0, lat: lat1, lon: lon1), Fix(t: 0, lat: lat2, lon: lon2))
    }

    /// Initial bearing from 1 to 2, degrees from north, 0..<360.
    public static func bearing(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let y = sin((lon2 - lon1) * r) * cos(lat2 * r)
        let x = cos(lat1 * r) * sin(lat2 * r) - sin(lat1 * r) * cos(lat2 * r) * cos((lon2 - lon1) * r)
        return (atan2(y, x) / r + 360).truncatingRemainder(dividingBy: 360)
    }

    /// 1.8 km, or 640 m under a kilometer.
    /// "NNE" for 22.5°.
    public static func compass(_ deg: Double) -> String {
        let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        guard deg.isFinite else { return "" }
        let i = Int((deg / 22.5).rounded()) % 16
        return names[(i + 16) % 16]
    }

    public static func distance(_ m: Double) -> (String, String) {
        guard m.isFinite, m >= 0 else { return ("--", "") }
        return m < 1000 ? ("\(Int((m / 10).rounded()) * 10)", "m") : (String(format: m < 10_000 ? "%.1f" : "%.0f", m / 1000), "km")
    }
}
