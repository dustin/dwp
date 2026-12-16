import Foundation

/// What the phone knows about the rider's water workouts and their Health
/// extras (Phone/HealthExtras.swift), saved so the You page's Health card and
/// the Workouts page it opens draw from it alone, never from Health itself,
/// however many workouts there are.
public struct HealthLog: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var start: Date
        public var end: Date
        public var source: String?
        /// The extras as short labels ("Zones", "Resting 52").
        public var chips: [String]
        /// A hash of what would be sent now, and of what was last sent.
        public var hash: String
        public var sent: String?
        /// It goes with a run (or is the latest workout): it's sent.
        public var wanted: Bool

        public init(id: String, start: Date, end: Date, source: String?, chips: [String], hash: String,
                    sent: String? = nil, wanted: Bool) {
            self.id = id
            self.start = start
            self.end = end
            self.source = source
            self.chips = chips
            self.hash = hash
            self.sent = sent
            self.wanted = wanted
        }
    }

    /// Sending workouts older than the usual look back: from `since`, in
    /// batches; `done` of `total` so far.
    public struct Backfill: Codable, Sendable, Equatable {
        public var since: Date
        public var total: Int
        public var done: Int

        public init(since: Date, total: Int = 0, done: Int = 0) {
            self.since = since
            self.total = total
            self.done = done
        }
    }

    public enum State: String, Codable, Sendable, CaseIterable {
        case onRun, waitingForSite, toSend, noRun
    }

    public var items: [String: Item] = [:]
    public var checked: Date?
    public var backfill: Backfill?
    /// The most it keeps; the oldest go first.
    public static let cap = 3000

    public init() {}

    /// Newest first.
    public var sorted: [Item] { items.values.sorted { $0.start > $1.start } }

    public mutating func take(_ i: Item) {
        var i = i
        i.sent = items[i.id]?.sent
        items[i.id] = i
        if items.count > Self.cap {
            for old in sorted.dropFirst(Self.cap) { items[old.id] = nil }
        }
    }

    public mutating func markSent(_ id: String, hash: String) { items[id]?.sent = hash }

    /// Where a workout stands, given the rider's published runs.
    public static func state(_ i: Item, runs: RunWindows) -> State {
        guard i.wanted else { return .noRun }
        if i.sent != i.hash { return .toSend }
        return runs.run(start: i.start, end: i.end)?.health == true ? .onRun : .waitingForSite
    }

    /// The workouts by month ("2026-08"), newest first, with how many are in
    /// each state.
    public func months(runs: RunWindows, calendar: Calendar = .current)
        -> [(month: String, items: [Item], counts: [State: Int])] {
        var out: [(month: String, items: [Item], counts: [State: Int])] = []
        for i in sorted {
            let c = calendar.dateComponents([.year, .month], from: i.start)
            let m = String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
            if out.last?.month != m { out.append((m, [], [:])) }
            out[out.count - 1].items.append(i)
            out[out.count - 1].counts[Self.state(i, runs: runs), default: 0] += 1
        }
        return out
    }

    public func counts(runs: RunWindows) -> [State: Int] {
        items.values.reduce(into: [:]) { $0[Self.state($1, runs: runs), default: 0] += 1 }
    }
}
