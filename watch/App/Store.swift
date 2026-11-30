import DwpFeed
import SwiftUI

/// The spots' feeds. Refreshed whenever the app comes to the screen and every
/// 30 s while it's there; a failed fetch keeps the last good one and says so.
/// The views never show a number without its age.
@MainActor
final class Store: ObservableObject {
    @Published var feeds: [Spot: SpotFeed] = [:]
    @Published var loading = false
    @Published var failedAt: Date?
    /// When the feeds were last fetched successfully.
    @Published var fetchedAt: Date?

    private let client = FeedClient()
    private var ticker: Task<Void, Never>?

    /// The best bet first, else Kīhei first.
    var order: [Spot] {
        if feeds[.maliko]?.rating?.best == true && feeds[.kihei]?.rating?.best != true {
            return [.maliko, .kihei]
        }
        return [.kihei, .maliko]
    }

    /// True when what's on screen may be behind: never fetched, or the last
    /// fetch is over a minute old (the app was off screen).
    func behind(now: Date) -> Bool {
        guard let f = fetchedAt else { return true }
        return now.timeIntervalSince(f) > 60
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var ok = true
        await withTaskGroup(of: (Spot, SpotFeed?).self) { group in
            for spot in Spot.allCases {
                group.addTask { [client] in (spot, try? await client.spot(spot)) }
            }
            for await (spot, feed) in group {
                if let feed { feeds[spot] = feed } else { ok = false }
            }
        }
        if ok { fetchedAt = Date(); failedAt = nil } else { failedAt = Date() }
    }

    /// Refresh now and every 30 s until stop().
    func start() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
    }
}
