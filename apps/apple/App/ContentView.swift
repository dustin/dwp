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
    /// Each page keeps its own 10 s clock (ages count up while the screen is
    /// on): one clock around the whole TabView rebuilt every page each tick,
    /// mid-swipe too.
    private var pages: some View {
        TabView(selection: $page) {
            TimelineView(.periodic(from: .now, by: 10)) { tl in pickPage(tl.date) }
                .tag("pick")
                .accessibilityElement(children: .contain).accessibilityIdentifier("page-pick")
            WhosOutPage(page: $page)  // a binding: reading `page` here would redraw every page on each swipe
                .tag("out")
                .accessibilityElement(children: .contain).accessibilityIdentifier("page-out")
            ForEach(store.order(now: Date())) { spot in
                TimelineView(.periodic(from: .now, by: 10)) { tl in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                }
                .tag(spot.rawValue)
                .accessibilityElement(children: .contain).accessibilityIdentifier("page-\(spot.rawValue)")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    AccountView()
                    RunAlertsStatus()
                    RecentRuns()
                }
                .padding(.horizontal, 4)
            }
            .tag("you")
            .accessibilityElement(children: .contain).accessibilityIdentifier("page-you")
        }
        .tabViewStyle(.page)
        .sheet(isPresented: $recorder.wantsStart) {
            NavigationStack { StartRunView().navigationTitle("Start run") }
        }
        .task { await autoSwipe() }
        .onReceive(WatchNotifications.opened.$page) { p in
            guard let p else { return }
            page = p
            WatchNotifications.opened.page = nil
        }
        .onOpenURL { url in
            if url.host == "run" { recorder.wantsStart = true }
            if let host = url.host, host == "pick" || host == "out" || Spot(rawValue: host) != nil { page = host }
        }
    }

    /// For apps/apple/profile: DWP_AUTOSWIPE=<rounds> in the environment pages
    /// across every page and back, animated like a swipe, once a second.
    /// Instruments launches the app and records it doing that, no test runner
    /// needed (attaching to a test-launched app gave no symbols).
    private func autoSwipe() async {
        guard let rounds = ProcessInfo.processInfo.environment["DWP_AUTOSWIPE"].flatMap(Int.init) else { return }
        try? await Task.sleep(for: .seconds(4))
        let order = ["pick", "out"] + store.order(now: Date()).map(\.rawValue) + ["you"]
        for _ in 0..<rounds {
            for p in order.dropFirst() + order.reversed().dropFirst() {
                withAnimation { page = p }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func pickPage(_ now: Date) -> some View {
        let pick = store.pick(now: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                StatusLine(status: FetchStatus(store: store, now: now))
                PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [], now: now)
                AlertLines(alerts: pick?.spot.flatMap { store.feeds[$0]?.alerts(now: now) } ?? [], now: now)
                if let spot = pick?.spot, pick?.window != nil {
                    Divider()
                    RunCard(spot: spot, people: store.feeds[spot]?.people,
                            suggest: pick?.window.map { FeedTime.clock($0.from) }, now: now)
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
    }
}

/// Whether this watch gets live run alerts on its own (the phone's Notify
/// me settings), and if not, why.
private struct RunAlertsStatus: View {
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        if alerts.prefs.on || alerts.status != "off" {
            Text("Run alerts: \(alerts.status)").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
