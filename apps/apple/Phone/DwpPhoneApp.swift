import DwpFeed
import SwiftUI
import UserNotifications

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't (a spinner or
// warning sign at the top left, so the page doesn't move). GPX files
// shared to it ("Open in Downwind Pro") upload as runs (Uploads.swift). It
// records runs too (Recorder.swift, RunScreens.swift), and shows who's out.
@main
struct DwpPhoneApp: App {
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @StateObject private var uploads = Uploads.shared
    @StateObject private var recorder = Recorder.shared
    @StateObject private var live = LiveSender.shared
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    init() {
        Heartbeat.start()  // apps/apple/test's launch check only
        Timing.startApp()  // per-screen timing only (apps/apple/timing), before Walk.start
        Walk.start()  // the navigation walk only (PhoneUITests/WalkTests.swift)
        UNUserNotificationCenter.current().delegate = NotificationRelay.shared
        Pairing.shared.start() // hear the paired watch's id and vouch for it
        // A run the app was ended in the middle of carries on; after the first
        // frame, not before it.
        Task { @MainActor in Recorder.shared.resume() }
    }

    var body: some Scene {
        WindowGroup {
            // While recording, the run screen covers everything (then its
            // summary until Done); sheets still show over it.
            ZStack {
                PhoneView()
                if recorder.phase != .idle {
                    Group {
                        if case .done(let id) = recorder.phase { PhoneRunSummary(id: id) } else { PhoneRunView().holdsFeeds() }
                    }
                    .background(Color(.systemBackground).ignoresSafeArea())
                }
            }
                .modifier(TestFrame())
                .environmentObject(store)
                .environmentObject(runs)
                .environmentObject(uploads)
                .environmentObject(recorder)
                .environmentObject(live)
                .onChange(of: phase) { _, p in
                    store.phase(active: p == .active)  // refreshes only while Conditions or a run shows
                    if p == .active {
                        Task { await runs.flush() }
                        uploads.kick()
                        EditQueue.shared.kick()  // edits made with no signal (#175)
                        LocalRuns.shared.start()  // the phone's own runs, and their checks (#176, #195)
                        RunChecks.shared.kick()
                        EditQueue.shared.refresh()  // and how the ones sent went
                        LiveAlerts.shared.refresh()  // a new push token, or a send still waiting
                        Task { await WhosOut.shared.count() }  // the Live tab's badge
                        // Fresh gear for the watch's start screen (Pairing.sendToWatch).
                        if let a = runs.log.account, a.status == "linked", let rider = a.name {
                            GearStore.shared.load(rider: rider)
                            HealthExtras.shared.start()  // Health extras for recent workouts
                        }
                    }
                    if p == .background { uploads.scheduleRefresh() }
                }
        }
        .backgroundTask(.appRefresh(Uploads.refreshTask)) {
            await Uploads.shared.step()
            await HealthExtras.shared.step()
        }
    }
}

/// The app's four tabs (dwp #103): Conditions (today's pick over the spot
/// pages), Live (the live map), Runs (the rider's runs) and You (account,
/// screens, uploads, Health). Record is a red button at the top of every tab.
struct PhoneView: View {
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @EnvironmentObject var recorder: Recorder
    @ObservedObject private var alerts = LiveAlerts.shared
    @ObservedObject private var liveCount = LiveCount.shared
    @ObservedObject private var exporter = DataExport.shared
    @State private var tab: PhoneTab = .conditions
    @State private var sheet: PhoneSheet?
    /// The rider a tapped live notification is for: the Live tab centers on them.
    @State private var following: String?
    /// The upload a tapped notification is for: the You tab opens it.
    @State private var openUpload: String?

    enum PhoneTab: Hashable { case conditions, live, runs, you }

    enum PhoneSheet: Identifiable {
        case share(SharedFile), start

        var id: String {
            switch self {
            case .share(let f): return "share-\(f.id)"
            case .start: return "start"
            }
        }
    }

    /// The live map on the rider a live run notification was tapped for.
    private func follow(_ rider: String?) {
        guard let rider else { return }
        following = rider
        tab = .live
        alerts.opened = nil
    }

    /// Show an upload a notification was tapped for.
    private func open(_ id: String?) {
        guard let id else { return }
        openUpload = id
        tab = .you
        uploads.opened = nil
    }

    var body: some View {
        let record = RecordButton { sheet = .start }
        TabView(selection: $tab) {
            ConditionsTab(record: record).holdsFeeds()
                .tabItem { Label("Conditions", systemImage: "sun.max") }
                .tag(PhoneTab.conditions)
            LiveTab(rider: following, record: record)
                .tabItem { Label("Live", systemImage: "person.2.wave.2") }
                .badge(liveCount.n ?? 0)
                .tag(PhoneTab.live)
            RunsTab(record: record)
                .tabItem { Label("Runs", systemImage: "water.waves") }
                .tag(PhoneTab.runs)
            YouView(start: $openUpload, record: record)
                .tabItem { Label("You", systemImage: "person.crop.circle") }
                .tag(PhoneTab.you)
        }
        // The Live tab's badge: counted on each tab switch (and when the app
        // comes to the front, or a live notification arrives), never on a
        // timer: it used to ask every 60 s whatever showed.
        .onChange(of: tab) { _, _ in Task { await WhosOut.shared.count() } }
        .sheet(item: $sheet) { s in
            switch s {
            case .share(let file):
                ShareSheet(file: file).environmentObject(runs).environmentObject(uploads)
            case .start:
                StartRunSheet().environmentObject(recorder)
            }
        }
        .onOpenURL { url in
            if url.isFileURL, let file = SharedFile.read(url) { sheet = .share(file) }
        }
        .onChange(of: uploads.opened) { _, id in open(id) }
        .onAppear { open(uploads.opened) }  // launched by tapping a notification
        .onChange(of: alerts.opened) { _, r in follow(r) }
        .onAppear { follow(alerts.opened) }
        .onChange(of: exporter.opened) { _, o in if o { tab = .you; exporter.opened = false } }
        .onAppear { if exporter.opened { tab = .you; exporter.opened = false } }
    }
}

/// Record a run: red, at the top right of every tab, alone in its toolbar
/// item so nothing beside it can move it.
struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "record.circle.fill").font(.title2).symbolRenderingMode(.palette)
                .foregroundStyle(.white, .red)
        }
        .accessibilityLabel("Record a run")
    }
}

/// One scroll view: Today's pick, then the spot picker, then that spot's
/// page. Once the picker scrolls under the title a copy of it stays there.
/// Picking a spot, or tapping the one showing, scrolls to the picker:
/// Today's pick is out of the way when digging into a spot.
struct ConditionsTab: View {
    @EnvironmentObject var store: Store
    let record: RecordButton
    /// The page under Today's pick: a spot's rawValue, or "buoys".
    @State private var picked: String?
    /// Bumped by every tap on the spot picker, so tapping the spot that's
    /// already showing also goes back to its top.
    @State private var taps = 0
    /// The picker has scrolled under the title: show the pinned copy.
    @State private var pinned = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                // Ticks every 10 s so ages count up while the screen is on.
                TimelineView(.periodic(from: .now, by: 10)) { tl in
                    let order = store.order(now: tl.date)
                    let tab = picked ?? order[0].rawValue
                    let pick = store.pick(now: tl.date)
                    ScrollView {
                        // Not lazy: scrolling to the picker needs the real
                        // heights above it, not estimates.
                        VStack(alignment: .leading, spacing: 8) {
                            PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [],
                                     now: tl.date)
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                                .padding(.horizontal)
                                .padding(.top, 8)
                            spotPicker(order: order, tab: tab)
                                .id(Self.pickerAnchor)
                                .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < 0 } action: { pinned = $0 }
                            Group {
                                if let spot = Spot(rawValue: tab) {
                                    SpotContent(spot: spot, feed: store.feeds[spot], now: tl.date,
                                                status: FetchStatus(store: store, now: tl.date))
                                } else {
                                    BuoyList(now: tl.date)
                                }
                            }
                            .padding(.horizontal, SpotPage.inset)
                            // A new page per spot, so nothing carries over from the last one.
                            .id(tab)
                        }
                    }
                    // An overlay, not an inset, so nothing in the page moves
                    // when it shows.
                    .overlay(alignment: .top) {
                        if pinned { spotPicker(order: order, tab: tab) }
                    }
                    // In a Task of its own: refresh() changes the store, the
                    // view redraws, and SwiftUI cancels .refreshable's own
                    // task, which cancels the fetches ("Can't update").
                    .refreshable { await Task { await store.refresh() }.value }
                    // Updating / can't update: top left, its own toolbar item, so
                    // neither the page nor the record button moves.
                    .fetchStatus(FetchStatus(store: store, now: tl.date))
                }
                // Picking a spot or tapping the one showing: after the
                // picked page is in place, scroll to the picker.
                .onChange(of: taps) { _, _ in toPicker(proxy) }
                .onChange(of: picked) { _, _ in toPicker(proxy) }
            }
            // Here, not inside the page below: that page is replaced on
            // every spot switch and picker tap.
            .conditionsRoutes()
            .navigationTitle("Conditions")
            .screenName("conditions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { record } }
        }
    }

    static let pickerAnchor = "spot-picker"

    /// The spot picker, in the page and pinned under the title.
    func spotPicker(order: [Spot], tab: String) -> some View {
        // Surf alerts: the pick card names them; the spot page below lists its own.
        Picker("Spot", selection: Binding(get: { tab }, set: { picked = $0 })) {
            ForEach(order) { s in
                Text(s.label).tag(s.rawValue)
            }
            Text("Buoys").tag("buoys")
        }
        .pickerStyle(.segmented)
        .simultaneousGesture(TapGesture().onEnded { taps += 1 })
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    func toPicker(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(Self.pickerAnchor, anchor: .top) }
    }
}

/// While this shows, the spot feeds refresh (Store.hold): the Conditions
/// tab and the run screen. Nothing else on the phone reads them.
private struct HoldsFeeds: ViewModifier {
    @EnvironmentObject var store: Store
    @State private var held = false

    func body(content: Content) -> some View {
        content
            .onAppear { if !held { held = true; store.hold() } }
            .onDisappear { if held { held = false; store.release() } }
    }
}

extension View {
    func holdsFeeds() -> some View { modifier(HoldsFeeds()) }
}
