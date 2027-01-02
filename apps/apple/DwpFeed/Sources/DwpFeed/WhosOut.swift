import Foundation

// Who's out: the riders live now (dwp-api GET /public/live, the follow page's
// data), how far and which way from here, and where along the coast
// ("passing Ka'a"), from the beaches in db/beaches.kml (apps/apple/beaches-json
// writes Resources/beaches.json). The watch app polls and draws it
// (App/WhosOut.swift); this part is the data and the geometry.

/// GET /public/live: {now, riders: [{rider, session, spot, started, last, ended,
/// points: [[t, lat, lon, spd, hr], ...], replay, message}]}. `replay` is
/// null for a real run, else {of, started}: a run played again
/// (dwp-live-replay), with the original's start. `message` is the rider's
/// latest quick message from the run, or null.
public struct LiveFeed: Codable, Sendable {
    public var now: Double
    public var riders: [Session]
    /// Escorts live now (#68, Escorts.swift); nil from an older dwp-api.
    public var escorts: [Escort]?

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
        /// "live", "ended" or "quiet" (no point for 15 min): finished runs
        /// stay listed for an hour (#59). nil from an older dwp-api.
        public var state: String?
        public var foil: String?
        public var board: String?
        /// Their map emoji (MapEmoji), shown inside their dot on the live map.
        public var emoji: String?
        public var destination: Destination?
        public var eta: Eta?
        /// Where they are against the route they picked, while live (#170).
        public var route: LiveRoute?

        public var finished: Bool { (state ?? (ended != nil ? "ended" : "live")) != "live" }
    }

    /// Straight-line km to the destination, how fast they've been closing
    /// on it (km/h, negative: moving away), minutes to go when they are (#62).
    public struct Eta: Codable, Sendable, Equatable {
        public var km: Double
        public var kmh: Double?
        public var minutes: Int?

        public init(km: Double, kmh: Double?, minutes: Int?) {
            self.km = km
            self.kmh = kmh
            self.minutes = minutes
        }

        /// "→ Kanahā · 3.2 km · 25 min", or "· not getting closer".
        public static func text(_ d: Destination?, _ e: Eta?) -> String? {
            guard let d else { return nil }
            var bits = ["→ \(d.name)"]
            if let e {
                bits.append(Units.current.distanceKm(e.km, 1))
                if let m = e.minutes {
                    bits.append(m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min")
                } else {
                    bits.append("not getting closer")
                }
            }
            return bits.joined(separator: " · ")
        }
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
    /// "live", "ended" or "quiet" (#59).
    public var state: String?
    public var foil: String?
    public var destination: Destination?
    public var eta: LiveFeed.Eta?

    /// Ended or gone quiet: shown where they finished for an hour.
    public var finished: Bool { (state ?? (ended != nil ? "ended" : "live")) != "live" }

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

    /// What this device shows as where they're going: its own guess for
    /// this session (#136), with an ETA from their recent points, else
    /// their own destination and the feed's ETA.
    public func shown(_ picks: [String: DestinationOverride], now: Double)
        -> (destination: Destination?, eta: LiveFeed.Eta?, picked: Bool) {
        guard let o = DestinationOverrides.of(picks, rider: rider, session: session, now: now) else {
            return (destination, eta, false)
        }
        return (o.to, finished ? nil : DestinationOverrides.eta(recent, to: o.to), true)
    }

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
    /// Escorts out (#68), each at its latest point.
    public var escorts: [OutEscort] = []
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
            r.state = s.state ?? (s.ended != nil ? "ended" : "live")
            r.foil = s.foil
            r.destination = s.destination
            r.eta = s.eta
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
        if let es = feed.escorts {
            escorts = es.compactMap { e in
                let pt = e.latest ?? escorts.first { $0.escort.session == e.session }?.at
                return pt.map { OutEscort(escort: e.trimmed, at: $0) }
            }
            after = max(after, escorts.map(\.at.t).max() ?? 0)
        }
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
    /// Their foil, when known (#60).
    public var foil: String?
    /// "→ Kanahā · 3.2 km · 25 min" with a destination (#62).
    public var heading: String?
    /// `heading` is this device's own guess (#136), not the rider's.
    public var picked: Bool = false
    /// The destination the rider set themselves (shown beside a guess).
    public var ridersDestination: Destination?

    public init(rider: String, session: String = "", meters: Double? = nil, bearing: Double? = nil,
                place: String = "", toward: String? = nil, speed: Double? = nil, hr: Int? = nil, age: Double = 0,
                ended: Bool = false, minutesOut: Int? = nil, replayOf: Double? = nil, message: LiveMessage? = nil,
                foil: String? = nil, heading: String? = nil, picked: Bool = false,
                ridersDestination: Destination? = nil) {
        self.rider = rider
        self.session = session
        self.meters = meters
        self.bearing = bearing
        self.place = place
        self.toward = toward
        self.speed = speed
        self.hr = hr
        self.age = age
        self.ended = ended
        self.minutesOut = minutesOut
        self.replayOf = replayOf
        self.message = message
        self.foil = foil
        self.heading = heading
        self.picked = picked
        self.ridersDestination = ridersDestination
    }

    public var needsHelp: Bool { message?.urgent == true }

    /// Unique even with a replay of the same rider beside the real run.
    public var id: String { "\(rider)/\(session)" }
}

extension OutBoard {
    /// Rows for the list: everyone but `me` (rider name), anyone asking for
    /// help first, live ones nearest first, then the ones that ended, then
    /// replays (nobody's out there). A rider this device has guessed a
    /// destination for (`picks`, #136) shows the guess and its ETA.
    public func rows(from here: (lat: Double, lon: Double)?, now: Double, me: String?,
                     beaches: [Beach] = Beach.all,
                     picks: [String: DestinationOverride] = [:]) -> [OutRow] {
        riders.filter { $0.rider != me }.compactMap { r -> OutRow? in
            guard let p = r.latest else { return nil }
            let shown = r.shown(picks, now: now)
            let moving = !r.finished && (r.speed ?? 0) >= 1
            let place = r.finished
                ? (here: Beach.finished(lat: p.lat, lon: p.lon, quiet: r.state == "quiet", beaches: beaches), toward: nil)
                : Beach.describe(lat: p.lat, lon: p.lon, course: moving ? r.course : nil, moving: moving,
                                 beaches: beaches)
            return OutRow(rider: r.rider, session: r.session,
                          meters: here.map { Geo.meters($0.lat, $0.lon, p.lat, p.lon) },
                          bearing: here.map { Geo.bearing($0.lat, $0.lon, p.lat, p.lon) },
                          place: place.here, toward: place.toward, speed: r.speed, hr: p.hr,
                          age: max(0, now - p.t), ended: r.finished,
                          minutesOut: r.started.map { Int((p.t - $0) / 60) }, replayOf: r.replayOf,
                          message: r.message, foil: r.foil,
                          heading: r.finished ? nil : LiveFeed.Eta.text(shown.destination, shown.eta),
                          picked: shown.picked, ridersDestination: r.destination)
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

    /// "passing Ka'a" (moving, within 250 m), "at Ka'a" (stopped there),
    /// else the distance and direction from the nearest beach, "1.2 km SW of
    /// Ka'a" (#61); and, when moving, the next beach ahead in the same
    /// region ("toward Kanaha").
    public static func describe(lat: Double, lon: Double, course: Double?, moving: Bool,
                                beaches: [Beach]) -> (here: String, toward: String?) {
        let dist = beaches.map { ($0, Geo.meters(lat, lon, $0.lat, $0.lon)) }
        guard let best = dist.min(by: { $0.1 < $1.1 }) else { return ("", nil) }
        let (near, d) = best
        let here: String
        if d < 250 { here = moving ? "passing \(near.name)" : "at \(near.name)" }
        else { here = offset(near, d, lat, lon) }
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

extension Beach {
    /// "1.2 km SW of Ka'a": how far, and which way from the beach.
    static func offset(_ b: Beach, _ d: Double, _ lat: Double, _ lon: Double) -> String {
        let (n, u) = Geo.distance(d)
        return "\(n) \(u) \(Geo.compass(Geo.bearing(b.lat, b.lon, lat, lon))) of \(b.name)"
    }

    /// Where a finished run ended (#59): "Landed at Kanaha" (ended within
    /// 500 m of a beach), "Ended 1.2 km N of Kanaha"; gone quiet: "Last seen
    /// at Ka'a" (within 250 m), "Last seen 2.3 km NE of Ka'a".
    public static func finished(lat: Double, lon: Double, quiet: Bool, beaches: [Beach]) -> String {
        guard let best = beaches.map({ ($0, Geo.meters(lat, lon, $0.lat, $0.lon)) }).min(by: { $0.1 < $1.1 }) else {
            return quiet ? "Last seen" : "Ended"
        }
        let (b, d) = best
        if quiet { return d < 250 ? "Last seen at \(b.name)" : "Last seen \(offset(b, d, lat, lon))" }
        return d < 500 ? "Landed at \(b.name)" : "Ended \(offset(b, d, lat, lon))"
    }

    /// Where a rider could be headed (#62): first the finish of any route
    /// that starts near `here` (#160: Pailolo from Kapalua to Kaunakakai,
    /// another island), then the beaches in the region of the one nearest
    /// `here`, nearest first; with no position, all by name.
    public static func destinations(near here: (lat: Double, lon: Double)?, beaches: [Beach] = Beach.all,
                                    routes: Routes? = Routes.last) -> [Beach] {
        guard let here else { return beaches.sorted { $0.name < $1.name } }
        let d = { (b: Beach) in Geo.meters(here.lat, here.lon, b.lat, b.lon) }
        guard let near = beaches.min(by: { d($0) < d($1) }) else { return [] }
        var finishes: [Beach] = []
        for r in routes?.routes ?? [] where RouteGuide.picksUp(r, lat: here.lat, lon: here.lon, course: nil) {
            if let b = beaches.min(by: { Geo.meters(r.finish.lat, r.finish.lon, $0.lat, $0.lon) < Geo.meters(r.finish.lat, r.finish.lon, $1.lat, $1.lon) }),
               Geo.meters(r.finish.lat, r.finish.lon, b.lat, b.lon) <= 2000, !finishes.contains(where: { $0.name == b.name }) {
                finishes.append(b)
            }
        }
        let names = Set(finishes.map(\.name))
        let own = beaches.filter { $0.region == near.region && !names.contains($0.name) }.sorted { d($0) < d($1) }
        let across = Set(crossings[near.region ?? ""] ?? [])
        let far = beaches.filter { across.contains($0.region ?? "") && !names.contains($0.name) }.sorted { d($0) < d($1) }
        return finishes + own + far
    }

    /// Regions a run commonly crosses a channel to (Dustin 2026-12-23: from
    /// West Maui to Kaunakakai, the Pailolo): their beaches are offered as
    /// destinations after the region's own.
    public static let crossings: [String: [String]] = ["West Maui": ["Molokai"]]

    /// Routes to offer as destinations (#160): those that start near `here`
    /// (as a run picks one up, by distance only); all of them with no position.
    public static func routeChoices(near here: (lat: Double, lon: Double)?, routes: Routes? = Routes.last) -> [Routes.Route] {
        let all = routes?.routes ?? []
        guard let here else { return all.sorted { $0.name < $1.name } }
        return all.filter { RouteGuide.picksUp($0, lat: here.lat, lon: here.lon, course: nil) }
    }

    /// The way a rider is going: from where they were a minute before the
    /// last fix to it, once they've moved 50 m.
    public static func course(_ fixes: [Fix]) -> Double? {
        guard let b = fixes.last, let a = fixes.last(where: { b.t - $0.t >= 60 }) ?? fixes.first,
              Geo.meters(a.lat, a.lon, b.lat, b.lon) >= 50 else { return nil }
        return Geo.bearing(a.lat, a.lon, b.lat, b.lon)
    }

    /// Which way is downwind: the way they're going, else away from the wind.
    public static func toward(course: Double?, windFrom: Int?) -> Double? {
        course ?? windFrom.map { Double(($0 + 180) % 360) }
    }

    /// The destination to pick first (#62): the nearest beach ahead going
    /// `toward` (within 50°, over 500 m off) in the region of the nearest.
    public static func downwind(near here: (lat: Double, lon: Double)?, toward: Double?,
                                beaches: [Beach] = Beach.all) -> Beach? {
        guard let here, let toward else { return nil }
        let d = { (b: Beach) in Geo.meters(here.lat, here.lon, b.lat, b.lon) }
        guard let near = beaches.min(by: { d($0) < d($1) }) else { return nil }
        return beaches.filter { b in
            guard b.region == near.region, d(b) > 500 else { return false }
            let off = abs((Geo.bearing(here.lat, here.lon, b.lat, b.lon) - toward + 540)
                .truncatingRemainder(dividingBy: 360) - 180)
            return off <= 50
        }.min { d($0) < d($1) }
    }
}

/// Where a rider last went from a beach: their newest run from there
/// (runs.csv, Gear.trips) or the newest pick in the app, whichever is newer.
public struct Trip: Codable, Sendable, Equatable {
    /// nil: they picked None.
    public var to: Destination?
    public var t: Double

    public init(to: Destination?, t: Double) {
        self.to = to
        self.t = t
    }
}

/// The destination for a run from each beach (#62): wherever they last
/// went from there, by their runs or what they picked in the app, the
/// newer. A run from there starts with it.
public enum DestinationMemory {
    static let key = "destinationPicks"
    static let historyKey = "destinationHistory"

    /// The beach a run starts from: the nearest to its first fix, within 2 km.
    public static func start(_ f: Fix?, beaches: [Beach] = Beach.all) -> String? {
        guard let f else { return nil }
        let d = { (b: Beach) in Geo.meters(f.lat, f.lon, b.lat, b.lon) }
        guard let b = beaches.min(by: { d($0) < d($1) }), d(b) <= 2000 else { return nil }
        return b.name
    }

    public static func get(_ start: String, defaults: UserDefaults = .standard) -> Destination? {
        let pick = all(key, defaults)[start], ran = all(historyKey, defaults)[start]
        return ((pick?.t ?? -1) >= (ran?.t ?? -1) ? pick : ran)?.to
    }

    /// A pick in the app (nil: None), as of now.
    public static func set(_ d: Destination?, for start: String, defaults: UserDefaults = .standard,
                           now: Double = Date().timeIntervalSince1970) {
        var m = all(key, defaults)
        m[start] = Trip(to: d, t: now)
        if let data = try? JSONEncoder().encode(m) { defaults.set(data, forKey: key) }
    }

    /// The rider's runs (Gear.trips), from runs.csv on the phone, sent on to the watch.
    public static func setHistory(_ trips: [String: Trip]?, defaults: UserDefaults = .standard) {
        guard let trips, let data = try? JSONEncoder().encode(trips) else { return }
        defaults.set(data, forKey: historyKey)
    }

    static func all(_ key: String, _ defaults: UserDefaults) -> [String: Trip] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Trip].self, from: $0) } ?? [:]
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
