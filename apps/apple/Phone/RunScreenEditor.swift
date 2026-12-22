import DwpFeed
import SwiftUI

/// The watch's run screen setup, kept on the phone and sent to the watch
/// (Pairing.sendToWatch) whenever it changes.
@MainActor
final class RunScreenStore: ObservableObject {
    static let shared = RunScreenStore()

    @Published var screen: RunScreen {
        didSet {
            if let data = try? JSONEncoder().encode(screen) { UserDefaults.standard.set(data, forKey: "run-screen") }
            Pairing.shared.sendToWatch()
        }
    }

    init() {
        screen = UserDefaults.standard.data(forKey: "run-screen")
            .flatMap { try? JSONDecoder().decode(RunScreen.self, from: $0) } ?? .standard
    }
}

/// Pages, each a layout with a field (and units) per slot, like a watch
/// face's complications.
struct RunScreenEditor: View {
    @ObservedObject private var store = RunScreenStore.shared

    var body: some View {
        Form {
            ForEach($store.screen.pages) { $page in
                Section {
                    WatchPreview(page: page, units: store.screen.showUnits)
                        .environment(\.hrZoneColors, store.screen.hrZoneColors)
                    // Layout and slots change in one go, so nothing ever draws
                    // a layout with too few slots.
                    Picker("Layout", selection: Binding(get: { page.layout }, set: { l in
                        var p = page
                        p.layout = l
                        p.fit()
                        page = p
                    })) {
                        ForEach(PageLayout.allCases) { Text($0.label).tag($0) }
                    }
                    ForEach($page.slots) { $slot in
                        SlotRow(slot: $slot, big: page.layout == .one || ((page.layout == .three || page.layout == .hero) && slot.id == page.slots.first?.id))
                    }
                } header: {
                    Text("Page \((store.screen.pages.firstIndex { $0.id == page.id } ?? 0) + 1)")
                } footer: {
                    if store.screen.pages.count > 1 {
                        Button("Remove this page", role: .destructive) {
                            store.screen.pages.removeAll { $0.id == page.id }
                        }
                    }
                }
            }
            Section {
                Button("Add a page") { store.screen.pages.append(RunPage(.one, [.speed])) }
                    .disabled(store.screen.pages.count >= 5)
            }
            Section {
                Toggle("Tap on each new 5-minute max", isOn: $store.screen.maxHaptic)
                Toggle("Show units (km/h, bpm…)", isOn: $store.screen.showUnits)
                Toggle("Color heart rate by zone", isOn: $store.screen.hrZoneColors)
                Toggle("Ask to stop once ashore", isOn: $store.screen.askOnLand)
                Button("Back to the standard pages") { store.screen = .standard }
            } footer: {
                Text("Swipe between pages on the watch. Changes go to the watch the next time it's in range.")
            }
        }
        .navigationTitle("Run screen")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SlotRow: View {
    @Binding var slot: Slot
    var big: Bool
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        VStack(alignment: .leading) {
            Picker(big ? "Big slot" : "Slot", selection: $slot.field) {
                ForEach(Field.allCases) { Text($0.label).tag($0) }
            }
            if slot.field.isSpeed {
                Picker("Units", selection: Binding(get: { slot.speed ?? .kmh }, set: { slot.speed = $0 })) {
                    ForEach(SpeedUnit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } else if slot.field == .distance {
                Picker("Units", selection: Binding(get: { slot.distance ?? .km }, set: { slot.distance = $0 })) {
                    ForEach(DistanceUnit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } else if slot.field == .rider {
                Picker("Who", selection: Binding(get: { slot.rider ?? "" }, set: { slot.rider = $0.isEmpty ? nil : $0 })) {
                    Text("Pick a rider").tag("")
                    ForEach(riders, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .onAppear { LiveAlerts.shared.loadRiders() }
            }
        }
    }

    /// Known riders, those with a color, and whoever the slot has now.
    private var riders: [String] {
        Array(Set(alerts.riders.map { $0.lowercased() } + RiderColorsStore.shared.raw.keys
                  + [slot.rider].compactMap { $0 })).sorted()
    }
}

/// The page as the watch draws it, with made-up values (RunNow.sample), in
/// a 49 mm watch's screen (205 × 251 pt; the top strip is watchOS's time).
private struct WatchPreview: View {
    let page: RunPage
    var units = true

    var body: some View {
        VStack(spacing: 0) {
            Text(Date(), format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 30)
            PageView(page: page, now: .sample(), units: units)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
        .frame(width: 205, height: 251)
        .foregroundStyle(.white)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .accessibilityLabel("Preview of this page with example values")
    }
}
