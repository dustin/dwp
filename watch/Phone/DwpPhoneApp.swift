import DwpFeed
import SwiftUI
import UserNotifications

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't. GPX files
// shared to it ("Open in Downwind Pro") upload as runs (Uploads.swift). It
// records runs too (Recorder.swift, RunScreens.swift), and shows who's out.
@main
struct DwpPhoneApp: App {
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @StateObject private var uploads = Uploads.shared
    @StateObject private var recorder = Recorder.shared
    @StateObject private var live = LiveSender.shared
    @Environment(\.scenePhase) private var phase

    init() {
        UNUserNotificationCenter.current().delegate = NotificationRelay.shared
        Pairing.shared.start() // hear the paired watch's id and vouch for it
        Recorder.shared.resume() // a run the app was ended in the middle of carries on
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
                        // Fresh gear for the watch's start screen (Pairing.sendToWatch).
                        if let a = runs.log.account, a.status == "linked", let rider = a.name {
                            GearStore.shared.load(rider: rider)
                        }
                    }
                    if p == .background { uploads.scheduleRefresh() }
                }
        }
        .backgroundTask(.appRefresh(Uploads.refreshTask)) {
            await Uploads.shared.step()
        }
    }
}

/// Today's pick on top, then a picker for the spot (the pick's first) over
/// that spot's page.
struct PhoneView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var live: LiveSender
    @State private var picked: Spot?
    @State private var sheet: PhoneSheet?

    enum PhoneSheet: Identifiable {
        case you(String?), share(SharedFile), start, out

        var id: String {
            switch self {
            case .you(let id): return "you-\(id ?? "")"
            case .share(let f): return "share-\(f.id)"
            case .start: return "start"
            case .out: return "out"
            }
        }
    }


    /// Show an upload a notification was tapped for.
    private func open(_ id: String?) {
        guard let id else { return }
        sheet = .you(id)
        uploads.opened = nil
    }

    var body: some View {
        NavigationStack {
            // Ticks every 10 s so ages count up while the screen is on.
            TimelineView(.periodic(from: .now, by: 10)) { tl in
                let order = store.order(now: tl.date)
                let spot = picked ?? order[0]
                let pick = store.pick(now: tl.date)
                VStack(spacing: 8) {
                    PickView(pick: pick, hours: pick?.spot.flatMap { store.feeds[$0]?.forecast?.hours } ?? [],
                             now: tl.date)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                        .padding(.horizontal)
                    AlertLines(alerts: pick?.spot.flatMap { store.feeds[$0]?.alerts(now: tl.date) } ?? [], now: tl.date)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                    Picker("Spot", selection: Binding(get: { spot }, set: { picked = $0 })) {
                        ForEach(order) { s in
                            Text(s.label).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                        // In a Task of its own: refresh() changes the store, the
                        // view redraws, and SwiftUI cancels .refreshable's own
                        // task, which cancels the fetches ("Can't update").
                        .refreshable { await Task { await store.refresh() }.value }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button { sheet = .out } label: { Image(systemName: "person.2.wave.2") }
                    .accessibilityLabel("Live map")
                Button { sheet = .start } label: { Image(systemName: "record.circle") }
                    .accessibilityLabel("Record a run")
                Button { sheet = .you(nil) } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("You and your uploads")
            }
            .sheet(item: $sheet) { s in
                switch s {
                case .you(let start):
                    YouView(start: start).environmentObject(runs).environmentObject(uploads)
                case .share(let file):
                    ShareSheet(file: file).environmentObject(runs).environmentObject(uploads)
                case .start:
                    StartRunSheet().environmentObject(recorder)
                case .out:
                    NavigationStack { LiveMapView() }
                }
            }
            .onOpenURL { url in
                if url.isFileURL, let file = SharedFile.read(url) { sheet = .share(file) }
            }
            .onChange(of: uploads.opened) { _, id in open(id) }
            .onAppear { open(uploads.opened) }  // launched by tapping a notification
        }
    }
}
