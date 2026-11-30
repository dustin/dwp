import DwpFeed
import SwiftUI

/// The spots' feeds, refreshed when the app comes up and every minute
/// while it's on screen. A failed fetch keeps the last good one.
@MainActor
final class Store: ObservableObject {
    @Published var feeds: [Spot: SpotFeed] = [:]
    @Published var failed = false
    @Published var now = Date()

    private let client = FeedClient()
    private var ticker: Task<Void, Never>?

    /// The best bet first, else Kīhei first.
    var order: [Spot] {
        if feeds[.maliko]?.rating?.best == true && feeds[.kihei]?.rating?.best != true {
            return [.maliko, .kihei]
        }
        return [.kihei, .maliko]
    }

    func refresh() async {
        await withTaskGroup(of: (Spot, SpotFeed?).self) { group in
            for spot in Spot.allCases {
                group.addTask { [client] in (spot, try? await client.spot(spot)) }
            }
            var anyFailed = false
            for await (spot, feed) in group {
                if let feed { feeds[spot] = feed } else { anyFailed = true }
            }
            failed = anyFailed
        }
        now = Date()
        startTicking()
    }

    private func startTicking() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await self?.refresh()
            }
        }
    }
}
