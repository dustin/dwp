import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// GPX uploads from the phone app: a run file shared to the app, with the
// foil and board picked there, goes to dwp-api (live/app_uploads.py) and the
// Matrix bot imports it the way it imports a GPX sent to the room. This file
// is the part that needs no network or keys, so `swift test` covers it; the
// sending lives in the phone app (Phone/Uploads.swift).
//
// Each upload is a little state machine. Every step is saved before the next
// is tried, and each moves on by itself in the background:
//
//   accepted   saved on the phone (the file and the picks); not sent yet
//   queued     dwp-api has it, waiting for the bot
//   importing  the bot is on it
//   done       imported; the report is the bot's summary
//   failed     the report says why; "Try again" makes a new upload
//   trial      kept on the server for comparison, never imported: only in
//              logs from before trials went (2026-12); nothing makes one now
//   held       recorded on the phone while the watch recorded too: kept
//              until the watch's run arrives (it has heart rate), or sent
//              after `UploadLog.holdFor` if it never does
//   backup     recorded on the phone, the watch's run went instead: kept
//              on the phone and in iCloud Drive, never sent
//
// Runs recorded on the watch use the same machine, on the watch and (relayed
// over WatchConnectivity) on the phone, with the same id: dwp-api takes a
// resend of an id from any device of the same rider as the same upload.
//
// The foil and board can be changed at any time, whatever the state, and
// the last change wins (`UploadLog.setGear`). Before the upload is on the
// server the change only needs saving here; after, it goes to dwp-api too
// (POST /app/uploads/gear), which puts it on the run itself once the run is
// imported (`gearPending` until then).

/// Foil and board names as the apps send them: a known name, "new <name>"
/// for one never ridden before, or "unspecified" for none yet (the run is
/// imported without it, to be set later).
public enum GearName {
    public static let unspecified = "unspecified"

    public static func isUnspecified(_ name: String?) -> Bool {
        (name ?? "").trimmingCharacters(in: .whitespaces).lowercased() == unspecified
    }

    /// For people: "new X" is X, "unspecified" (or no board) "Unspecified".
    public static func shown(_ name: String?) -> String {
        guard let name, !isUnspecified(name) else { return "Unspecified" }
        return name.hasPrefix("new ") ? String(name.dropFirst(4)) : name
    }
}

public enum UploadState: String, Codable, Sendable {
    case accepted, queued, importing, done, failed, trial, held, backup

    /// Finished one way or the other: nothing more to send or ask.
    public var settled: Bool { self == .done || self == .failed || self == .trial || self == .backup }
}

/// What the bot said: a summary like its Matrix reply (`text`, the run's
/// page `url`), or why it failed (`why`).
public struct UploadReport: Codable, Sendable, Equatable {
    public var text: String?
    public var url: String?
    public var run: String?
    public var published: Bool?
    public var publishError: String?
    public var why: String?

    public init(text: String? = nil, url: String? = nil, why: String? = nil) {
        self.text = text
        self.url = url
        self.why = why
    }
}

public struct Upload: Codable, Sendable, Identifiable, Equatable {
    public var id: String          // a UUID: a resend finds the one already sent
    public var fileName: String
    public var foil: String        // a GearName: known, "new <name>" or "unspecified"
    public var board: String?      // nil: the latest run's (only before import)
    public var summary: GPXSummary?
    public var created: Date
    public var state: UploadState
    public var report: UploadReport?
    public var finished: Date?
    /// The notification about how it ended has gone out.
    public var told: Bool
    /// "watch/<version>" or "phone/<version>" for runs recorded by the app;
    /// nil for files.
    public var source: String?
    /// Kept for comparison on the server, never imported.
    public var trial: Bool?
    /// The foil or board was changed and the server hasn't heard yet.
    public var gearChanged: Bool?
    /// The server has the change; the run doesn't yet.
    public var gearPending: Bool?
    /// Why the server couldn't put the latest change on the run.
    public var gearError: String?
    /// When the server will try a failed import again (dwp #84).
    public var retryAt: String?
    /// The server has tried enough: the import failed on its side, and a
    /// person has to look (dwp #84).
    public var stuck: Bool?
    /// Which of the server's tries the state is about (dwp #84): 0, the
    /// server never took it.
    public var tries: Int?
    /// "Try again" was tapped and the server hasn't heard yet (dwp #84).
    public var retryAsked: Bool?

    /// A gear change still on its way to the run.
    public var gearBusy: Bool { gearChanged == true || gearPending == true }

    /// Finished: nothing more to send or ask. A failed one a try of which is
    /// coming isn't — the server may yet import it.
    public var settled: Bool { state.settled && !(state == .failed && retryAt != nil) && retryAsked != true }

    /// Recorded by the watch app (not a file shared to the phone).
    public var fromWatch: Bool { source?.hasPrefix("watch/") ?? false }
    /// Recorded by the phone app.
    public var fromPhone: Bool { source?.hasPrefix("phone/") ?? false }

    /// The two runs' times cross: the same run recorded twice.
    public func overlaps(_ o: Upload) -> Bool {
        guard let a = summary?.start, let b = summary?.end, let c = o.summary?.start, let d = o.summary?.end else {
            return false
        }
        return a < d && c < b
    }

    public init(id: String = UUID().uuidString, fileName: String, foil: String, board: String?,
                summary: GPXSummary?, created: Date = Date()) {
        self.id = id
        self.fileName = fileName
        self.foil = foil
        self.board = board
        self.summary = summary
        self.created = created
        self.state = .accepted
        self.told = false
    }

    /// A run recorded by the app (watch or phone).
    public init(watchRun id: String, fileName: String, foil: String, board: String?, summary: GPXSummary?,
                source: String, trial: Bool, created: Date = Date()) {
        self.init(id: id, fileName: fileName, foil: foil, board: board, summary: summary, created: created)
        self.source = source
        self.trial = trial
    }
}

/// The server's word on an upload (`upload` in dwp-api's reply to it, and
/// each of `state.uploads` in every /app reply).
public struct UploadStatus: Codable, Sendable {
    public var id: String
    public var state: UploadState
    public var report: UploadReport?
    public var foil: String?
    public var board: String?
    public var gearPending: Bool?
    public var gearError: String?
    /// When the server will try a failed import again, if it will (dwp #84).
    public var retryAt: String?
    /// The server has tried enough and a person has to look (dwp #84).
    public var stuck: Bool?
    /// Which try this is about: a newer one than the device last heard of
    /// is a try again, an older one a late word to ignore (dwp #84).
    public var tries: Int?

    public init(id: String, state: UploadState, report: UploadReport? = nil, foil: String? = nil,
                board: String? = nil, gearPending: Bool? = nil, gearError: String? = nil,
                retryAt: String? = nil, stuck: Bool? = nil, tries: Int? = nil) {
        self.id = id
        self.state = state
        self.report = report
        self.foil = foil
        self.board = board
        self.gearPending = gearPending
        self.gearError = gearError
        self.retryAt = retryAt
        self.stuck = stuck
        self.tries = tries
    }
}

/// All of this device's uploads, newest first, saved as one file.
public struct UploadLog: Codable, Sendable {
    public var uploads: [Upload] = []
    /// The app version that last sent again what the server never took
    /// (`revive`).
    public var revivedFor: String?

    /// How many settled uploads are kept, so their reports can be read.
    public static let keep = 10

    public init() {}

    public mutating func accept(_ u: Upload) {
        guard self[u.id] == nil else { return } // the same watch run, relayed twice
        uploads.insert(u, at: 0)
    }

    public subscript(id: String) -> Upload? { uploads.first { $0.id == id } }

    /// Not on the server yet.
    public var unsent: [Upload] { uploads.filter { $0.state == .accepted } }
    /// On the server, not finished (or a gear change not on the run yet, or
    /// a failed one the server is trying again).
    public var waiting: [Upload] {
        uploads.filter { $0.state == .queued || $0.state == .importing || Self.retrying($0) || ($0.gearPending == true && $0.state != .trial) }
    }

    /// A failed upload the server will try again: not finished, whatever its
    /// state says (dwp #84).
    static func retrying(_ u: Upload) -> Bool { u.state == .failed && u.retryAt != nil }
    /// "Try again"s the server hasn't heard about (dwp #84).
    public var retryUnsent: [Upload] { uploads.filter { $0.retryAsked == true } }
    /// Failed uploads the server has, still asked about: it tries them again
    /// itself, and an import of a copy can settle one (dwp #84).
    public var failedOnServer: [Upload] { uploads.filter { $0.state == .failed && $0.tries != 0 } }

    /// "Try again" on a failed upload: the same upload, sent to the
    /// server's retry (dwp #84).
    public mutating func askRetry(_ id: String) {
        guard let i = uploads.firstIndex(where: { $0.id == id }), uploads[i].state == .failed else { return }
        uploads[i].retryAsked = true
    }

    /// The server took the "Try again": its word on the upload.
    public mutating func retrySent(_ s: UploadStatus, now: Date = Date()) {
        guard let i = uploads.firstIndex(where: { $0.id == s.id }) else { return }
        uploads[i].retryAsked = nil
        heard(s, now: now)
    }

    /// The server doesn't have it to try again: send it again, the same
    /// upload.
    public mutating func retryUnknown(_ id: String) {
        guard let i = uploads.firstIndex(where: { $0.id == id }) else { return }
        uploads[i].state = .accepted
        uploads[i].retryAsked = nil
        uploads[i].report = nil
        uploads[i].finished = nil
        uploads[i].retryAt = nil
        uploads[i].stuck = nil
    }

    /// Once a new version of the app is running: failed uploads the server
    /// may never have taken (refused before it had them, or from before the
    /// app kept count), and whose file is still here, go again under the
    /// same id (dwp #84). One the server has is answered as it stands and
    /// changes nothing; one it never took is imported.
    public mutating func revive(version: String, has: (String) -> Bool) {
        guard revivedFor != version else { return }
        revivedFor = version
        for i in uploads.indices where uploads[i].state == .failed
            && (uploads[i].tries == nil || uploads[i].tries == 0)
            && uploads[i].retryAsked != true && has(uploads[i].id) {
            uploads[i].state = .accepted
            uploads[i].finished = nil
            uploads[i].retryAt = nil
            uploads[i].stuck = nil
        }
    }

    /// Gear changes the server hasn't heard about, for uploads it has.
    public var gearUnsent: [Upload] { uploads.filter { $0.gearChanged == true && Self.rank($0.state) > 0 } }

    /// Change an upload's foil and board, whatever state it's in. Unless it
    /// can't have reached the server (held, backup), the change goes there
    /// too: even an upload being sent right now, with the old gear, gets it
    /// once it's in.
    public mutating func setGear(_ id: String, foil: String, board: String?) {
        guard let i = uploads.firstIndex(where: { $0.id == id }) else { return }
        uploads[i].foil = foil
        uploads[i].board = board
        uploads[i].gearError = nil
        if uploads[i].state != .held && uploads[i].state != .backup {
            uploads[i].gearChanged = true
        }
    }

    /// The server took a gear change (foil, board as sent): unless it was
    /// changed again meanwhile, there's nothing more to send.
    public mutating func gearSent(_ s: UploadStatus, foil: String, board: String?) {
        guard let i = uploads.firstIndex(where: { $0.id == s.id }) else { return }
        if uploads[i].foil == foil && uploads[i].board == board { uploads[i].gearChanged = nil }
        heard(s)
    }

    /// The upload went to the server with this gear: a change made before
    /// that needn't go again.
    public mutating func sentWith(_ id: String, foil: String, board: String?) {
        guard let i = uploads.firstIndex(where: { $0.id == id }) else { return }
        if uploads[i].foil == foil && uploads[i].board == board { uploads[i].gearChanged = nil }
    }
    /// Finished, and nobody's been told.
    public var untold: [Upload] { uploads.filter { $0.settled && !$0.told } }
    /// Phone runs waiting to hear about the watch's.
    public var held: [Upload] { uploads.filter { $0.state == .held } }
    /// Kept for comparison: still asked about now and then, since the
    /// server may import one later (then it moves on like any other).
    public var trials: [Upload] { uploads.filter { $0.state == .trial } }

    /// How long a phone run waits for the watch's copy of the same run.
    public static let holdFor: TimeInterval = 3 * 3600

    /// A watch run arrived: unsent phone runs of the same time become
    /// backups. Returns their ids.
    @discardableResult
    public mutating func supersede(by watch: Upload, now: Date = Date()) -> [String] {
        var ids: [String] = []
        for i in uploads.indices where uploads[i].fromPhone && (uploads[i].state == .held || uploads[i].state == .accepted)
            && uploads[i].overlaps(watch) {
            uploads[i].state = .backup
            uploads[i].finished = now
            uploads[i].told = true  // nothing to tell: the watch's run is the news
            ids.append(uploads[i].id)
        }
        return ids
    }

    /// Held runs whose watch copy never came: send them after all.
    public mutating func release(now: Date = Date()) {
        for i in uploads.indices where uploads[i].state == .held
            && now.timeIntervalSince(uploads[i].summary?.end ?? uploads[i].created) > Self.holdFor {
            uploads[i].state = .accepted
        }
    }

    /// What the server said. A state never goes backwards (a late reply to
    /// an earlier ask can't undo a later one), except out of failed: an
    /// import can be tried again, so a failed upload takes what the server
    /// says about a newer try.
    public mutating func heard(_ s: UploadStatus, now: Date = Date()) {
        guard let i = uploads.firstIndex(where: { $0.id == s.id }) else { return }
        if let p = s.gearPending {
            uploads[i].gearPending = p
            uploads[i].gearError = s.gearError
            if uploads[i].gearChanged != true, let f = s.foil {  // the server's, unless one's on its way
                uploads[i].foil = f
                uploads[i].board = s.board
            }
        }
        let promoted = uploads[i].state == .trial && s.state != .trial && Self.rank(s.state) > 0
        // Which try the word is about, against the one last heard of: > 0 a
        // newer try, < 0 a late word about an older one, which changes
        // nothing (dwp #84). Unknown (an older server or log): as if newer
        // when it leaves failed.
        let order = s.tries.flatMap { st in uploads[i].tries.map { st - $0 } }
        if let d = order, d < 0 { return }
        if uploads[i].tries == nil { uploads[i].tries = s.tries }
        // A failed one may be tried again, on a schedule or because its gear
        // changed, so a newer try stands and the upload is told again how it
        // ends. The server always says stuck, so only news counts: hearing
        // the same failure again (a gear change's reply) tells no one twice.
        let newer = order.map { $0 > 0 } ?? (s.state != .failed)
        let retrying = uploads[i].state == .failed
            && (newer || (s.state == .failed && (s.retryAt != uploads[i].retryAt
                || (s.stuck == true && uploads[i].stuck != true))))
        guard promoted || retrying || Self.rank(s.state) > Self.rank(uploads[i].state) else { return }
        uploads[i].tries = s.tries ?? uploads[i].tries
        uploads[i].state = s.state
        uploads[i].report = s.report ?? uploads[i].report
        uploads[i].retryAt = s.retryAt
        uploads[i].stuck = s.stuck
        if promoted || retrying { uploads[i].told = false; uploads[i].finished = nil }  // tell again how it ended
        if s.state.settled { uploads[i].finished = now }
    }

    /// The server refused it outright (not linked, not a GPX): failed here.
    /// The server refused it outright (not a GPX, too big): failed here,
    /// and the server never took it (tries 0).
    public mutating func refused(_ id: String, why: String, now: Date = Date()) {
        heard(UploadStatus(id: id, state: .failed, report: UploadReport(why: why), tries: 0), now: now)
    }

    /// Runs the server turned away only because this device wasn't linked
    /// to a rider yet (older app versions failed them): once linked, they
    /// go again. Returns their ids.
    @discardableResult
    public mutating func linked() -> [String] {
        var ids: [String] = []
        for i in uploads.indices where uploads[i].state == .failed
            && (uploads[i].report?.why?.contains("isn't linked") ?? false) {
            uploads[i].state = .accepted
            uploads[i].report = nil
            uploads[i].finished = nil
            uploads[i].told = false
            ids.append(uploads[i].id)
        }
        return ids
    }

    public mutating func told(_ id: String) {
        if let i = uploads.firstIndex(where: { $0.id == id }) { uploads[i].told = true }
    }

    /// Keep the newest `keep` settled uploads (and every unsettled one);
    /// returns the ids dropped (the app deletes their files). One the server
    /// never took is kept, file and all, for a later version to send again
    /// (dwp #84).
    public mutating func prune() -> [String] {
        let old = uploads.filter { $0.settled && !$0.gearBusy && !($0.state == .failed && $0.tries == 0) }
            .dropFirst(Self.keep).map(\.id)
        uploads.removeAll { old.contains($0.id) }
        return old
    }

    static func rank(_ s: UploadState) -> Int {
        switch s {
        case .accepted, .held: return 0
        case .queued: return 1
        case .importing: return 2
        case .done, .failed, .trial, .backup: return 3
        }
    }
}

// MARK: - The rider's gear, from their published runs.csv

/// The foils and boards a rider has used, most recent first: the first of
/// each is the default for a new upload.
public struct Gear: Codable, Sendable, Equatable {
    public var foils: [String]
    public var boards: [String]
    /// When the newest run in it started.
    public var latest: Date?
    /// Basic stats for the You page: all runs, and this (Hawaii) year's.
    public var stats: RiderStats?
    /// Where they last went from each start beach (DestinationMemory, #62).
    public var trips: [String: Trip]?

    public init(foils: [String] = [], boards: [String] = [], latest: Date? = nil, stats: RiderStats? = nil,
                trips: [String: Trip]? = nil) {
        self.foils = foils
        self.boards = boards
        self.latest = latest
        self.stats = stats
        self.trips = trips
    }

    /// From runs.csv (db/export-lists.sql: ts as epoch seconds, foil, board,
    /// distance_km, distance_on_foil in meters). `now` picks this year.
    public static func from(csv: String, now: Date = Date()) -> Gear {
        let rows = CSV.parse(csv)
        guard let head = rows.first,
              let ts = head.firstIndex(of: "ts"),
              let foil = head.firstIndex(of: "foil"),
              let board = head.firstIndex(of: "board") else { return Gear() }
        var lastFoil: [String: Double] = [:], lastBoard: [String: Double] = [:]
        var newest: Double?
        let km = head.firstIndex(of: "distance_km"), onFoil = head.firstIndex(of: "distance_on_foil")
        let sb = head.firstIndex(of: "start_beach"), eb = head.firstIndex(of: "end_beach")
        let elat = head.firstIndex(of: "end_lat"), elon = head.firstIndex(of: "end_lon")
        var trips: [String: Trip] = [:]
        func text(_ row: [String], _ i: Int?) -> String? {
            i.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil }.flatMap { $0.isEmpty ? nil : $0 }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = FeedTime.hawaii
        let year = cal.component(.year, from: now)
        var all = RiderStats.Tally(), thisYear = RiderStats.Tally()
        func num(_ row: [String], _ i: Int?) -> Double { i.flatMap { $0 < row.count ? Double(row[$0]) : nil } ?? 0 }
        func use(_ raw: String, at t: Double, in d: inout [String: Double]) {
            let name = raw.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.lowercased() != "unknown", !GearName.isUnspecified(name) else { return }
            d[name] = max(d[name] ?? t, t)
        }
        for row in rows.dropFirst() where row.count > max(ts, foil, board) {
            guard let t = Double(row[ts]) else { continue }
            newest = max(newest ?? t, t)
            use(row[foil], at: t, in: &lastFoil)
            use(row[board], at: t, in: &lastBoard)
            if let s = text(row, sb), let e = text(row, eb), let la = text(row, elat).flatMap(Double.init),
               let lo = text(row, elon).flatMap(Double.init), t >= trips[s]?.t ?? -1 {
                trips[s] = Trip(to: Destination(name: e, lat: la, lon: lo), t: t)
            }
            let k = num(row, km), f = num(row, onFoil) / 1000
            all.add(km: k, foilKm: f)
            if cal.component(.year, from: Date(timeIntervalSince1970: t)) == year { thisYear.add(km: k, foilKm: f) }
        }
        func order(_ d: [String: Double]) -> [String] {
            d.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        }
        return Gear(foils: order(lastFoil), boards: order(lastBoard),
                    latest: newest.map { Date(timeIntervalSince1970: $0) },
                    stats: all.runs == 0 ? nil : RiderStats(all: all, year: year, thisYear: thisYear),
                    trips: trips.isEmpty ? nil : trips)
    }
}

public struct RiderStats: Codable, Sendable, Equatable {
    public struct Tally: Codable, Sendable, Equatable {
        public var runs = 0
        public var km = 0.0
        public var foilKm = 0.0

        mutating func add(km: Double, foilKm: Double) {
            runs += 1
            self.km += km
            self.foilKm += foilKm
        }
    }

    public var all: Tally
    public var year: Int
    public var thisYear: Tally
}

/// Just enough RFC 4180 CSV: quoted fields with commas, quotes and newlines.
public enum CSV {
    public static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if quoted {
                if c == "\"" {
                    let next = text.index(after: i)
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        i = next
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == "," {
                row.append(field)
                field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(c)
            }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

// MARK: - What's in a GPX file

/// When a track starts and ends and how far it goes, for the upload screen.
public struct GPXSummary: Codable, Sendable, Equatable {
    public var start: Date?
    public var end: Date?
    public var meters: Double
    public var points: Int
    /// What the run was, from the apps' dwp:run block (dwp #100): nil for
    /// a GPX without one (a SUP foil downwind, as every run was before).
    public var activity: String? = nil
    public var downwind: Bool? = nil

    public var duration: TimeInterval? {
        guard let start, let end else { return nil }
        return end.timeIntervalSince(start)
    }

    /// nil if it isn't a GPX track at all.
    public static func read(_ data: Data) -> GPXSummary? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.sawGPX else { return nil }
        return GPXSummary(start: reader.start, end: reader.end, meters: reader.meters, points: reader.points,
                          activity: reader.activity, downwind: reader.downwind)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var sawGPX = false
        var start: Date?, end: Date?
        var meters = 0.0, points = 0
        var activity: String?, downwind: Bool?
        private var last: (Double, Double)?
        private var inPoint = false, inTime = false, text = ""
        private let iso: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()
        private let isoFrac: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            switch local {
            case "gpx": sawGPX = true
            case "run" where activity == nil:
                activity = attributes["activity"].flatMap { $0.isEmpty ? nil : $0 }
                downwind = attributes["downwind"].map { $0.lowercased() != "false" }
            case "trkpt":
                inPoint = true
                if let lat = attributes["lat"].flatMap(Double.init), let lon = attributes["lon"].flatMap(Double.init) {
                    if let last { meters += Self.haversine(last, (lat, lon)) }
                    last = (lat, lon)
                    points += 1
                }
            case "time" where inPoint:
                inTime = true
                text = ""
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inTime { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            if local == "time", inTime {
                inTime = false
                let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let t = iso.date(from: s) ?? isoFrac.date(from: s) {
                    if start == nil { start = t }
                    end = t
                }
            } else if local == "trkpt" {
                inPoint = false
            }
        }

        static func haversine(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
            let r = 6_371_000.0, rad = Double.pi / 180
            let dLat = (b.0 - a.0) * rad, dLon = (b.1 - a.1) * rad
            let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.0 * rad) * cos(b.0 * rad) * sin(dLon / 2) * sin(dLon / 2)
            return 2 * r * asin(min(1, sqrt(h)))
        }
    }
}

// MARK: - When the rider's runs were, for Health extras

/// One of the rider's runs as a time span (epoch seconds), with where it
/// went and whether dwp has a workout's Health extras on it yet.
public struct RunSpan: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var label: String?
    public var health: Bool

    public init(start: Double, end: Double, label: String? = nil, health: Bool = false) {
        self.start = start
        self.end = end
        self.label = label
        self.health = health
    }
}

/// The rider's runs, from their runs.csv (ts and duration_sec in epoch
/// seconds, start_beach, end_beach, health_source), so the phone sends
/// Health extras (Phone/HealthExtras.swift) only for workouts that go with
/// a run, and can say which run each went on.
public struct RunWindows: Codable, Sendable, Equatable {
    public var runs: [RunSpan]
    /// Slack around a run, for watches and phones that start or stop apart.
    public static let slack: Double = 10 * 60

    public init(runs: [RunSpan] = []) { self.runs = runs }

    public static func from(csv: String) -> RunWindows {
        let rows = CSV.parse(csv)
        guard let head = rows.first, let ts = head.firstIndex(of: "ts"),
              let dur = head.firstIndex(of: "duration_sec") else { return RunWindows() }
        let sb = head.firstIndex(of: "start_beach"), eb = head.firstIndex(of: "end_beach")
        let hs = head.firstIndex(of: "health_source")
        func text(_ r: [String], _ i: Int?) -> String? {
            i.flatMap { $0 < r.count ? r[$0].trimmingCharacters(in: .whitespaces) : nil }.flatMap { $0.isEmpty ? nil : $0 }
        }
        return RunWindows(runs: rows.dropFirst().compactMap { r in
            guard r.count > max(ts, dur), let t = Double(r[ts]) else { return nil }
            let label = [text(r, sb), text(r, eb)].compactMap { $0 }.joined(separator: " → ")
            return RunSpan(start: t, end: t + (Double(r[dur]) ?? 0), label: label.isEmpty ? nil : label,
                           health: text(r, hs) != nil)
        })
    }

    /// The run a workout from start to end overlaps most, if any.
    public func run(start: Date, end: Date) -> RunSpan? {
        let s = start.timeIntervalSince1970, e = end.timeIntervalSince1970
        return runs.filter { s < $0.end + Self.slack && e > $0.start - Self.slack }
            .max { min(e, $0.end) - max(s, $0.start) < min(e, $1.end) - max(s, $1.start) }
    }

    /// Whether a workout from start to end overlaps any run.
    public func covers(start: Date, end: Date) -> Bool { run(start: start, end: end) != nil }
}
