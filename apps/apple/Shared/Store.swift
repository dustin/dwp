import DwpFeed
import SwiftUI
#if os(watchOS)
import WidgetKit
#endif

/// The spots' feeds. Refreshed whenever the app comes to the screen and every
/// 30 s while it's there; a failed fetch keeps the last good one and says so.
/// The views never show a number without its age.
@MainActor
final class Store: ObservableObject {
    @Published var feeds: [Spot: SpotFeed] = [:]
    @Published var summary: Summary?
    /// Every live buoy (buoys.json): the Buoys list and buoy pages.
    @Published var buoys: BuoysFeed?
    @Published var loading = false
    @Published var failedAt: Date?
    /// When the feeds were last fetched successfully.
    @Published var fetchedAt: Date?

    private let client = FeedClient()
    private var ticker: Task<Void, Never>?

    /// Start from the last good files on disk, so there's something (with
    /// its age) on screen before the first fetch comes back or times out.
    /// Read and decoded off the main thread, so the first frame never waits on
    /// the disk; a fetch that lands first wins.
    init() {
        let client = client
        Task.detached(priority: .userInitiated) { [weak self] in
            var cached: [Spot: SpotFeed] = [:]
            for spot in Spot.allCases {
                if let f = client.cachedSpot(spot) { cached[spot] = f }
            }
            let summary = client.cachedSummary()
            let buoys = client.cachedBuoys()
            // Routes (#160), for the start screen's destinations: a route's
            // finish on another island is offered when starting near its start.
            _ = Routes.cached()
            await self?.takeCached(cached, summary: summary, buoys: buoys)
            _ = await Routes.load()
        }
    }

    /// The cached copies, where no fetch has landed first.
    private func takeCached(_ cached: [Spot: SpotFeed], summary: Summary?, buoys: BuoysFeed?) {
        for (spot, f) in cached where feeds[spot] == nil { feeds[spot] = f }
        if self.summary == nil { self.summary = summary }
        if self.buoys == nil { self.buoys = buoys }
    }

    /// Today's pick, when it's for today.
    func pick(now: Date) -> Pick? {
        guard let p = summary?.pick, p.isToday(now) else { return nil }
        return p
    }

    /// Today's pick first, else Kīhei first.
    func order(now: Date) -> [Spot] {
        pick(now: now)?.spot == .maliko ? [.maliko, .kihei] : [.kihei, .maliko]
    }

    /// True when what's on screen may be behind: never fetched, or the last
    /// fetch is over a minute old (the app was off screen).
    func behind(now: Date) -> Bool {
        guard let f = fetchedAt else { return true }
        return now.timeIntervalSince(f) > 60
    }

    /// "Can't update" only once what's shown is really behind: a fetch
    /// failed and the last good one is over 3 minutes old. One slow file
    /// with a fresh screen is not worth a word.
    func cantUpdate(now: Date) -> Bool {
        guard failedAt != nil else { return false }
        return fetchedAt.map { now.timeIntervalSince($0) > 180 } ?? true
    }

    private var running: Task<Void, Never>?
    private var buoysAt: Date?

    /// Fetch everything now. A pull while the ticker is mid-refresh joins
    /// that refresh rather than doing nothing.
    func refresh() async {
        if let running {
            await running.value
            return
        }
        let t = Task { await fetch() }
        running = t
        await t.value
        running = nil
    }

    /// Each file gets a second try a second later (a watch on Bluetooth
    /// often misses one). The spots decide ok; the summary is only the pick,
    /// and the buoys only their pages (each shows its own age).
    private func fetch() async {
        loading = true
        defer { loading = false }
        var ok = true
        await withTaskGroup(of: (Spot, SpotFeed?).self) { group in
            for spot in Spot.allCases {
                group.addTask { [client] in
                    if let f = try? await client.spot(spot) { return (spot, f) }
                    try? await Task.sleep(for: .seconds(1))
                    return (spot, try? await client.spot(spot))
                }
            }
            // One change for all of them: each assignment redraws every page.
            var got = feeds
            for await (spot, feed) in group {
                if let feed { got[spot] = feed } else { ok = false }
            }
            feeds = got
        }
        if let s = try? await client.summary() {
            summary = s
        } else if let s = try? await client.summary() {
            summary = s
        }
        // Buoys report every 30-60 min: no need to fetch them every 30 s,
        // nor during a run (the radio is for the live track).
        if !recording, buoysAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true {
            if let b = try? await client.buoys() {
                buoys = b
                buoysAt = Date()
            }
        }
        if ok {
            fetchedAt = Date()
            failedAt = nil
            #if os(watchOS)
            // Fresh data in the app: bring the complications up to date too.
            // WidgetKit doesn't count reloads asked for while the app is open.
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        } else {
            failedAt = Date()
        }
    }

    /// Refresh now and every 30 s until stop(). Each tick also nudges the
    /// run outbox, in the background.
    func start() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                if self?.recording == true {
                    // During a run only the wind field reads this: every 5 min
                    // is plenty, and the radio is for the live track.
                    if self?.fetchedAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true { await self?.refresh() }
                } else {
                    Runs.shared.kick()
                    await self?.refresh()
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var recording: Bool {
        #if os(watchOS)
        Recorder.shared.phase == .running
        #else
        false
        #endif
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
    }

    // The phone refreshes only while something that shows these feeds is
    // on screen (the Conditions tab, the run screen): Dustin, 2026-12-27,
    // "if we're not looking at it, we don't need data from it". Each holds
    // while it shows; the app going inactive stops the ticker, and coming
    // back starts it again only if something still holds. The cached copies
    // are shown meanwhile, so a screen opens at once and then refreshes.
    private var holds = 0
    private var active = true

    func hold() {
        holds += 1
        if holds == 1, active { start() }
    }

    func release() {
        holds = max(0, holds - 1)
        if holds == 0 { stop() }
    }

    func phase(active: Bool) {
        self.active = active
        if active, holds > 0 { start() } else if !active { stop() }
    }
}
