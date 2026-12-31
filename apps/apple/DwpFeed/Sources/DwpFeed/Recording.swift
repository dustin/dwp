import Foundation

// Recording a run on the watch: the pieces that need no sensors, network or
// keys, so `swift test` covers them. The watch app (App/Recorder.swift) feeds
// fixes and heart rate in; everything else comes out of the journal.
//
// The journal is one file per run, JSON lines, append only:
//
//   {"k":"start","s":{session, started, spot, foil, board, live, app, activity, downwind, gear}}
//   {"k":"f","f":{t, lat, lon, acc, spd, crs, alt}}      a GPS fix
//   {"k":"h","h":{t, bpm}}                                 a heart rate sample
//   {"k":"spot","spot":"kihei"}                            the spot, once known
//   {"k":"dest","dest":{name, lat, lon}}                   where they're headed (no dest: none)
//   {"k":"ev","ev":{t, e, d}}                              something the recorder saw (RecorderEvent)
//   {"k":"pin","pin":{t}}                                  the rider marked this moment (Pin)
//   {"k":"end","t":1733170000.0}                           Stop (or auto stop)
//
// A crash can leave half a line at the end; reading skips any line it can't
// decode, and reopening starts a fresh line first.

/// One GPS fix. Times are epoch seconds.
public struct Fix: Codable, Sendable, Equatable {
    public var t: Double
    public var lat: Double
    public var lon: Double
    /// Horizontal accuracy in meters.
    public var acc: Double?
    /// Speed over ground in m/s (nil when the GPS had none).
    public var spd: Double?
    public var crs: Double?
    public var alt: Double?

    public init(t: Double, lat: Double, lon: Double, acc: Double? = nil, spd: Double? = nil,
                crs: Double? = nil, alt: Double? = nil) {
        self.t = t
        self.lat = lat
        self.lon = lon
        self.acc = acc
        self.spd = spd
        self.crs = crs
        self.alt = alt
    }

    /// Finite and on the globe: anything else never leaves the watch.
    public var valid: Bool {
        t.isFinite && lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180
            && !(lat == 0 && lon == 0)
    }
}

/// One heart rate sample.
public struct Beat: Codable, Sendable, Equatable {
    public var t: Double
    public var bpm: Double

    public init(t: Double, bpm: Double) {
        self.t = t
        self.bpm = bpm
    }
}

/// Something the recorder saw happen that could explain a gap in the
/// track: the app suspended or relaunched, the workout session changing
/// state, GPS errors and restarts. They go in the journal and the GPX, so
/// every gap in a run comes with its reason.
public struct RecorderEvent: Codable, Sendable, Equatable {
    public var t: Double
    /// What happened, a short fixed word: start, suspended, relaunched,
    /// orphan, app, session, session-failed, session-taken, session-restart, gps-restart,
    /// gps-error, gps, thermal, battery, water-lock, memory, terminate.
    public var e: String
    /// Detail in words, for a person reading it.
    public var d: String?

    public init(t: Double, e: String, d: String? = nil) {
        self.t = t
        self.e = e
        self.d = d
    }
}

/// A moment the rider marked as interesting (the Action button during a
/// run): only the time is kept, and the GPX places it on the track at the
/// fix nearest that time. Describing, moving or deleting it comes later,
/// on the run (dwp #192); Wear OS is #193.
///
/// A message from an escort or a crew-mate is pinned too, when the watch or phone
/// receives it (Dustin 2026-12-24), named for it ("✋ Ka'a boat: STOP").
public struct Pin: Codable, Sendable, Equatable {
    public var t: Double
    /// What it was, when not a press: an escort's message.
    public var name: String?

    public init(t: Double, name: String? = nil) {
        self.t = t
        self.name = name
    }
}

/// What's known at Start.
public struct RunHeader: Codable, Sendable, Equatable {
    /// A UUID: the live session and the upload id.
    public var session: String
    public var started: Double
    public var spot: Spot?
    public var foil: String?
    public var board: String?
    /// Followers can see it.
    public var live: Bool
    /// "watch/<version>", the upload's source.
    public var app: String
    /// The beach they mean to finish at (#62), changeable mid-run.
    public var destination: Destination?
    /// What the run is (dwp #100): an activity slug (nil: a SUP foil, as
    /// before there was a choice) and whether it's a downwinder (nil: yes).
    public var activity: String?
    public var downwind: Bool?
    /// Gear of kinds other than foil and board (kind -> name), e.g. a wing.
    public var gear: [String: String]?

    public init(session: String = UUID().uuidString, started: Double, spot: Spot?, foil: String?,
                board: String?, live: Bool, app: String) {
        self.session = session
        self.started = started
        self.spot = spot
        self.foil = foil
        self.board = board
        self.live = live
        self.app = app
    }
}

struct JournalLine: Codable {
    var k: String
    var s: RunHeader?
    var f: Fix?
    var h: Beat?
    var spot: Spot?
    var t: Double?
    var dest: Destination?
    var ev: RecorderEvent?
    var pin: Pin?
}

/// Where a rider means to finish (dwp #62): a beach, by name and center.
public struct Destination: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var lat: Double
    public var lon: Double
    /// A route picked with it (#160, Routes.Route.route): guidance follows
    /// it from the first fix. Nil: a beach only, no guidance.
    public var route: String?

    public init(name: String, lat: Double, lon: Double, route: String? = nil) {
        self.name = name
        self.lat = lat
        self.lon = lon
        self.route = route
    }

    public init(_ b: Beach) {
        self.init(name: b.name, lat: b.lat, lon: b.lon)
    }

    /// Heading to a route's finish, guided along it.
    public init(_ r: Routes.Route) {
        self.init(name: r.finish.name ?? r.name, lat: r.finish.lat, lon: r.finish.lon, route: r.route)
    }
}

/// A run as read back from its journal.
public struct RunRecord: Sendable {
    public var header: RunHeader
    public var fixes: [Fix] = []
    public var beats: [Beat] = []
    /// What the recorder saw along the way (RecorderEvent).
    public var events: [RecorderEvent] = []
    /// Moments the rider marked (Pin), in order.
    public var pins: [Pin] = []
    /// When Stop was pressed; nil if the run never ended (crash, dead battery).
    public var ended: Double?

    public init(header: RunHeader) {
        self.header = header
    }

    public var lastTime: Double { max(fixes.last?.t ?? header.started, beats.last?.t ?? header.started) }

    /// The journal's last sign of life: a fix, a beat or an event.
    public var lastAlive: Double { max(lastTime, events.last?.t ?? header.started) }

    /// Stretches with no GPS fix for longer than `over` seconds: (from, to).
    public func gaps(over: Double = 10) -> [(from: Double, to: Double)] {
        zip(fixes, fixes.dropFirst()).compactMap { a, b in b.t - a.t > over ? (a.t, b.t) : nil }
    }

    public static func read(_ data: Data) -> RunRecord? {
        var rec: RunRecord?
        let dec = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let l = try? dec.decode(JournalLine.self, from: Data(line)) else { continue }
            switch l.k {
            case "start": if let s = l.s, rec == nil { rec = RunRecord(header: s) }
            case "f": if let f = l.f { rec?.fixes.append(f) }
            case "h": if let h = l.h { rec?.beats.append(h) }
            case "spot": rec?.header.spot = l.spot
            case "dest": rec?.header.destination = l.dest
            case "ev": if let e = l.ev { rec?.events.append(e) }
            case "pin": if let p = l.pin { rec?.pins.append(p) }
            case "end": rec?.ended = l.t
            default: break
            }
        }
        return rec
    }

    /// The heart rate nearest `t`, within `within` seconds.
    public func bpm(at t: Double, within: Double = 10) -> Int? {
        Self.nearest(beats, t, within).map { Int($0.bpm.rounded()) }
    }

    static func nearest(_ beats: [Beat], _ t: Double, _ within: Double) -> Beat? {
        // Binary search for the first beat at or after t.
        var lo = 0, hi = beats.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if beats[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        var best: Beat?
        for i in [lo - 1, lo] where i >= 0 && i < beats.count {
            let d = abs(beats[i].t - t)
            if d <= within, best.map({ d < abs($0.t - t) }) ?? true { best = beats[i] }
        }
        return best
    }

    /// The run cut at the last movement (plus `grace` seconds), like the
    /// bot's trims: a watch left running on the beach adds nothing.
    public func trimmed(moving: Double = RunStats.moving, grace: Double = 30) -> RunRecord {
        var stats = RunStats(started: header.started)
        for f in fixes { stats.add(f) }
        guard let last = stats.lastMoved else { return self }
        let cut = last + grace
        var out = self
        out.fixes = fixes.filter { $0.t <= cut }
        out.beats = beats.filter { $0.t <= cut }
        if let e = ended { out.ended = min(e, cut) }
        return out
    }

    /// A GPX 1.1 track with heart rate on each point (Garmin's
    /// TrackPointExtension, which the import already reads).
    public func gpx() -> Data {
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Downwind Pro \(Self.escape(header.app))" \
        xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" \
        xmlns:dwp="https://downwind.pro/xmlschemas/recorder/v1">
        <metadata><time>\(Self.time(header.started))</time>\(extensionsXML())</metadata>
        \(pinsXML())<trk><name>\(Self.escape(name))</name><type>\(Self.escape(header.activity ?? "sup"))</type><trkseg>

        """
        s.reserveCapacity(fixes.count * 220)
        for f in fixes where f.valid {
            s += "<trkpt lat=\"\(Self.coord(f.lat))\" lon=\"\(Self.coord(f.lon))\">"
            if let alt = f.alt, alt.isFinite { s += "<ele>\(String(format: "%.1f", alt))</ele>" }
            s += "<time>\(Self.time(f.t))</time>"
            if let hr = bpm(at: f.t) {
                s += "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr)</gpxtpx:hr>"
                    + "</gpxtpx:TrackPointExtension></extensions>"
            }
            s += "</trkpt>\n"
        }
        s += "</trkseg></trk>\n</gpx>\n"
        return Data(s.utf8)
    }

    /// Each pin as a GPX waypoint (type "pin") at the valid fix nearest its
    /// time, so any GPX tool shows it; db/recorder.py pins() reads them
    /// into run_pins. A pin with no fix at all has nowhere to go.
    func pinsXML() -> String {
        let valid = fixes.filter(\.valid)
        var s = ""
        for p in pins {
            guard let f = valid.min(by: { abs($0.t - p.t) < abs($1.t - p.t) }) else { continue }
            s += "<wpt lat=\"\(Self.coord(f.lat))\" lon=\"\(Self.coord(f.lon))\"><time>\(Self.time(p.t))</time>"
                + "<name>\(Self.escape(p.name ?? "Marked " + Self.local(p.t, "HH:mm:ss")))</name><type>pin</type></wpt>\n"
        }
        return s
    }

    /// The metadata's extensions: what the run is (runXML) and what the
    /// recorder saw (recorderXML), or nothing when there's neither.
    func extensionsXML() -> String {
        let parts = runXML() + recorderXML()
        return parts.isEmpty ? "" : "\n<extensions>" + parts + "</extensions>\n"
    }

    /// What the run is (dwp #100), for the import (db/recorder.py run_info):
    /// the activity, whether it was a downwinder, and gear of kinds other
    /// than foil and board. Nothing for a run started before there was a
    /// choice.
    func runXML() -> String {
        guard header.activity != nil || header.downwind != nil || !(header.gear ?? [:]).isEmpty else { return "" }
        var s = "<dwp:run activity=\"\(Self.escape(header.activity ?? Activity.defaultSlug))\" "
            + "downwind=\"\(header.downwind ?? true)\">\n"
        for (kind, name) in (header.gear ?? [:]).sorted(by: { $0.key < $1.key })
        where !GearName.isUnspecified(name) && !name.isEmpty {
            s += "<dwp:gear kind=\"\(Self.escape(kind))\">\(Self.escape(GearName.shown(name)))</dwp:gear>\n"
        }
        return s + "</dwp:run>\n"
    }

    /// The recorder's events and the track's GPS gaps, in the metadata's
    /// extensions (the import reads only trkpts, so they ride along to the
    /// server's copy of the upload and the iCloud Drive file).
    func recorderXML() -> String {
        let gs = gaps()
        guard !events.isEmpty || !gs.isEmpty else { return "" }
        var s = "<dwp:recorder>\n"
        for e in events {
            s += "<dwp:event time=\"\(Self.time(e.t))\" kind=\"\(Self.escape(e.e))\">\(Self.escape(e.d ?? ""))</dwp:event>\n"
        }
        for g in gs {
            // Heart rate reaches the app only while it runs: beats in a gap
            // mean the app was alive and only GPS was missing.
            let n = beats.filter { $0.t > g.from && $0.t < g.to }.count
            s += "<dwp:gap from=\"\(Self.time(g.from))\" to=\"\(Self.time(g.to))\" "
                + "seconds=\"\(Int((g.to - g.from).rounded()))\" beats=\"\(n)\"/>\n"
        }
        return s + "</dwp:recorder>"
    }

    /// "2026-12-02 10:18 Kīhei", in Hawaii time.
    public var name: String {
        let when = Self.local(header.started, "yyyy-MM-dd HH:mm")
        return header.spot.map { "\(when) \($0.label)" } ?? when
    }

    /// For the iCloud Drive copy: "2026-12-02 1018 Kihei.gpx".
    public var fileName: String {
        let when = Self.local(header.started, "yyyy-MM-dd HHmm")
        let spot: String? = header.spot.map { $0 == .kihei ? "Kihei" : "Maliko" }
        return ([when] + [spot].compactMap { $0 }).joined(separator: " ") + ".gpx"
    }

    static func local(_ t: Double, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = FeedTime.hawaii
        f.dateFormat = format
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    /// Point times, written by hand: a DateFormatter per point made Stop
    /// take seconds on a 2 h run.
    static func time(_ t: Double) -> String {
        let ms = Int((t * 1000).rounded())
        var secs = ms / 1000
        let frac = ms % 1000
        let days = secs / 86_400
        secs %= 86_400
        // Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", y, m, d, secs / 3600, secs / 60 % 60,
                      secs % 60, frac)
    }

    static func coord(_ v: Double) -> String { String(format: "%.7f", v) }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// The run's journal file. Every write goes to the file at once; `sync`
/// forces it to storage every few seconds, so a crash or a dead battery
/// loses at most those seconds.
public final class Journal {
    public let url: URL
    private let handle: FileHandle
    private var lastSync = Date.distantPast
    private let enc = JSONEncoder()
    /// How often appends are forced to storage.
    public static let syncEvery: TimeInterval = 5

    private init(url: URL, handle: FileHandle) {
        self.url = url
        self.handle = handle
    }

    deinit { try? handle.close() }

    /// A new journal starting with `header`.
    public static func create(at url: URL, header: RunHeader) throws -> Journal {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let j = Journal(url: url, handle: try FileHandle(forWritingTo: url))
        try j.write(JournalLine(k: "start", s: header))
        j.sync(force: true)
        return j
    }

    /// Carry on writing an existing journal (crash recovery).
    public static func reopen(at url: URL) throws -> Journal {
        let h = try FileHandle(forUpdating: url)
        let end = try h.seekToEnd()
        if end > 0 {
            try h.seek(toOffset: end - 1)
            let last = try h.read(upToCount: 1)
            try h.seekToEnd()
            if last != Data([UInt8(ascii: "\n")]) {
                try h.write(contentsOf: Data([UInt8(ascii: "\n")])) // close off a torn line
            }
        }
        return Journal(url: url, handle: h)
    }

    public func append(_ f: Fix) throws { try write(JournalLine(k: "f", f: f)) }
    public func append(_ b: Beat) throws { try write(JournalLine(k: "h", h: b)) }
    public func spot(_ s: Spot) throws { try write(JournalLine(k: "spot", spot: s)) }
    public func destination(_ d: Destination?) throws { try write(JournalLine(k: "dest", dest: d)) }
    /// A pin goes to storage at once, like an event: it was pressed for.
    public func pin(_ p: Pin) throws {
        try write(JournalLine(k: "pin", pin: p))
        sync(force: true)
    }
    /// Events go to storage at once: the next thing may be the app dying.
    public func event(_ e: RecorderEvent) throws {
        try write(JournalLine(k: "ev", ev: e))
        sync(force: true)
    }

    public func end(at t: Double) throws {
        try write(JournalLine(k: "end", t: t))
        sync(force: true)
    }

    private func write(_ l: JournalLine) throws {
        var data = try enc.encode(l)
        data.append(UInt8(ascii: "\n"))
        try handle.write(contentsOf: data)
        sync()
    }

    public func sync(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastSync) >= Self.syncEvery else { return }
        try? handle.synchronize()
        lastSync = now
    }

    public func close() {
        sync(force: true)
        try? handle.close()
    }
}

// MARK: - Speed, distance and max speed while riding

/// A speed at a time.
public struct Sample: Codable, Sendable, Equatable {
    public var t: Double
    public var v: Double
}

/// Running numbers for the run screen, fed one fix at a time.
///
/// Glitches: a fix's speed counts only when its accuracy is within
/// `goodAccuracy` and the jump from the last good fix is possible (under
/// `fastest`), similar to the site's speed_exclusions. Speed is the average
/// over the last 3 s, so one bad fix can't make a top speed by itself.
public struct RunStats: Sendable {
    public static let goodAccuracy = 20.0
    public static let fastest = 25.0      // m/s, 90 km/h
    public static let moving = 1.0        // m/s
    public static let window = 3.0        // s, for speed
    public static let maxWindow = 300.0   // s, for the recent max

    public let started: Double
    public private(set) var meters = 0.0
    public private(set) var lastFix: Fix?
    /// Last time the 3 s speed was at least `moving`.
    public private(set) var lastMoved: Double?
    /// Best 3 s speed of the whole run.
    public private(set) var best: Double?
    private var lastGood: Fix?
    /// Fixes refused in a row as impossible jumps; enough of them and the
    /// new place is believed (the old fix was the glitch).
    private var jumps = 0
    private var recent: [Sample] = []
    private var speeds: [Sample] = []
    /// Time and paddle ups on foil (#102).
    public private(set) var foil = FoilIslands()

    public init(started: Double) {
        self.started = started
    }

    public mutating func add(_ f: Fix) {
        guard f.valid else { return }
        lastFix = f
        guard (f.acc ?? 0) <= Self.goodAccuracy else { return }
        var v = f.spd.flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
        if let g = lastGood {
            let dt = f.t - g.t
            guard dt > 0 else { return }
            let d = Self.meters(g, f)
            if d / dt > Self.fastest {         // a jump no rider makes
                jumps += 1
                guard jumps >= 5 else { return }
                v = nil
            } else {
                meters += d
                if v == nil { v = d / dt }
            }
        }
        jumps = 0
        lastGood = f
        guard let v, v <= Self.fastest else { return }
        foil.add(t: f.t, v: v, meters: meters)
        recent.append(Sample(t: f.t, v: v))
        recent.removeAll { $0.t <= f.t - Self.window }
        let avg = recent.map(\.v).reduce(0, +) / Double(recent.count)
        speeds.append(Sample(t: f.t, v: avg))
        speeds.removeAll { $0.t <= f.t - Self.maxWindow }
        best = max(best ?? avg, avg)
        if avg >= Self.moving { lastMoved = f.t }
    }

    /// The 3 s speed, if the last good fix is recent.
    public func speed(now: Double) -> Double? {
        guard let s = speeds.last, now - s.t <= 5 else { return nil }
        return s.v
    }

    /// The top 3 s speed in the last 5 minutes.
    public func max5(now: Double) -> Double? {
        speeds.filter { $0.t > now - Self.maxWindow }.map(\.v).max()
    }

    static func meters(_ a: Fix, _ b: Fix) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.lat * rad) * cos(b.lat * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// On foil as db/run-stats.sql (and the web's timeline.js) counts it: over
/// 11 km/h is up, slower spells under 15 s are bridged, and an island with
/// at least 30 s actually over 11 km/h is a paddle up. Counted as the fixes
/// come, so the run screen can show it (#102). Change all three together.
public struct FoilIslands: Sendable {
    public static let foiling = 11 / 3.6   // m/s
    public static let bridge = 15.0        // s
    public static let paddleUp = 30.0      // s over foiling speed

    private var doneMeters = 0.0
    private var doneUps = 0
    /// Where (time, run meters) the open island started and its last fast fix.
    private var start: (t: Double, m: Double)?
    private var last: (t: Double, m: Double)?
    private var fastSec = 0.0
    private var slowFrom: Double?
    private var slowTo: Double?
    private var lastWasFast = false

    public init() {}

    public mutating func add(t: Double, v: Double, meters: Double) {
        let fast = v > Self.foiling
        defer { lastWasFast = fast }
        guard fast else {
            if start != nil {
                if slowFrom == nil { slowFrom = t }
                slowTo = t
            }
            return
        }
        if let a = slowFrom, let b = slowTo, b - a >= Self.bridge { close() }
        if start == nil {
            start = (t, meters)
        } else if lastWasFast, let l = last {
            fastSec += max(0, t - l.t)
        }
        last = (t, meters)
        slowFrom = nil
        slowTo = nil
    }

    private mutating func close() {
        if let s = start, let l = last {
            doneMeters += l.m - s.m
            if fastSec >= Self.paddleUp { doneUps += 1 }
        }
        start = nil
        last = nil
        fastSec = 0
    }

    /// Meters on foil so far.
    public var meters: Double {
        guard let s = start, let l = last else { return doneMeters }
        return doneMeters + l.m - s.m
    }

    /// Paddle ups so far, the one under way once it's long enough.
    public var paddleUps: Int { doneUps + (start != nil && fastSec >= Self.paddleUp ? 1 : 0) }
}

// MARK: - Which spot

extension Spot {
    /// Where each spot's runs happen, roughly mid-run.
    static let centers: [Spot: (Double, Double)] = [
        .kihei: (20.75, -156.46),
        .maliko: (20.93, -156.33),
    ]

    /// The spot a run at this position is at, if it's near one (within 15 km).
    public static func near(lat: Double, lon: Double) -> Spot? {
        let here = Fix(t: 0, lat: lat, lon: lon)
        return allCases.map { s -> (Spot, Double) in
            let c = centers[s]!
            return (s, RunStats.meters(here, Fix(t: 0, lat: c.0, lon: c.1)))
        }.filter { $0.1 < 15_000 }.min { $0.1 < $1.1 }?.0
    }
}

// MARK: - Live batches (POST /app/live)

/// One point as dwp-api's /app/live takes it: whole seconds, speed in m/s.
public struct LivePoint: Codable, Sendable, Equatable {
    public var t: Int
    public var lat: Double
    public var lon: Double
    public var spd: Double?
    public var hr: Int?
}

/// Where the rider is against the route they picked (dwp #170), so the
/// live map and the rooms can say who's off course.
public struct LiveRoute: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var state: String
    public var side: String?
    public var edge_m: Double

    public init(id: String, name: String, state: String, side: String?, edge_m: Double) {
        self.id = id
        self.name = name
        self.state = state
        self.side = side
        self.edge_m = edge_m
    }

    /// The live map's flag for a rider off it: "Off course 230 m left · Pailolo Channel".
    public var offWords: String? {
        guard state == "off" else { return nil }
        let far = edge_m >= 1000 ? String(format: "%.1f km", edge_m / 1000) : "\(Int(edge_m.rounded())) m"
        return "Off course \(far)" + (side.map { " \($0)" } ?? "") + " · \(name)"
    }

    /// What a batch says of the route: nil leaves it out (no guidance yet,
    /// the server keeps what it had); .some(nil) is null (no route picked).
    public static func field(picked: String?, now: RouteNow?) -> LiveRoute?? {
        guard let id = picked else { return .some(nil) }
        guard let r = now, let g = r.guidance else { return nil }
        return .some(LiveRoute(id: id, name: r.name, state: g.state.rawValue,
                               side: g.state == .on ? nil : g.side.rawValue,
                               edge_m: (g.edgeMeters * 10).rounded() / 10))
    }
}

/// Still recording, with no new fix (GPS out): when, and the heart rate
/// then, so followers see the rider isn't gone (dwp-api keeps the run live).
public struct LiveAlive: Codable, Sendable, Equatable {
    public var t: Int
    public var hr: Int?

    public init(t: Int, hr: Int?) {
        self.t = t
        self.hr = hr
    }
}

public struct LiveBody: Codable, Sendable {
    public var key: String
    public var session: String
    public var spot: String?
    public var started: String
    public var points: [LivePoint]
    public var ended: Bool?
    /// Quick messages not yet acknowledged (nil: none, left out).
    public var messages: [LiveMessage]?
    /// The run's gear and destination (#60, #62): always sent, null when
    /// none, so a destination taken back clears on the server too.
    public var foil: String?
    public var board: String?
    public var destination: Destination?
    /// The rider's map emoji (MapEmoji): always sent, null when none.
    public var emoji: String?
    /// Asks for riders nearby in the reply (Nearby): the newest point time
    /// from earlier replies, 0 the first time. nil: left out, not asked.
    public var near: Double?
    /// No new points: still recording (nil: left out).
    public var alive: LiveAlive?
    /// Whether the run is a downwind (nil: left out, a downwind). Only
    /// downwinds get an automatic went.
    public var downwind: Bool?
    /// The run's activity slug (dwp #116): crews hear about the activities
    /// they picked (nil: left out, any).
    public var activity: String?
    /// Fills another device's session of the same run (the phone, its
    /// watch's: dwp #149); nil: left out, its own.
    public var filler: Bool?
    /// The picked route's guidance (LiveRoute.field): nil left out,
    /// .some(nil) null.
    public var route: LiveRoute??
    /// Escort messages acknowledged (#171), until the server has them (nil: left out).
    public var acks: [String]?
    /// Escort messages this device took to show (#171 receipts), until the server has them (nil: left out).
    public var got: [String]?
    /// Every pin of the run so far, sent again with each batch so the live
    /// map shows them (dwp #194); the server keeps no log of them (nil: none).
    public var pins: [Pin]?
    /// A test run (the simulator): its messages reach only the rider's own
    /// devices, and it stays off everyone else's maps (nil: a real run).
    public var test: Bool?

    enum CodingKeys: String, CodingKey { case key, session, spot, started, points, ended, messages, foil, board, destination, emoji, near, alive, downwind, activity, filler, route, acks, got, pins, test }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(session, forKey: .session)
        try c.encode(spot, forKey: .spot)
        try c.encode(started, forKey: .started)
        try c.encode(points, forKey: .points)
        try c.encodeIfPresent(ended, forKey: .ended)
        try c.encodeIfPresent(messages, forKey: .messages)
        try c.encode(foil, forKey: .foil)
        try c.encode(board, forKey: .board)
        try c.encode(destination, forKey: .destination)
        if filler != true { try c.encode(emoji, forKey: .emoji) }
        try c.encodeIfPresent(near, forKey: .near)
        try c.encodeIfPresent(alive, forKey: .alive)
        try c.encodeIfPresent(downwind, forKey: .downwind)
        try c.encodeIfPresent(activity, forKey: .activity)
        try c.encodeIfPresent(filler, forKey: .filler)
        if let r = route { try c.encode(r, forKey: .route) }
        try c.encodeIfPresent(acks, forKey: .acks)
        try c.encodeIfPresent(got, forKey: .got)
        try c.encodeIfPresent(pins, forKey: .pins)
        try c.encodeIfPresent(test, forKey: .test)
    }

    public init(key: String, session: String, spot: Spot?, started: Double, points: [LivePoint], ended: Bool,
                messages: [LiveMessage] = [], foil: String? = nil, board: String? = nil,
                destination: Destination? = nil, emoji: String? = nil, near: Double? = nil, alive: LiveAlive? = nil,
                downwind: Bool? = nil, activity: String? = nil, filler: Bool? = nil, route: LiveRoute?? = nil,
                acks: [String] = [], got: [String] = [], pins: [Pin] = []) {
        self.activity = activity
        self.emoji = emoji
        self.pins = pins.isEmpty ? nil : pins
        self.route = route
        self.acks = acks.isEmpty ? nil : acks
        self.got = got.isEmpty ? nil : got
        self.downwind = downwind
        self.filler = filler
        self.near = near
        self.alive = alive
        self.foil = foil
        self.board = board
        self.destination = destination
        self.key = key
        self.session = session
        self.spot = spot?.rawValue
        self.started = Live.iso(started)
        self.points = points
        self.ended = ended ? true : nil
        self.messages = messages.isEmpty ? nil : messages
    }
}

/// A quick message sent from a live run (api/src/API/Live.hs): in a batch,
/// and a rider's latest in GET /public/live. t is epoch seconds. Its look
/// (emoji, color, ack; unified messages, Dustin 2026-12-29) rides along;
/// none is a message from before messages had one.
public struct LiveMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var t: Double
    public var text: String
    public var urgent: Bool
    public var emoji: String?
    public var color: String?
    public var ack: Bool?

    public init(id: String = UUID().uuidString, t: Double, text: String, urgent: Bool,
                emoji: String? = nil, color: String? = nil, ack: Bool? = nil) {
        self.id = id
        self.t = t
        self.text = text
        self.urgent = urgent
        self.emoji = emoji
        self.color = color
        self.ack = ack
    }

    /// Its emoji, else the neutral 💬 (🆘 for a call for help).
    public var symbol: String { emoji ?? (urgent ? "🆘" : "💬") }
    /// Its color, else the neutral gray (red for a call for help).
    public var tint: HintColor { color.flatMap(HintColor.init(rawValue:)) ?? (urgent ? .red : .gray) }
}

/// One entry of the rider's list of quick messages (edited on the phone,
/// picked on the watch). Urgent ones need a hold, alert everyone with the
/// app and keep the rider red on the maps until their next message.
///
/// Since unified messages (Dustin 2026-12-29) each has an emoji and a color,
/// as an escort's messages do, and go to
/// the rider's crews. One saved before then has none and shows neutral (💬,
/// gray) until the rider picks; Need help is always 🆘 in red.
public struct QuickMessage: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var text: String
    public var urgent: Bool
    public var emoji: String?
    public var color: HintColor?
    public var ack: Bool?

    public init(id: String = UUID().uuidString, text: String, urgent: Bool = false,
                emoji: String? = nil, color: HintColor? = nil, ack: Bool? = nil) {
        self.id = id
        self.text = text
        self.urgent = urgent
        self.emoji = emoji
        self.color = color
        self.ack = ack
    }

    /// Its emoji: Need help's own, else what the rider picked, else the neutral 💬.
    public var symbol: String { urgent ? "🆘" : (emoji ?? "💬") }
    /// Its color: Need help's red, else what the rider picked, else the neutral gray.
    public var tint: HintColor { urgent ? .red : (color ?? .gray) }
    /// It asks crew-mates to acknowledge it: only Need help does (Dustin
    /// 2026-12-29: other riders needn't, and an escort sees it anyway). `ack`
    /// from an earlier build is passed over.
    public var needsAck: Bool { urgent }

    /// What goes in a batch, sent at t.
    public func live(t: Double) -> LiveMessage {
        LiveMessage(t: t, text: Self.clean(text), urgent: urgent, emoji: symbol, color: tint.rawValue, ack: needsAck ? true : nil)
    }

    /// dwp-api's limit on a message's text.
    public static let maxLength = 40

    /// The list a new install starts with.
    public static let starting: [QuickMessage] = [
        .init(id: "a-while", text: "Going to be a while", emoji: "⏳", color: .blue),
        .init(id: "ok", text: "I'm OK", emoji: "👍", color: .green),
        .init(id: "heading-in", text: "Heading in", emoji: "⬇️", color: .teal),
        .init(id: "pick-me-up", text: "Pick me up", emoji: "🚙", color: .yellow),
        .init(id: "help", text: "Need help", urgent: true),
    ]

    /// Text the server takes: trimmed, one line, at most maxLength.
    public static func clean(_ text: String) -> String {
        // The server counts code points, and makes control characters spaces.
        // Only those (Cc): CharacterSet.controlCharacters has format
        // characters too, such as the joiner inside 👨‍👩‍👧 (dwp #227).
        let scalars = text.unicodeScalars.filter {
            !($0.value < 0x20 || (0x7f..<0xa0).contains($0.value)) && !CharacterSet.newlines.contains($0)
        }
        let one = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return String(String.UnicodeScalarView(one.unicodeScalars.prefix(maxLength))).trimmingCharacters(in: .whitespaces)
    }
}

public enum Live {
    /// dwp-api's cap per batch.
    public static let maxPoints = 900

    /// The points after `after` (the server's `last`), oldest first, at most
    /// `limit`. One per second (the last fix in a second wins); invalid fixes
    /// are dropped, since one bad point fails the whole batch.
    public static func points(_ rec: RunRecord, after: Int, limit: Int = maxPoints) -> [LivePoint] {
        var out: [LivePoint] = []
        for f in rec.fixes where f.valid && Int(f.t) > after {
            let t = Int(f.t)
            let spd = f.spd.flatMap { $0 >= 0 && $0 <= 60 && $0.isFinite ? $0 : nil }
            let hr = rec.bpm(at: f.t, within: 15).flatMap { (20...250).contains($0) ? $0 : nil }
            let p = LivePoint(t: t, lat: f.lat, lon: f.lon, spd: spd.map { ($0 * 100).rounded() / 100 }, hr: hr)
            if out.last?.t == t { out[out.count - 1] = p } else { out.append(p) }
            if out.count > limit { out.removeLast(); break }
        }
        return out
    }

    /// ISO 8601 with the Hawaii offset, e.g. 2026-12-02T10:18:34-10:00.
    /// No fix for `after` seconds while still recording: what to tell
    /// followers instead (the heart rate of the last minute, if any).
    public static func alive(_ rec: RunRecord, now: Double, after: Double = 30) -> LiveAlive? {
        guard now - (rec.fixes.last?.t ?? rec.header.started) >= after else { return nil }
        let hr = rec.bpm(at: now, within: 60).flatMap { (20...250).contains($0) ? $0 : nil }
        return LiveAlive(t: Int(now), hr: hr)
    }

    public static func iso(_ t: Double) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = FeedTime.hawaii
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}
