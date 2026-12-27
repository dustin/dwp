import DwpFeed
import SwiftUI
import UserNotifications

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't (a spinner or
// warning sign at the top right, so the page doesn't move). GPX files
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
                        if case .done(let id) = recorder.phase { PhoneRunSummary(id: id) } else { PhoneRunView() }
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
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                    if p == .active {
                        Task { await runs.flush() }
                        uploads.kick()
                        EditQueue.shared.kick()  // edits made with no signal (#175)
                        LocalRuns.shared.start()  // the phone's own runs, and their checks (#176, #195)
                        RunChecks.shared.kick()
                        EditQueue.shared.refresh()  // and how the ones sent went
                        LiveAlerts.shared.refresh()  // a new push token, or a send still waiting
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
    @ObservedObject private var out = WhosOut.shared
    @ObservedObject private var alerts = LiveAlerts.shared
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
            ConditionsTab(record: record)
                .tabItem { Label("Conditions", systemImage: "sun.max") }
                .tag(PhoneTab.conditions)
            LiveTab(rider: following, record: record)
                .tabItem { Label("Live", systemImage: "person.2.wave.2") }
                .badge(out.liveCount ?? 0)
                .tag(PhoneTab.live)
            RunsTab(record: record)
                .tabItem { Label("Runs", systemImage: "water.waves") }
                .tag(PhoneTab.runs)
            YouView(start: $openUpload, record: record)
                .tabItem { Label("You", systemImage: "person.crop.circle") }
                .tag(PhoneTab.you)
        }
        // Counted every 60 s while the app is up (WhosOut.count, a tiny
        // request that never holds anything up), for the Live tab's badge.
        .task {
            while !Task.isCancelled {
                await out.count()
                try? await Task.sleep(for: .seconds(60))
            }
        }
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

/// Record a run: red, at the top right of every tab. To its left, the same
/// size on every tab so the button never moves: the Conditions tab's fetch
/// status (StatusBadge), an empty slot elsewhere.
struct RecordButton: View {
    let action: () -> Void
    var status: FetchStatus?

    var body: some View {
        HStack(spacing: 6) {
            if let status {
                StatusBadge(status: status)
            } else {
                Color.clear.frame(width: 22, height: 22)
            }
            Button(action: action) {
                Image(systemName: "record.circle.fill").font(.title2).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .red)
            }
            .accessibilityLabel("Record a run")
        }
    }

    func with(status: FetchStatus) -> RecordButton { RecordButton(action: action, status: status) }
}

/// Today's pick on top, then a picker for the spot (the pick's first) over
/// that spot's page.
struct ConditionsTab: View {
    @EnvironmentObject var store: Store
    let record: RecordButton
    /// The page under Today's pick: a spot's rawValue, or "buoys".
    @State private var picked: String?

    var body: some View {
        NavigationStack {
            // Ticks every 10 s so ages count up while the screen is on.
            TimelineView(.periodic(from: .now, by: 10)) { tl in
                let order = store.order(now: tl.date)
                let tab = picked ?? order[0].rawValue
                let pick = store.pick(now: tl.date)
                VStack(spacing: 8) {
                    PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [],
                             now: tl.date)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                        .padding(.horizontal)
                    // Surf alerts: the pick card names them; the spot page below lists its own.
                    Picker("Spot", selection: Binding(get: { tab }, set: { picked = $0 })) {
                        ForEach(order) { s in
                            Text(s.label).tag(s.rawValue)
                        }
                        Text("Buoys").tag("buoys")
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    Group {
                        if let spot = Spot(rawValue: tab) {
                            SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                                     status: FetchStatus(store: store, now: tl.date))
                        } else {
                            ScrollView { BuoyList(now: tl.date).padding(.horizontal, SpotPage.inset) }
                        }
                    }
                    // In a Task of its own: refresh() changes the store, the
                    // view redraws, and SwiftUI cancels .refreshable's own
                    // task, which cancels the fetches ("Can't update").
                    .refreshable { await Task { await store.refresh() }.value }
                }
            }
            .navigationTitle("Conditions")
            .screenName("conditions")
            .navigationBarTitleDisplayMode(.inline)
            // Updating / can't update: in the slot beside the record button,
            // so neither the page nor the button moves.
            .toolbar {
                // No clock here: the store's own changes (loading, done,
                // failed) redraw it, and a TimelineView in the toolbar didn't
                // go well.
                ToolbarItem(placement: .topBarTrailing) {
                    record.with(status: FetchStatus(store: store, now: .now))
                }
            }
        }
    }
}
