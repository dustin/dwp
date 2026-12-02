import DwpFeed
import SwiftUI
import UserNotifications

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't. GPX files
// shared to it ("Open in Downwind Pro") upload as runs (Uploads.swift).
@main
struct DwpPhoneApp: App {
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @StateObject private var uploads = Uploads.shared
    @Environment(\.scenePhase) private var phase

    init() {
        UNUserNotificationCenter.current().delegate = NotificationRelay.shared
        Pairing.shared.start() // hear the paired watch's id and vouch for it
    }

    var body: some Scene {
        WindowGroup {
            PhoneView()
                .environmentObject(store)
                .environmentObject(runs)
                .environmentObject(uploads)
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
    @State private var picked: Spot?
    @State private var sheet: PhoneSheet?

    enum PhoneSheet: Identifiable {
        case you(String?), share(SharedFile)

        var id: String {
            switch self {
            case .you(let id): return "you-\(id ?? "")"
            case .share(let f): return "share-\(f.id)"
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
                    Picker("Spot", selection: Binding(get: { spot }, set: { picked = $0 })) {
                        ForEach(order) { s in
                            Text(s.label).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                        .refreshable { await store.refresh() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button { sheet = .you(nil) } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("You and your uploads")
            }
            .sheet(item: $sheet) { s in
                switch s {
                case .you(let start):
                    YouView(start: start).environmentObject(runs).environmentObject(uploads)
                case .share(let file):
                    ShareSheet(file: file).environmentObject(runs).environmentObject(uploads)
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
