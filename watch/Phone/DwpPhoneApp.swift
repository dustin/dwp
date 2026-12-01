import DwpFeed
import SwiftUI

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't.
@main
struct DwpPhoneApp: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneView()
                .environmentObject(store)
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                }
        }
    }
}

/// A picker for the spot (best bet first) over that spot's page.
struct PhoneView: View {
    @EnvironmentObject var store: Store
    @State private var picked: Spot?

    var body: some View {
        NavigationStack {
            // Ticks every 10 s so ages count up while the screen is on.
            TimelineView(.periodic(from: .now, by: 10)) { tl in
                let spot = picked ?? store.order[0]
                VStack(spacing: 0) {
                    Picker("Spot", selection: Binding(get: { spot }, set: { picked = $0 })) {
                        ForEach(store.order) { s in
                            Text(label(s)).tag(s)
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
        }
    }

    func label(_ s: Spot) -> String {
        store.feeds[s]?.rating?.best == true ? "\(s.label) ★" : s.label
    }
}
