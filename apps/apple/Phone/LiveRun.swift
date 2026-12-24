import Charts
import DwpFeed
import MapKit
import SwiftUI

/// One live session (dwp #104), opened by tapping a rider's card on the Live
/// map: the track so far with a dashed line to where they're headed, how far
/// they've come and have to go, when they'll get there, their latest
/// message and their speed so far. Everything comes from the live feed the
/// Live tab already polls. Once the run ends the page says so; the run
/// itself shows on the rider's pages once it's imported (#80 later).
struct LiveRunView: View {
    @ObservedObject private var out = WhosOut.shared
    let rider: String
    @State private var fullMap = false
    /// The where-are-they-going picker (#136).
    @State private var picking = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            // The server's clock, counted up since the last poll (as the live map does).
            let now = (out.trails.asOf ?? tl.date.timeIntervalSince1970)
                + (out.polledAt.map { tl.date.timeIntervalSince($0) } ?? 0)
            if let t = out.trails.riders[rider], let st = t.stats(now: now) {
                page(t, st, now: now)
            } else {
                ContentUnavailableView("\(rider.capitalized) isn't out any more", systemImage: "water.waves",
                                       description: Text("Their run shows on their page once it's imported."))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    Text(rider.capitalized).font(.headline)
                    LiveBadge(trail: out.trails.riders[rider])
                }
            }
        }
        .fullScreenCover(isPresented: $fullMap) { LiveRunMapScreen(rider: rider) }
        .sheet(isPresented: $picking) { DestinationPickSheet(rider: rider) }
    }

    /// "→ Kanahā · 3.2 km · 25 min   Change"; with this phone's own pick,
    /// what the rider set and a way back to it (#136).
    private func destinationRow(_ t: LiveTrails.Trail) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(LiveFeed.Eta.text(t.destination, t.eta) ?? "No destination")
                    .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Button(t.destination == nil ? "Set" : "Change") { picking = true }.font(.subheadline)
            }
            if t.picked == true {
                HStack(spacing: 4) {
                    Text(t.ridersDestination.map { "\(t.rider.capitalized) set \($0.name)" }
                         ?? "\(t.rider.capitalized) set none")
                    Text("·")
                    Button("Use \(t.rider.capitalized)'s") { out.pick(nil, for: t.rider) }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func page(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats, now: Double) -> some View {
        let speeds = t.speedSeries()
        let color = RiderColor.of(t.rider)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LiveRunMap(trail: t)
                    .frame(height: 260)
                    .overlay(alignment: .bottomLeading) { LiveReadout(trail: t, stats: st).padding(8) }
                    .overlay(alignment: .topTrailing) {
                        Button { fullMap = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .padding(8).background(.thinMaterial, in: Circle())
                        }
                        .accessibilityLabel("Full screen map")
                        .padding(8)
                    }
                    .onTapGesture { fullMap = true }
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(LiveRunText.title(t)).font(.title3.bold())
                            if t.picked == true { YourGuessTag() }
                        }
                        Text(LiveRunText.started(t, st)).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let place = t.place(speed: st.speed) { Text(place).font(.subheadline) }
                    if !t.finished { destinationRow(t) }
                    GlanceGrid(cards: LiveRunText.cards(t, st, now: now))
                    if let m = t.message {
                        Heading("Message")
                        Text(OutText.said(m))
                            .font(.subheadline.bold())
                            .foregroundStyle(m.urgent ? .red : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10)
                                .fill(m.urgent ? Color.red.opacity(0.18) : Color.orange.opacity(0.12)))
                    }
                    if speeds.count > 1, let first = speeds.first?.t {
                        Heading("Speed so far")
                        Chart {
                            ForEach(Array(speeds.enumerated()), id: \.offset) { _, p in
                                LineMark(x: .value("Minutes", (p.t - first) / 60), y: .value("km/h", p.v * 3.6))
                                    .interpolationMethod(.monotone)
                            }
                        }
                        .foregroundStyle(color)
                        .chartXAxisLabel("min")
                        .chartYAxisLabel("km/h")
                        .frame(height: 120)
                    }
                    if t.finished {
                        Text(t.isReplay ? "This replay has ended."
                             : "This run has ended. It shows on \(t.rider.capitalized)'s pages once it's imported.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
            }
            .padding(.bottom)
        }
    }
}

/// LIVE in red while they're out; Replay or Finished after.
private struct LiveBadge: View {
    let trail: LiveTrails.Trail?

    var body: some View {
        if let trail {
            let (text, color): (String, Color) = trail.isReplay ? ("REPLAY", .yellow)
                : trail.finished ? ("FINISHED", .gray) : ("LIVE", .red)
            Text(text).font(.caption2.bold()).foregroundStyle(trail.isReplay ? .black : .white)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).fill(color))
        }
    }
}

/// "Updated 12s ago · 24.8 km/h · 147 bpm" over the map.
private struct LiveReadout: View {
    let trail: LiveTrails.Trail
    let stats: LiveTrails.Stats

    var body: some View {
        let quiet = !trail.finished && stats.age > LiveTrails.quiet
        Text(([quiet ? "No signal for \(OutText.age(stats.age))" : "Updated \(OutText.age(stats.age)) ago",
               trail.finished ? nil : stats.speed.map { String(format: "%.1f km/h", $0 * 3.6) },
               stats.hr.map { "\($0) bpm" }] as [String?]).compactMap { $0 }.joined(separator: " · "))
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(quiet ? .orange : .white)
    }
}

/// The track so far in the rider's color, broken where they had no fix, a
/// dot where they are and, while they're out, a dashed line to where
/// they're headed. Frames all of it until moved.
struct LiveRunMap: View {
    let trail: LiveTrails.Trail
    var interactive = false
    @Binding var camera: MapCameraPosition
    /// Courses (#169): the one this rider follows always, every one when the
    /// live map shows them.
    @AppStorage("liveRoutes") private var routesOn = false
    @State private var routes: [Routes.Route] = Routes.last?.routes ?? []

    init(trail: LiveTrails.Trail, interactive: Bool = false, camera: Binding<MapCameraPosition> = .constant(.automatic)) {
        self.trail = trail
        self.interactive = interactive
        _camera = camera
    }

    var body: some View {
        let color = RiderColor.of(trail.rider)
        Map(position: $camera, interactionModes: interactive ? .all : []) {
            RouteLayer(routes: routes.filter { routesOn || $0.route == trail.route?.id })
            ForEach(Array(trail.lines.enumerated()), id: \.offset) { _, line in
                let coords = line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                MapPolyline(coordinates: coords).stroke(.black.opacity(0.35), lineWidth: 6)
                MapPolyline(coordinates: coords).stroke(color, lineWidth: 3.5)
            }
            if let p = trail.points.last {
                let here = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
                let mine = trail.picked == true
                // With this phone's own pick (#136), the rider's own faded behind it.
                if mine, let d = trail.ridersDestination, d != trail.destination, !trail.finished {
                    let there = CLLocationCoordinate2D(latitude: d.lat, longitude: d.lon)
                    MapPolyline(coordinates: [here, there])
                        .stroke(.white.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    Annotation(d.name, coordinate: there, anchor: .center) {
                        Circle().fill(.green).frame(width: 10, height: 10).overlay(Circle().stroke(.white, lineWidth: 1.5))
                            .opacity(0.45)
                    }
                }
                if let d = trail.destination, !trail.finished {
                    let there = CLLocationCoordinate2D(latitude: d.lat, longitude: d.lon)
                    MapPolyline(coordinates: [here, there])
                        .stroke(mine ? Color.yellow : .white.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    Annotation(d.name, coordinate: there, anchor: .center) {
                        Circle().fill(mine ? .yellow : .green).frame(width: 10, height: 10).overlay(Circle().stroke(.white, lineWidth: 1.5))
                    }
                }
                Annotation("", coordinate: here, anchor: .center) {
                    Circle().fill(trail.message?.urgent == true ? .red : color).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(.white, lineWidth: 2.5))
                        .opacity(trail.finished ? 0.6 : 1)
                }
            }
        }
        .mapStyle(.hybrid(elevation: .flat))
        .task { if let r = await Routes.load() { routes = r.routes } }
    }
}

/// The live session's map full screen: pinch, rotate, recenter, with the
/// readout at the bottom.
private struct LiveRunMapScreen: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.dismiss) private var dismiss
    let rider: String
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let now = (out.trails.asOf ?? tl.date.timeIntervalSince1970)
                + (out.polledAt.map { tl.date.timeIntervalSince($0) } ?? 0)
            let t = out.trails.riders[rider]
            ZStack(alignment: .bottom) {
                if let t {
                    LiveRunMap(trail: t, interactive: true, camera: $camera).ignoresSafeArea()
                } else {
                    Color.black.ignoresSafeArea()
                }
                if let t, let st = t.stats(now: now) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LiveRunText.title(t)).font(.headline)
                        Text(LiveRunText.cards(t, st, now: now).prefix(4).map { "\($0.0) \($0.1)" }.joined(separator: " · "))
                            .font(.subheadline.monospacedDigit()).lineLimit(2).minimumScaleFactor(0.8)
                        LiveReadout(trail: t, stats: st)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.ultraThinMaterial)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline).padding(10).background(.thinMaterial, in: Circle())
            }
            .accessibilityLabel("Close map")
            .padding()
        }
        .overlay(alignment: .topTrailing) {
            Button { withAnimation { camera = .automatic } } label: {
                Image(systemName: "scope").font(.headline).padding(10).background(.thinMaterial, in: Circle())
            }
            .accessibilityLabel("Show the whole run")
            .padding()
        }
        // The Live tab polls while it shows; this keeps it going in case
        // covering the tab stopped it. start() does nothing if it's running.
        .task {
            while !Task.isCancelled {
                out.start()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

/// YOUR GUESS beside a destination this phone picked (#136).
struct YourGuessTag: View {
    var body: some View {
        Text("YOUR GUESS").font(.caption2.bold()).foregroundStyle(.black)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(.yellow))
    }
}

/// Where's Walter going? This phone's own pick of a rider's destination
/// for this run (#136): beaches the way they're heading first, the rider's
/// own marked, or tap one on the map. Only this phone sees it.
struct DestinationPickSheet: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.dismiss) private var dismiss
    let rider: String

    var body: some View {
        NavigationStack {
            if let t = out.trails.riders[rider] {
                let name = rider.capitalized
                let own = t.ridersDestination
                let choices = DestinationOverrides.choices(t).filter { $0.beach.name != own?.name }
                List {
                    Section {
                        Button { choose(nil) } label: {
                            HStack {
                                Text(own?.name ?? "None").foregroundStyle(.primary)
                                Text(own == nil ? "\(name) hasn't set one" : "\(name)'s pick").foregroundStyle(.secondary)
                                Spacer()
                                if t.picked != true { Image(systemName: "checkmark") }
                            }
                        }
                        ForEach(choices) { c in
                            Button { choose(Destination(c.beach)) } label: {
                                HStack {
                                    Text(c.beach.name).foregroundStyle(.primary)
                                    Spacer()
                                    if t.picked == true, t.destination?.name == c.beach.name {
                                        Image(systemName: "checkmark").foregroundStyle(.yellow)
                                    }
                                    Text(Self.away(c)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                        NavigationLink("Pick on the map…") { DestinationMapPick(trail: t, choices: choices) { choose($0) } }
                    } header: {
                        Text("Only you see this. \(name) and everyone else still see \(own?.name ?? "no destination").")
                            .textCase(nil)
                    } footer: {
                        Text("Beaches ahead of them first, by distance. Lasts for this run.")
                    }
                }
                .navigationTitle("Where's \(name) going?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            } else {
                ContentUnavailableView("\(rider.capitalized) isn't out any more", systemImage: "water.waves")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func choose(_ d: Destination?) {
        out.pick(d, for: rider)
        dismiss()
    }

    /// "2.1 km", or "1.3 km back" for one behind them.
    static func away(_ c: DestinationOverrides.Choice) -> String {
        let (n, unit) = Geo.distance(c.meters)
        return "\(n) \(unit)" + (c.ahead ? "" : " back")
    }
}

/// Tap a beach on the map to pick it (#136).
private struct DestinationMapPick: View {
    let trail: LiveTrails.Trail
    let choices: [DestinationOverrides.Choice]
    let choose: (Destination) -> Void

    var body: some View {
        let color = RiderColor.of(trail.rider)
        Map(initialPosition: .automatic) {
            ForEach(Array(trail.lines.enumerated()), id: \.offset) { _, line in
                MapPolyline(coordinates: line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                    .stroke(color, lineWidth: 3)
            }
            if let p = trail.points.last {
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), anchor: .center) {
                    Circle().fill(color).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
                }
            }
            ForEach(choices) { c in
                Annotation(c.beach.name, coordinate: CLLocationCoordinate2D(latitude: c.beach.lat, longitude: c.beach.lon),
                           anchor: .center) {
                    Button { choose(Destination(c.beach)) } label: {
                        Circle().fill(.yellow).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 2))
                            .padding(8).contentShape(Circle())
                    }
                    .accessibilityLabel("Pick \(c.beach.name)")
                }
            }
        }
        .mapStyle(.hybrid(elevation: .flat))
        .navigationTitle("Tap a beach")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum LiveRunText {
    /// "Maliko → Kanahā", or the rider's name with neither known.
    static func title(_ t: LiveTrails.Trail) -> String {
        let parts = [t.spot.flatMap { Spot(rawValue: $0)?.label }, t.destination?.name].compactMap { $0 }
        return parts.isEmpty ? t.rider.capitalized : parts.joined(separator: " → ")
    }

    /// "Started 13:31 · on the water 31:05 · F4 Hammerhead 593".
    static func started(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats) -> String {
        let start = t.started ?? t.points.first?.t ?? st.last.t
        let begun = "Started " + RunText.clock(Date(timeIntervalSince1970: start))
        let length = t.finished
            ? "ended " + RunText.clock(Date(timeIntervalSince1970: t.ended ?? st.last.t))
            : "on the water " + RunText.duration(st.seconds)
        return [begun, length, t.foil].compactMap { $0 }.joined(separator: " · ")
    }

    /// So far, to go, ETA; speed now, average, max of the last 5 min, heart rate.
    static func cards(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats, now: Double) -> [(String, String)] {
        var c: [(String, String)] = [("So far", String(format: "%.1f km", st.meters / 1000))]
        if !t.finished, let e = t.eta {
            c.append(("To go", String(format: "%.1f km", e.km)))
            if let m = e.minutes { c.append(("ETA", RunText.clock(Date(timeIntervalSince1970: now + Double(m) * 60)))) }
        }
        if !t.finished, let v = st.speed { c.append(("Speed", String(format: "%.1f km/h", v * 3.6))) }
        if st.seconds > 0 { c.append(("Avg", String(format: "%.1f km/h", st.meters / st.seconds * 3.6))) }
        if let v = st.max5 { c.append(("Max 5′", String(format: "%.1f km/h", v * 3.6))) }
        if let hr = st.hr { c.append(("HR", "\(hr)")) }
        return c
    }
}
