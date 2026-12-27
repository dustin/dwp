import DwpFeed
import DwpUI
import SwiftUI

/// Three pages to swipe between: today's pick, who's out, you. The pick
/// page ends with Conditions (the spots, each opening its page) and Buoys
/// (every buoy, each opening its page), so the spots and buoys don't each
/// cost a swipe page (dwp #87).
/// A complication opens its spot's page over the pick: downwindpro://kihei,
/// downwindpro://maliko, or downwindpro://pick (Widgets/WindWidgets.swift).
struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var recorder: Recorder
    @State private var page = "pick"
    /// What's open over the pick page.
    @State private var path: [Route] = []

    enum Route: Hashable {
        case conditions, buoys
        case spot(Spot)
    }

    var body: some View {
        switch recorder.phase {
        case .running, .saving: RunView()
        case .done(let id): RunSummaryView(id: id)
        case .idle: pages
        }
    }

    /// Pick (with Conditions and Buoys under it), who's out, you. Start run
    /// comes up over them (Action button, or the button under Today's pick).
    /// Each page keeps its own 10 s clock (ages count up while the screen is
    /// on): one clock around the whole TabView rebuilt every page each tick,
    /// mid-swipe too.
    private var pages: some View {
        TabView(selection: $page) {
            NavigationStack(path: $path) {
                TimelineView(.periodic(from: .now, by: 10)) { tl in pickPage(tl.date) }
                    .navigationDestination(for: Route.self) { destination($0) }
            }
                .tag("pick")
                .accessibilityElement(children: .contain).accessibilityIdentifier("page-pick")
            WhosOutPage(page: $page)  // a binding: reading `page` here would redraw every page on each swipe
                .tag("out")
                .accessibilityElement(children: .contain).accessibilityIdentifier("page-out")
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
            open(p)
            WatchNotifications.opened.page = nil
        }
        .onOpenURL { url in
            if url.host == "run" { recorder.wantsStart = true }
            if let host = url.host { open(host) }
        }
    }

    /// For apps/apple/profile: DWP_AUTOSWIPE=<rounds> in the environment pages
    /// across every page and back, animated like a swipe, once a second.
    /// Instruments launches the app and records it doing that, no test runner
    /// needed (attaching to a test-launched app gave no symbols).
    private func autoSwipe() async {
        guard let rounds = ProcessInfo.processInfo.environment["DWP_AUTOSWIPE"].flatMap(Int.init) else { return }
        try? await Task.sleep(for: .seconds(4))
        let order = ["pick", "out", "you"]
        for _ in 0..<rounds {
            for p in order.dropFirst() + order.reversed().dropFirst() {
                withAnimation { page = p }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// "pick", "out", or a spot (its page, over the pick).
    private func open(_ p: String) {
        if let spot = Spot(rawValue: p) {
            page = "pick"
            path = [.spot(spot)]
        } else if p == "pick" || p == "out" {
            page = p
            if p == "pick" { path = [] }
        }
    }

    @ViewBuilder
    private func destination(_ r: Route) -> some View {
        switch r {
        case .conditions:
            ConditionsList()
        case .buoys:
            BuoysScreen()
        case .spot(let spot):
            TimelineView(.periodic(from: .now, by: 10)) { tl in
                SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                         status: FetchStatus(store: store, now: tl.date))
                    .fetchStatus(FetchStatus(store: store, now: tl.date))
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("page-\(spot.rawValue)")
        }
    }

    @ViewBuilder
    private func pickPage(_ now: Date) -> some View {
        let pick = store.pick(now: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [], now: now)
                AlertLines(alerts: pick?.spot.flatMap { store.feeds[$0]?.alerts(now: now) } ?? [], now: now)
                if let spot = pick?.spot, pick?.window != nil {
                    Divider()
                    RunCard(spot: spot, counts: store.feeds[spot]?.counts,
                            suggest: pick?.window.map { FeedTime.clock($0.from) }, now: now)
                }
                Divider()
                Button {
                    recorder.wantsStart = true // same sheet as the Action button
                } label: {
                    Label("Start run", systemImage: "figure.surfing")
                }
                .tint(.green)
                NavigationLink(value: Route.conditions) {
                    MenuRow(title: "Conditions", detail: conditionsLine(now))
                }
                .accessibilityIdentifier("open-conditions")
                NavigationLink(value: Route.buoys) {
                    MenuRow(title: "Buoys", detail: buoysLine(now))
                }
                .accessibilityIdentifier("open-buoys")
            }
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .padding(.horizontal, 4)
        }
        .fetchStatus(FetchStatus(store: store, now: now))
    }
}

extension ContentView {
    /// "Kīhei 18 kn · Maliko 22 kn", fresh readings only.
    func conditionsLine(_ now: Date) -> String {
        store.order(now: now).compactMap { spot in
            guard let lead = store.feeds[spot]?.lead, Freshness(stamp: lead.stamp, now: now) != .gone else { return nil }
            return "\(spot.label) \(kn(lead.avg))\u{00A0}kn"
        }.joined(separator: " · ")
    }

    /// The first live buoy's dominant swell and trend: "Waimea Bay 8.9 ft 14 s NW ↓".
    func buoysLine(_ now: Date) -> String {
        guard let b = store.buoys?.buoys.first(where: { !$0.isOffline(now: now) }) else { return "" }
        return [b.label, BuoyText.line(b.heightFt, b.period, nil), b.dir.map(Compass.name), b.swellTrend?.arrow]
            .compactMap { $0 }.joined(separator: " ")
    }
}

/// A button on the pick page that opens a list: title, a one-line peek, ›.
/// The peek stays on one line (shrinking a little before it truncates) and
/// the chevron gets its own column, so nothing runs into the rounded ends.
private struct MenuRow: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                if !detail.isEmpty {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }
}

/// The spots, the pick's first: each its lead reading, age and rating,
/// opening its page.
private struct ConditionsList: View {
    @EnvironmentObject var store: Store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            let now = tl.date
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.order(now: now)) { spot in
                        NavigationLink(value: ContentView.Route.spot(spot)) {
                            row(spot, now: now)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .fetchStatus(FetchStatus(store: store, now: now))
        }
        .navigationTitle("Conditions")
    }

    private func row(_ spot: Spot, now: Date) -> some View {
        let feed = store.feeds[spot]
        let lead = feed?.lead.flatMap { s -> Station? in Freshness(stamp: s.stamp, now: now) == .gone ? nil : s }
        return VStack(alignment: .leading, spacing: 1) {
            Text(spot.label).font(.headline)
            if let lead {
                HStack(spacing: 4) {
                    Text("\(kn(lead.avg)) kn").foregroundStyle(classColor(lead.windClass))
                    if let d = lead.dir { Text("\(Compass.name(d)) \(d)°") }
                    Text("· \(Freshness.ago(lead.stamp, now: now))").font(.caption2).foregroundStyle(.secondary)
                }
                .font(.footnote)
            } else {
                Text("No reading in the last hour").font(.caption2).foregroundStyle(.secondary)
            }
            if let r = feed?.rating {
                Text("Rating \(r.score)/10").font(.caption2).foregroundStyle(.secondary)
            }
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
