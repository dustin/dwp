import DwpFeed
import SwiftUI

// The iPhone companion: it carries the watch app so it can be installed from
// the phone, and shows the same spot pages as the watch (Shared/). Never a
// number without its age: it refreshes whenever it comes to the screen and
// every 30 s while there, and says when it's updating or can't.
@main
struct DwpPhoneApp: App {
    @StateObject private var store = Store()
    @StateObject private var runs = Runs.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneView()
                .environmentObject(store)
                .environmentObject(runs)
                .onAppear { store.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { store.start() } else { store.stop() }
                    if p == .active { Task { await runs.flush() } }
                }
        }
    }
}

/// Today's pick on top, then a picker for the spot (the pick's first) over
/// that spot's page.
struct PhoneView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var runs: Runs
    @State private var picked: Spot?
    @State private var account = false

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
                Button { account = true } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("Your name")
            }
            .sheet(isPresented: $account) {
                AccountView().padding().environmentObject(runs).presentationDetents([.medium])
            }
        }
    }
}
