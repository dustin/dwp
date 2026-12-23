import DwpFeed
import MapKit
import SwiftUI

// The run map's controls (dwp #142): one small column on the map, the same
// on the run page and full screen. Expand (or, full screen, show the whole
// run), layers (what's drawn over the track; the choices stick between
// runs), and the scissors for a run that has a trim: what it cut, Undo trim
// and Auto trim.

/// What's drawn over a run's track, kept between runs.
enum MapLayer: String, CaseIterable, Identifiable {
    case callouts, fastest, course, land, nearestLand, wind, buoy, trimmed

    var id: String { rawValue }
    var key: String { "runMap.layer.\(rawValue)" }

    var title: String {
        switch self {
        case .callouts: "Callouts"
        case .fastest: "Fastest km"
        case .course: "Course lines"
        case .land: "Furthest from land"
        case .nearestLand: "Nearest land"
        case .wind: "Wind"
        case .buoy: "Buoy swell"
        case .trimmed: "Trimmed parts"
        }
    }

    var defaultOn: Bool {
        switch self {
        case .callouts, .fastest, .course, .land, .wind, .trimmed: true
        case .nearestLand, .buoy: false
        }
    }
}

/// The layers as they're set now, for drawing.
struct MapLayers: DynamicProperty {
    @AppStorage(MapLayer.callouts.key) var callouts = MapLayer.callouts.defaultOn
    @AppStorage(MapLayer.fastest.key) var fastest = MapLayer.fastest.defaultOn
    @AppStorage(MapLayer.course.key) var course = MapLayer.course.defaultOn
    @AppStorage(MapLayer.land.key) var land = MapLayer.land.defaultOn
    @AppStorage(MapLayer.nearestLand.key) var nearestLand = MapLayer.nearestLand.defaultOn
    @AppStorage(MapLayer.wind.key) var wind = MapLayer.wind.defaultOn
    @AppStorage(MapLayer.buoy.key) var buoy = MapLayer.buoy.defaultOn
    @AppStorage(MapLayer.trimmed.key) var trimmed = MapLayer.trimmed.defaultOn

    func binding(_ l: MapLayer) -> Binding<Bool> {
        switch l {
        case .callouts: $callouts
        case .fastest: $fastest
        case .course: $course
        case .land: $land
        case .nearestLand: $nearestLand
        case .wind: $wind
        case .buoy: $buoy
        case .trimmed: $trimmed
        }
    }
}

/// The column of map buttons. top is expand on the run page and "show the
/// whole run" full screen; layers lists only the ones this map can draw.
struct MapControls: View {
    let top: (icon: String, label: String, action: () -> Void)
    let layers: [MapLayer]
    let run: RunSummary
    let trim: RunDetail.Trim?
    var onTrimSent: () -> Void = {}
    @State private var sheet = false
    private let set = MapLayers()

    var body: some View {
        VStack(spacing: 6) {
            Button(action: top.action) { button(top.icon) }
                .accessibilityLabel(top.label)
            if !layers.isEmpty {
                Menu {
                    ForEach(layers) { l in Toggle(l.title, isOn: set.binding(l)) }
                } label: { button("square.3.layers.3d") }
                    .accessibilityLabel("Map layers")
            }
            if let trim {
                Button { sheet = true } label: {
                    button("scissors")
                        .overlay(alignment: .topTrailing) {
                            if trim.trimmed {
                                Text(RunText.duration(trim.seconds))
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange))
                                    .offset(x: 8, y: -7)
                            }
                        }
                }
                .accessibilityLabel(trim.trimmed ? "Trimmed \(RunText.duration(trim.seconds))" : "Trim")
                .sheet(isPresented: $sheet) {
                    TrimSheet(run: run, trim: trim, onSent: onTrimSent)
                        .presentationDetents([.medium])
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func button(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.75)))
    }
}

/// The scissors' sheet: what the trim cut and why, Undo trim and Auto trim.
struct TrimSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunSummary
    let trim: RunDetail.Trim
    var onSent: () -> Void = {}
    @State private var sending: RunTrimAPI.Action?
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(trim.trimmed
                 ? "Trimmed \(RunText.duration(trim.seconds)) · \(String(format: "%.2f km", trim.distance / 1000))"
                 : "Not trimmed")
                .font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                if let s = line("Start", trim.head, run.startBeach) { Text(s) }
                if let s = line("Finish", trim.tail, run.endBeach) { Text(s) }
                Text(trim.trimmed ? "Stats, splits and segments leave the trimmed parts out."
                     : "The whole run counts. Auto trim cuts where it starts or ends on land.")
            }
            .font(.subheadline).foregroundStyle(.secondary)
            if trim.trimmed { action(.undo, "Undo trim") }
            action(.auto, "Auto trim")
            Text(result ?? "Takes a minute or two to show.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ end: String, _ cut: RunDetail.Trim.Cut, _ beach: String) -> String? {
        guard !cut.points.isEmpty else { return nil }
        let how = trim.auto ? ", on land at \(beach) (automatic)" : " (by hand)"
        return "\(end): \(RunText.duration(cut.seconds)) cut\(how)"
    }

    private func action(_ a: RunTrimAPI.Action, _ title: String) -> some View {
        Button {
            sending = a
            Task {
                let ok = await RunTrimAPI.send(run: run.id, a)
                sending = nil
                if ok {
                    onSent()
                    dismiss()
                } else {
                    result = "Couldn't reach downwind.pro. Try again in a bit."
                }
            }
        } label: {
            HStack {
                Spacer()
                if sending == a { ProgressView() } else { Text(title).bold() }
                Spacer()
            }
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .disabled(sending != nil)
    }
}

/// POST /app/trim: ask for the run's trim to be undone or redone. The bot
/// does it and republishes; the run page sees it when run.json changes.
enum RunTrimAPI {
    enum Action: String, Encodable { case undo, auto }

    private struct Body: Encodable {
        var key: String
        var run: String
        var action: Action
    }

    /// false: not sent (no link, no network, or refused).
    static func send(run: String, _ action: Action) async -> Bool {
        await RunEditAPI.post("trim") { Body(key: $0, run: run, action: action) }
    }
}

/// A signed run edit to dwp-api (/app/<route>), as the linked device.
enum RunEditAPI {
    /// false: not sent (no link, no network, or refused).
    static func post<B: Encodable>(_ route: String, _ body: (String) -> B) async -> Bool {
        guard let id = Identity.load(),
              let data = try? JSONEncoder().encode(body(id.publicKey)),
              let sig = try? id.key.signature(for: data) else { return false }
        var req = URLRequest(url: AppAPI.app(route))
        req.httpMethod = "POST"
        req.httpBody = data
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

extension RunDetail.Trim.Cut {
    var coordinates: [CLLocationCoordinate2D] {
        points.compactMap { $0.count >= 3 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[2]) : nil }
    }
}
