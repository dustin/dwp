import DwpFeed
import DwpUI
import SwiftUI

/// One page per spot, best bet first; swipe sideways between them and
/// scroll down a page for its forecast.
struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        // Ticks every 10 s so ages count up while the screen is on.
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            TabView {
                ForEach(store.order) { spot in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                }
            }
            .tabViewStyle(.page)
        }
    }
}
