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

    /// The last watch trust change taken (TrustEdit.seq), told back to the watch.
    var trustSeen: Double {
        get { UserDefaults.standard.double(forKey: "trust-seen") }
        set { UserDefaults.standard.set(newValue, forKey: "trust-seen") }
    }

    /// Escorts trusted or not on the watch: each change taken once.
    func takeWatchTrust(_ edits: [TrustEdit]) {
        let new = edits.filter { $0.seq > trustSeen }
        guard let last = new.map(\.seq).max() else { return }
        trustSeen = last
        var s = screen
        s.trustedEscorts = Trust.apply(s.trustedEscorts, new)
        screen = s // sends it to the watch, with trustSeen
    }
}

/// Pages, each a layout with a field (and units) per slot, like a watch
/// face's complications. One Default set every activity uses, and an
/// activity's own once it's customized (#102).
struct RunScreenEditor: View {
    @ObservedObject private var store = RunScreenStore.shared
    @ObservedObject private var choice = RunChoiceStore.shared
    /// The activity whose pages are shown; nil: Default.
    @State private var editing: String?

    var body: some View { screenBody.screenName("run-screen") }

    @ViewBuilder private var screenBody: some View {
        Form {
            Section {
                ActivityPills(activities: choice.activities, custom: Set(store.screen.byActivity.keys),
                              editing: $editing)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            } footer: {
                Text(editing == nil
                     ? "Every activity uses Default until you customize it. A field that doesn't fit an activity shows a stand-in there (On foil: Avg speed; Paddle ups: Distance)."
                     : "Fields offered are the ones that fit \(activity?.name ?? "this activity"). Paddle ups show only on a downwind.")
            }
            if let a = activity, store.screen.byActivity[a.slug] == nil {
                // Not customized: what Default looks like for it, and the way in.
                Section {
                    Button("Customize for \(a.name)") {
                        store.screen.byActivity[a.slug] = store.screen.pages.map { $0.fitted(foil: a.kinds.contains("foil"), downwind: true) }
                    }
                } header: {
                    Text("\(a.name) uses Default")
                }
                ForEach(Array(store.screen.pages(for: a, downwind: true).enumerated()), id: \.element.id) { i, page in
                    Section("Page \(i + 1)") {
                        WatchPreview(page: page, units: store.screen.showUnits)
                            .environment(\.hrZoneColors, store.screen.hrZoneColors)
                    }
                }
            } else {
                PagesEditor(pages: pages, fields: RunScreen.fields(for: activity), showUnits: store.screen.showUnits,
                            zoneColors: store.screen.hrZoneColors)
                if let a = activity {
                    Section {
                        Button("Back to Default", role: .destructive) { store.screen.byActivity[a.slug] = nil }
                    } footer: {
                        Text("\(a.name) then uses the Default pages again.")
                    }
                }
            }
            Section {
                Toggle("Tap on each new 5-minute max", isOn: $store.screen.maxHaptic)
                Toggle("Show units (km/h, bpm…)", isOn: $store.screen.showUnits)
                Toggle("Color heart rate by zone", isOn: $store.screen.hrZoneColors)
                Toggle("Ask to stop once ashore", isOn: $store.screen.askOnLand)
                Toggle("Guide me on courses", isOn: $store.screen.guideRoute)
                if store.screen.guideRoute || !store.screen.trustedEscorts.isEmpty {
                    Toggle("Say route cues and escort hints aloud (the watch says them when it records)", isOn: $store.screen.routeSpoken)
                }
                if editing == nil {
                    Button("Back to the standard pages") { store.screen.pages = RunScreen.standard.pages }
                }
            } header: {
                Text("Every activity")
            } footer: {
                Text("Swipe between pages on the watch. Changes go to the watch the next time it's in range. "
                     + "To be guided along a route, pick it as where you're heading (\"Kaunakakai · Pailolo Channel\"): "
                     + "yellow near an edge, red past it, with taps on the watch.")
            }
            Section {
                Toggle("Trust my crews", isOn: $store.screen.trustCrews)
                    .onChange(of: store.screen.trustCrews) { _, on in if on { LiveAlerts.shared.loadCrews() } }
                if store.screen.trustedEscorts.isEmpty {
                    Text("None yet").foregroundStyle(.secondary)
                }
                ForEach(store.screen.trustedEscorts, id: \.self) { name in
                    Text(name)
                }
                .onDelete { store.screen.trustedEscorts.remove(atOffsets: $0) }
            } header: {
                Text("Trusted escorts")
            } footer: {
                Text("Hints from these escorts (Go wider, Hazard, Head here…) show on the watch and phone during a Live run. "
                     + "Trust an escort from its card on the live map, or on the watch's Stop page during a run; "
                     + "anyone else's hints are ignored. Trust my crews also takes them from anyone in your crews.")
            }
        }
        .navigationTitle("Run screen")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var activity: Activity? { editing.map { Activity.find($0, in: choice.activities) } }

    /// The pages being edited: Default's, or the activity's own.
    private var pages: Binding<[RunPage]> {
        guard let slug = editing else { return $store.screen.pages }
        return Binding(get: { store.screen.byActivity[slug] ?? store.screen.pages },
                       set: { store.screen.byActivity[slug] = $0 })
    }
}

/// Default first, then each activity; a dot marks one with its own pages.
private struct ActivityPills: View {
    let activities: [Activity]
    let custom: Set<String>
    @Binding var editing: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill("Default", nil, mark: false)
                ForEach(activities) { a in pill(a.name, a.slug, mark: custom.contains(a.slug)) }
            }
        }
    }

    private func pill(_ name: String, _ slug: String?, mark: Bool) -> some View {
        let on = editing == slug
        return Button { editing = slug } label: {
            HStack(spacing: 4) {
                Text(name)
                if mark { Circle().frame(width: 6, height: 6).accessibilityLabel("customized") }
            }
            .font(.subheadline.weight(on ? .semibold : .regular))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(Capsule().fill(on ? Color.accentColor : Color(.systemGray5)))
        }
        .buttonStyle(.plain)
    }
}

/// One set of pages: a preview, layout and slots per page.
private struct PagesEditor: View {
    @Binding var pages: [RunPage]
    let fields: [Field]
    let showUnits: Bool
    let zoneColors: Bool

    var body: some View {
        ForEach($pages) { $page in
            Section {
                WatchPreview(page: page, units: showUnits)
                    .environment(\.hrZoneColors, zoneColors)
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
                    SlotRow(slot: $slot, fields: fields,
                            big: page.layout == .one || ((page.layout == .three || page.layout == .hero) && slot.id == page.slots.first?.id))
                }
            } header: {
                Text("Page \((pages.firstIndex { $0.id == page.id } ?? 0) + 1)")
            } footer: {
                if pages.count > 1 {
                    Button("Remove this page", role: .destructive) {
                        let id = page.id
                        pages.removeAll { $0.id == id }
                    }
                }
            }
        }
        Section {
            Button("Add a page") { pages.append(RunPage(.one, [.speed])) }
                .disabled(pages.count >= 5)
        }
    }
}

private struct SlotRow: View {
    @Binding var slot: Slot
    /// What the slot may show (RunScreen.fields), plus whatever it shows now.
    var fields: [Field]
    var big: Bool
    @ObservedObject private var alerts = LiveAlerts.shared

    var body: some View {
        VStack(alignment: .leading) {
            Picker(big ? "Big slot" : "Slot", selection: $slot.field) {
                ForEach(fields.contains(slot.field) ? fields : fields + [slot.field]) { Text($0.label).tag($0) }
            }
            if slot.field.isSpeed {
                Picker("Units", selection: Binding(get: { slot.speed ?? .kmh }, set: { slot.speed = $0 })) {
                    ForEach(SpeedUnit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } else if slot.field.isDistance {
                Picker("Units", selection: Binding(get: { slot.distance ?? .km }, set: { slot.distance = $0 })) {
                    ForEach(DistanceUnit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } else if slot.field == .rider {
                Picker("Who", selection: Binding(get: { slot.rider ?? "" }, set: { slot.rider = $0.isEmpty ? nil : $0 })) {
                    Text("Pick a rider").tag("")
                    ForEach(riders, id: \.self) { Text($0).tag($0) }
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
