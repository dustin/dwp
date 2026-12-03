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

    /// Conditions, then you. Start run comes up over them (Action button, or the button under Today's pick).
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
                        AlertLines(alerts: pick?.spot.flatMap { store.feeds[$0]?.alerts(now: tl.date) } ?? [],
                                   now: tl.date)
                        if let spot = pick?.spot, pick?.window != nil {
                            Divider()
                            RunCard(spot: spot, people: store.feeds[spot]?.people,
                                    suggest: pick?.window.map { FeedTime.clock($0.from) }, now: tl.date)
                        }
                        Divider()
                        Button {
                            recorder.wantsStart = true // same sheet as the Action button
                        } label: {
                            Label("Start run", systemImage: "figure.surfing")
                        }
                        .tint(.green)
                    }
                    .padding(.horizontal, 4)
                }
                .tag("pick")
                WhosOutPage(active: page == "out")
                    .tag("out")
                ForEach(store.order(now: tl.date)) { spot in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                        .tag(spot.rawValue)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        AccountView()
                        RecentRuns()
                    }
                    .padding(.horizontal, 4)
                }
                    .tag("you")
            }
            .tabViewStyle(.page)
        }
        .sheet(isPresented: $recorder.wantsStart) {
            NavigationStack { StartRunView().navigationTitle("Start run") }
        }
        .onOpenURL { url in
            if url.host == "run" { recorder.wantsStart = true }
            if let host = url.host, host == "pick" || host == "out" || Spot(rawValue: host) != nil { page = host }
        }
    }
}
