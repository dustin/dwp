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
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    init() {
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

/// Today's pick on top, then a picker for the spot (the pick's first) over
/// that spot's page.
struct PhoneView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var runs: Runs
    @EnvironmentObject var uploads: Uploads
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var live: LiveSender
    /// The tab under Today's pick: a spot's rawValue, or "buoys".
    @State private var picked: String?
    @State private var sheet: PhoneSheet?

    enum PhoneSheet: Identifiable {
        case you(String?), share(SharedFile), start, out, follow(String)

        var id: String {
            switch self {
            case .you(let id): return "you-\(id ?? "")"
            case .share(let f): return "share-\(f.id)"
            case .start: return "start"
            case .out: return "out"
            case .follow(let rider): return "follow-\(rider)"
            }
        }
    }


    @ObservedObject private var alerts = LiveAlerts.shared
    @ObservedObject private var exporter = DataExport.shared
    /// The live map on an iPad: full screen, not a sheet in the middle.
    @State private var cover: PhoneSheet?

    private func live(_ s: PhoneSheet) {
        if UIDevice.current.userInterfaceIdiom == .pad { cover = s } else { sheet = s }
    }

    /// The live map on the rider a live run notification was tapped for.
    private func follow(_ rider: String?) {
        guard let rider else { return }
        live(.follow(rider))
        alerts.opened = nil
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LiveButton { live(.out) }
                Button { sheet = .start } label: { Image(systemName: "record.circle") }
                    .foregroundStyle(.red)
                    .accessibilityLabel("Record a run")
                Button { sheet = .you(nil) } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("You and your uploads")
            }
            .fullScreenCover(item: $cover) { s in
                if case .follow(let rider) = s { LiveSheet(rider: rider) } else { LiveSheet() }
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
                    LiveSheet()
                case .follow(let rider):
                    LiveSheet(rider: rider)
                }
            }
            .onOpenURL { url in
                if url.isFileURL, let file = SharedFile.read(url) { sheet = .share(file) }
            }
            .onChange(of: uploads.opened) { _, id in open(id) }
            .onAppear { open(uploads.opened) }  // launched by tapping a notification
            .onChange(of: alerts.opened) { _, r in follow(r) }
            .onAppear { follow(alerts.opened) }
            .onChange(of: exporter.opened) { _, o in if o { sheet = .you(nil); exporter.opened = false } }
            .onAppear { if exporter.opened { sheet = .you(nil); exporter.opened = false } }
        }
    }
}

/// The live map's toolbar button: lit, with how many, while riders are out.
/// Counted every 60 s while the screen is up (WhosOut.count, a tiny request
/// that never holds anything up); unknown or old: the plain icon.
private struct LiveButton: View {
    @ObservedObject private var out = WhosOut.shared
    let open: () -> Void

    var body: some View {
        let n = out.liveCount ?? 0
        Button(action: open) {
            Image(systemName: n > 0 ? "person.2.wave.2.fill" : "person.2.wave.2")
                .foregroundStyle(n > 0 ? Color.green : Color.accentColor)
                .overlay(alignment: .topTrailing) {
                    if n > 0 {
                        Text("\(n)").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 4).background(Capsule().fill(Color.green))
                            .offset(x: 8, y: -6)
                    }
                }
        }
        .accessibilityLabel(n > 0 ? "Live map, \(n) out now" : "Live map")
        .task {
            while !Task.isCancelled {
                await out.count()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}
