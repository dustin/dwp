import DwpFeed
import DwpUI
import SwiftUI

/// Today's pick first, then one page per spot (the pick's first); swipe
/// sideways between them and scroll down a page for the rest.
/// A complication opens its own page: downwindpro://kihei, downwindpro://maliko
/// or downwindpro://pick (Widgets/WindWidgets.swift).
struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var recorder: Recorder
    @State private var page = "pick"

    var body: some View {
        switch recorder.phase {
        case .running, .saving: RunView()
        case .done(let id): RunSummaryView(id: id)
        case .idle: pages
        }
    }

    /// Conditions, then Start run (where the Action button lands), then you.
    private var pages: some View {
        // Ticks every 10 s so ages count up while the screen is on.
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            TabView(selection: $page) {
                let pick = store.pick(now: tl.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        StatusLine(status: FetchStatus(store: store, now: tl.date))
                        PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [],
                                 now: tl.date)
                        if let spot = pick?.spot, pick?.window != nil {
                            Divider()
                            RunCard(spot: spot, people: store.feeds[spot]?.people,
                                    suggest: pick?.window.map { FeedTime.clock($0.from) }, now: tl.date)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .tag("pick")
                ForEach(store.order(now: tl.date)) { spot in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                        .tag(spot.rawValue)
                }
                StartRunView()
                    .tag("run")
                ScrollView { AccountView().padding(.horizontal, 4) }
                    .tag("you")
            }
            .tabViewStyle(.page)
        }
        .onChange(of: recorder.wantsStart) { _, want in
            if want {
                page = "run"
                recorder.wantsStart = false
            }
        }
        .onAppear {
            if recorder.wantsStart {
                page = "run"
                recorder.wantsStart = false
            }
        }
        .onOpenURL { url in
            if let host = url.host, host == "pick" || host == "run" || Spot(rawValue: host) != nil { page = host }
        }
    }
}
