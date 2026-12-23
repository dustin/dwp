import Foundation

// Going / went / ratings: the app keeps its own state and an outbox of
// signed events for dwp-api (live/run_events.py), and the feed carries
// everyone's counts back (`counts` in live/watch/*.json). This file is the
// part that needs no network or keys, so `swift test` covers it; the
// sending lives in the apps (Shared/Runs.swift).
//
// A run is "YYYY-MM-DD/<spot>/HH": the Hawaii day, the spot and the hour the
// run starts. One state per (run, kind) per device; the highest seq wins.
//
// Went is automatic (dwp #71): a recorded run marks it (the app at the end
// of the run, and the server from the live session), so nobody taps Went
// or Didn't any more. Every ack carries `mine`, what any of the rider's
// devices said (#75), and the app shows that, with its own unsent taps on
// top.

// MARK: - The feed's counts

public struct Counts: Codable, Sendable {
    public var runs: [RunCount]
}

/// One run's counts. The top level is known riders (devices linked to
/// one); `unknown` has the same counts for devices nobody has linked yet.
public struct RunCount: Codable, Sendable, Identifiable {
    public var run: String
    public var hour: Int
    public var going: [GoingAt]
    public var went: Int
    public var didntGo: Int
    public var rated: Rated?
    /// The linked riders going and gone, by name (#95); nil from an older server.
    public var who: Who?
    public var unknown: Tally?

    public var id: String { run }
    public var goingCount: Int { going.reduce(0) { $0 + $1.n } }

    /// "10:00 · W A +3 going · went W +2 · 7.3/10" (#95): riders from my
    /// crews by initial (the crew parts), everyone else, unknown devices too,
    /// a number.
    public func parts(crew: Set<String>) -> [RunPart] {
        var out = [RunPart(String(format: "%02d:00", hour))]
        func add(_ s: String, crew: Bool = false) {
            if !crew, let last = out.last, !last.crew { out[out.count - 1].text += s } else { out.append(RunPart(s, crew: crew)) }
        }
        let mine = { (names: [String]?) in (names ?? []).filter { crew.contains($0.lowercased()) } }
        let going = goingCount + (unknown?.going.reduce(0) { $0 + $1.n } ?? 0)
        if going > 0 {
            let c = mine(who?.going)
            add(" · ")
            if c.isEmpty { add("\(going) going") } else {
                add(RunPart.initials(c).joined(separator: " "), crew: true)
                add(going > c.count ? " +\(going - c.count) going" : " going")
            }
        }
        let went = self.went + (unknown?.went ?? 0)
        if went > 0 {
            let c = mine(who?.went)
            add(" · went ")
            if c.isEmpty { add("\(went)") } else {
                add(RunPart.initials(c).joined(separator: " "), crew: true)
                if went > c.count { add(" +\(went - c.count)") }
            }
        }
        let rates = [rated, unknown?.rated].compactMap { $0 }
        let n = rates.reduce(0) { $0 + $1.n }
        if n > 0 { add(String(format: " · %.1f/10", rates.reduce(0.0) { $0 + $1.avg * Double($1.n) } / Double(n))) }
        return out
    }
}

/// Which linked riders are going and which went, by name.
public struct Who: Codable, Sendable, Equatable {
    public var going: [String]
    public var went: [String]

    public init(going: [String] = [], went: [String] = []) {
        self.going = going
        self.went = went
    }
}

/// A piece of a run's line: crew pieces are drawn in the crew color.
public struct RunPart: Equatable, Sendable {
    public var text: String
    public var crew: Bool

    public init(_ text: String, crew: Bool = false) {
        self.text = text
        self.crew = crew
    }

    /// Each rider's initial, or the first two letters where two share one.
    public static func initials(_ names: [String]) -> [String] {
        let firsts = names.map { String($0.prefix(1)).uppercased() }
        return zip(names, firsts).map { name, first in
            firsts.filter { $0 == first }.count > 1 ? first + name.dropFirst().prefix(1).lowercased() : first
        }
    }
}

public struct Tally: Codable, Sendable {
    public var going: [GoingAt]
    public var went: Int
    public var didntGo: Int
    public var rated: Rated?

    public init(going: [GoingAt] = [], went: Int = 0, didntGo: Int = 0, rated: Rated? = nil) {
        self.going = going
        self.went = went
        self.didntGo = didntGo
        self.rated = rated
    }

    /// "going 10:30 ×2, 11:00 · went 1 · 7.5/10 (2)", or "" when there's nothing.
    public var summary: String {
        var parts: [String] = []
        if !going.isEmpty {
            parts.append("going " + going.map { $0.n > 1 ? "\($0.at) ×\($0.n)" : $0.at }.joined(separator: ", "))
        }
        if went > 0 { parts.append("went \(went)") }
        if let rated { parts.append(String(format: "%.1f/10 (%d)", rated.avg, rated.n)) }
        return parts.joined(separator: " · ")
    }
}

public struct GoingAt: Codable, Sendable, Hashable {
    public var at: String
    public var n: Int
}

public struct Rated: Codable, Sendable {
    public var n: Int
    public var avg: Double
}

// MARK: - Events

public enum RunCmd: String, Codable, Sendable {
    case going, notGoing = "not-going", went, didntGo = "didnt-go", rate
    /// Undo: as if I'd never said went / didn't, or never rated.
    case clearOutcome = "clear-outcome", clearRate = "clear-rate"

    public enum Kind: Sendable { case plan, outcome, rate }

    public var kind: Kind {
        switch self {
        case .going, .notGoing: return .plan
        case .went, .didntGo, .clearOutcome: return .outcome
        case .rate, .clearRate: return .rate
        }
    }
}

public struct RunEvent: Codable, Sendable, Equatable {
    public var seq: Int
    public var ts: String
    public var cmd: RunCmd
    public var run: String
    public var at: String?
    public var score: Int?
}

/// What dwp-api takes: the device's public key and its events, signed whole,
/// and a name to be known by while one is waiting to be heard.
public struct RunBatch: Codable, Sendable {
    public var key: String
    public var events: [RunEvent]
    public var claim: String?
    /// Devices this one vouches for (the phone's paired watch): they follow its link.
    public var devices: [String]?
    /// What this app says about itself with a claim, so a room admin can see
    /// who is turning up and on what. All optional; an older server ignores
    /// them and an older app doesn't send them.
    public var via: String?
    public var model: String?
    public var os: String?
    public var ver: String?

    public init(key: String, events: [RunEvent], claim: String? = nil, devices: [String]? = nil,
                via: String? = nil, model: String? = nil, os: String? = nil, ver: String? = nil) {
        self.key = key
        self.events = events
        self.claim = claim
        self.devices = devices
        self.via = via
        self.model = model
        self.os = os
        self.ver = ver
    }
}

/// One of the rider's states from an ack's `mine` (any of their devices,
/// or a went the server inferred from a recorded run).
public struct RunState: Codable, Sendable, Equatable {
    public var run: String
    public var cmd: String
    public var at: String?
    public var score: Int?

    public init(run: String, cmd: String, at: String? = nil, score: Int? = nil) {
        self.run = run
        self.cmd = cmd
        self.at = at
        self.score = score
    }
}

/// Where this device's name stands, from every ack: pending until a room
/// admin links it to that rider, then linked (or refused, with why, or
/// expired after 24 h unanswered: ask again).
public struct Account: Codable, Sendable, Equatable {
    public var name: String?
    public var status: String?
    public var why: String?

    public init(name: String? = nil, status: String? = nil, why: String? = nil) {
        self.name = name
        self.status = status
        self.why = why
    }
}

// MARK: - Hawaii clock

public enum RunClock {
    static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = FeedTime.hawaii
        return c
    }

    /// "2026-12-01", the Hawaii day.
    public static func day(_ d: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Minutes since Hawaii midnight.
    public static func minutes(_ d: Date) -> Int {
        let c = cal.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// "HH:MM" for minutes since midnight.
    public static func clock(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }

    /// Minutes since midnight for "HH:MM".
    public static func minutes(_ clock: String) -> Int? {
        let p = clock.split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 60 + p[1] : nil
    }

    /// An event's ts: ISO 8601 with the Hawaii offset.
    public static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = FeedTime.hawaii
        return f.string(from: d)
    }

    /// Quarter hours from `from` to `to` (minutes since midnight), as "HH:MM".
    public static func quarters(from: Int, to: Int) -> [String] {
        let start = (max(0, from) + 14) / 15 * 15
        return stride(from: start, through: min(to, 23 * 60 + 45), by: 15).map { clock($0) }
    }

    /// The run a start at "HH:MM" on `day` belongs to.
    public static func run(day: String, spot: Spot, at: String) -> String {
        "\(day)/\(spot.rawValue)/\(at.prefix(2))"
    }
}

// MARK: - Local state and outbox

/// One of my runs, as the app shows it before the feed catches up.
public struct MyRun: Codable, Sendable, Identifiable, Equatable {
    public var run: String
    /// The start I said, while I'm going.
    public var at: String?
    public var outcome: RunCmd?
    public var score: Int?

    public var id: String { run }
    public var day: String { String(run.split(separator: "/").first ?? "") }
    public var spot: Spot? { run.split(separator: "/").dropFirst().first.flatMap { Spot(rawValue: String($0)) } }
    public var hour: Int { Int(run.split(separator: "/").last ?? "") ?? 0 }
    var empty: Bool { at == nil && outcome == nil && score == nil }
}

/// The app's run state, saved as one file: my runs and the events not yet
/// acked. Only the latest event per (run, kind) waits in the outbox; the
/// server settles by seq, so dropping a superseded one changes nothing.
public struct RunLog: Codable, Sendable {
    public var pending: [RunEvent] = []
    public var mine: [String: MyRun] = [:]
    /// A name I asked for that the server hasn't answered yet.
    public var claim: String?
    /// How I heard about downwind.pro, sent with the claim.
    public var via: String?
    /// The server's last word on my name.
    public var account: Account?
    /// My paired watch's id, waiting to be vouched for (sent once, then nil).
    public var vouch: String?

    public static let maxBatch = 100
    /// The server refuses events older than 2 days; give up a little before.
    public static let maxAge: TimeInterval = 47 * 3600

    public init() {}

    /// Record a change with the next seq (the caller keeps the counter with
    /// the key, so it survives a reinstall along with it).
    public mutating func record(_ cmd: RunCmd, run: String, at: String? = nil, score: Int? = nil,
                                seq: Int, now: Date) {
        let e = RunEvent(seq: seq, ts: RunClock.stamp(now), cmd: cmd, run: run,
                         at: cmd == .going ? at : nil, score: cmd == .rate ? score : nil)
        pending.removeAll { $0.run == run && $0.cmd.kind == cmd.kind }
        pending.append(e)
        Self.apply(cmd, run: run, at: at, score: score, to: &mine)
    }

    static func apply(_ cmd: RunCmd, run: String, at: String?, score: Int?, to runs: inout [String: MyRun]) {
        var m = runs[run] ?? MyRun(run: run)
        switch cmd {
        case .going: m.at = at
        case .notGoing: m.at = nil
        case .went, .didntGo: m.outcome = cmd
        case .rate: m.score = score
        case .clearOutcome: m.outcome = nil
        case .clearRate: m.score = nil
        }
        runs[run] = m.empty ? nil : m
    }

    /// What the rider's devices said, from an ack (#75): it becomes my runs,
    /// with what's still waiting to go on top. nil (an older server) keeps
    /// my own.
    public mutating func synced(_ states: [RunState]?) {
        guard let states else { return }
        var fresh: [String: MyRun] = [:]
        for s in states {
            guard let cmd = RunCmd(rawValue: s.cmd) else { continue }
            Self.apply(cmd, run: s.run, at: s.at, score: s.score, to: &fresh)
        }
        for e in pending.sorted(by: { $0.seq < $1.seq }) {
            Self.apply(e.cmd, run: e.run, at: e.at, score: e.score, to: &fresh)
        }
        mine = fresh
    }

    /// The run a recording at `spot` that started at `start` counts as, as
    /// the server works it out (live/run_events.went): the run I said I was
    /// going to that day there, the one nearest the start, or else the run
    /// of the hour it started.
    public func run(spot: Spot, start: Date) -> String {
        let day = RunClock.day(start), m = RunClock.minutes(start)
        let plans = mine.values.filter { $0.spot == spot && $0.day == day }
            .compactMap { r in r.at.flatMap(RunClock.minutes).map { (abs($0 - m), r.run) } }
        if let best = plans.min(by: { $0 < $1 }) { return best.1 }
        return RunClock.run(day: day, spot: spot, at: RunClock.clock(m))
    }

    /// The run I went to nearest `start` that day, for the run log's rating.
    public func went(near start: Date) -> MyRun? {
        let day = RunClock.day(start), h = RunClock.minutes(start) / 60
        return mine.values.filter { $0.day == day && $0.outcome == .went }.min { abs($0.hour - h) < abs($1.hour - h) }
    }

    /// The next batch to send.
    public var batch: [RunEvent] { Array(pending.prefix(Self.maxBatch)) }

    /// Ask to be known as `name`, saying how I heard about it: both go with
    /// the next send, events or not.
    public mutating func claimName(_ name: String, via heard: String? = nil) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let how = heard?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != account?.name || account?.status == "refused" || account?.status == "expired" else { return }
        claim = n
        via = how?.isEmpty == false ? how : nil
    }

    /// The name I'm known as or waiting on, and where it stands.
    public var shownAccount: Account? {
        if let claim, claim != account?.name { return Account(name: claim, status: "sending") }
        return account
    }

    /// Whether a send is worth making with no events: a claim to deliver,
    /// or a pending one to hear back about.
    public var wantsWord: Bool { claim != nil || vouch != nil || account?.status == "pending" }

    /// What to vouch for with the next send.
    public var devices: [String]? { vouch.map { [$0] } }

    /// What the server said about my name with an ack (nothing from an
    /// older server). Once it names my claim, the claim has been heard.
    public mutating func heard(_ a: Account?) {
        guard let a else { return }
        account = a.name == nil ? nil : a
        if claim != nil, a.name == claim { claim = nil }
    }

    /// The vouch went with an acked send.
    public mutating func vouched(_ device: String?) {
        if vouch == device { vouch = nil }
    }

    /// The server holds everything up to `acked` for this key. `issued` is
    /// the highest seq this device has handed out; if the server holds more,
    /// the counter was lost and the events sent were taken as repeats, so
    /// they're renumbered from past the server's and kept for the next send.
    /// Returns the new highest seq.
    public mutating func acked(_ acked: Int, issued: Int) -> Int {
        if acked > issued {
            pending.sort { $0.seq < $1.seq }
            for i in pending.indices { pending[i].seq = acked + 1 + i }
            return acked + pending.count
        }
        pending.removeAll { $0.seq <= acked }
        return issued
    }

    /// The server refused this batch as wrong in itself: drop it.
    public mutating func refused(_ batch: [RunEvent]) {
        let seqs = Set(batch.map(\.seq))
        pending.removeAll { seqs.contains($0.seq) }
    }

    /// Drop events too old to be taken and runs from before yesterday.
    public mutating func prune(now: Date) {
        pending.removeAll { e in
            guard let d = FeedTime.date(e.ts) else { return true }
            return now.timeIntervalSince(d) > Self.maxAge
        }
        let keep = Set([RunClock.day(now), RunClock.day(now.addingTimeInterval(-86400))])
        mine = mine.filter { keep.contains($0.value.day) }
    }

    /// My runs at a spot on a day, by start hour.
    public func mine(spot: Spot, day: String) -> [MyRun] {
        mine.values.filter { $0.spot == spot && $0.day == day }.sorted { $0.hour < $1.hour }
    }
}
