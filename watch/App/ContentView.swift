import DwpFeed
import DwpUI
import SwiftUI

/// Today's pick first, then one page per spot (the pick's first); swipe
/// sideways between them and scroll down a page for the rest.
struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        // Ticks every 10 s so ages count up while the screen is on.
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            TabView {
                let pick = store.pick(now: tl.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        StatusLine(status: FetchStatus(store: store, now: tl.date))
                        PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [],
                                 now: tl.date)
                    }
                    .padding(.horizontal, 4)
                }
                ForEach(store.order(now: tl.date)) { spot in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                }
            }
            .tabViewStyle(.page)
        }
    }
}
