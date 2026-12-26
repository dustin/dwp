import DwpFeed
import SwiftUI

/// The colors picked for riders, kept on the phone and sent to the watch
/// (Pairing.sendToWatch) whenever they change.
@MainActor
final class RiderColorsStore: ObservableObject {
    static let shared = RiderColorsStore()

    /// Rider name (lowercased) → RiderHue raw value.
    @Published private(set) var raw: [String: String]

    init() {
        raw = UserDefaults.standard.dictionary(forKey: RiderHue.key) as? [String: String] ?? [:]
    }

    func hue(_ rider: String) -> RiderHue? { RiderHue.of(rider, in: raw) }

    /// nil goes back to the color from their name.
    func set(_ rider: String, _ hue: RiderHue?) {
        raw[rider.lowercased()] = hue?.rawValue
        UserDefaults.standard.set(raw, forKey: RiderHue.key)
        Pairing.shared.sendToWatch()
    }
}

/// Rider colors: who's who at a glance on the radar, the Near field, Who's
/// out and the live map. Tap a rider for the colors. The riders in this
/// device's crews come first, in a section of their own; everyone else after.
struct RiderColorsEditor: View {
    @ObservedObject private var store = RiderColorsStore.shared
    @ObservedObject private var alerts = LiveAlerts.shared
    @State private var open: String?
    @State private var added: [String] = []
    @State private var name = ""

    var body: some View { screenBody.screenName("rider-colors") }

    @ViewBuilder private var screenBody: some View {
        List {
            if !crewRiders.isEmpty {
                Section("Your crews") {
                    ForEach(crewRiders, id: \.self, content: row)
                }
            }
            Section {
                ForEach(others, id: \.self, content: row)
                HStack {
                    TextField("Add a rider by name…", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Add", action: add).disabled(clean.isEmpty)
                }
            } header: {
                if !crewRiders.isEmpty { Text("Everyone else") }
            } footer: {
                Text("Used on the watch radar, the Near field, Who's out and the live map. Anyone asking for help is always red.")
            }
        }
        .navigationTitle("Rider colors")
        .onAppear {
            alerts.loadRiders()
            alerts.loadCrews()
        }
    }

    /// One rider: their color, and the swatches when open.
    private func row(_ r: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation { open = open == r ? nil : r }
            } label: {
                HStack {
                    Circle().fill(RiderColor.of(r)).frame(width: 22, height: 22)
                    Text(r).foregroundStyle(.primary)
                    Spacer()
                    Text(store.hue(r)?.label ?? "Auto").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if open == r { Swatches(rider: r) }
        }
    }

    private var clean: String { name.trimmingCharacters(in: .whitespaces).lowercased() }

    private func add() {
        let n = clean
        guard !n.isEmpty else { return }
        if !riders.contains(n) { added.append(n) }
        name = ""
        open = n
    }

    private var riders: [String] {
        Array(Set(alerts.riders.map { $0.lowercased() } + store.raw.keys + added + crewRiders)).sorted()
    }

    /// Everyone in a real crew this device's rider is in (themselves too).
    private var crewRiders: [String] {
        Array(Set(alerts.crews.filter(\.real).flatMap(\.riders).map { $0.lowercased() })).sorted()
    }

    /// Everyone else: known riders, ones with a color picked, ones added here.
    private var others: [String] {
        let crew = Set(crewRiders)
        return riders.filter { !crew.contains($0) }
    }
}

/// The nine colors and Auto (the one from their name).
private struct Swatches: View {
    @ObservedObject private var store = RiderColorsStore.shared
    let rider: String

    var body: some View {
        let picked = store.hue(rider)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 10) {
            ForEach(RiderHue.allCases) { h in
                Button { store.set(rider, h) } label: {
                    swatch(RiderColor.color(h), on: picked == h)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(h.label)
            }
            Button { store.set(rider, nil) } label: {
                ZStack {
                    swatch(RiderColor.auto(rider), on: picked == nil)
                    Text("Auto").font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Auto")
        }
        .padding(.bottom, 4)
    }

    private func swatch(_ c: Color, on: Bool) -> some View {
        Circle().fill(c).frame(width: 36, height: 36)
            .overlay(Circle().strokeBorder(Color.primary, lineWidth: on ? 3 : 0).padding(-4))
    }
}
