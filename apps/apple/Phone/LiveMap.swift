import DwpFeed
import MapKit
import SwiftUI

/// Everyone live on one map, like downwind.pro/live.html
/// (web/lib/components/live-map.js): each rider's whole trail in their
/// color, broken where the device had no fix, a dot with their name at the
/// head (faded after a minute without signal), and a card each with speed,
/// max of the last 5 min, heart rate, distance and time out, and how far
/// and which way they are from you. Tap a card to go to the rider; the
/// arrow opens the big arrow page. Your own position comes from the phone
/// and never leaves it. Polling and the trails are WhosOut's.
struct LiveMapView: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var visible = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            // The server's clock, counted up since the last poll (as the web page does).
            let now = (out.trails.asOf ?? tl.date.timeIntervalSince1970)
                + (out.polledAt.map { tl.date.timeIntervalSince($0) } ?? 0)
            let trails = out.trails.shown
            Map(position: $camera) {
                ForEach(trails) { t in
                    let color = RiderColor.of(t.rider)
                    ForEach(Array(t.lines.enumerated()), id: \.offset) { _, line in
                        let coords = line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                        MapPolyline(coordinates: coords).stroke(.black.opacity(0.35), lineWidth: 6)
                        MapPolyline(coordinates: coords).stroke(color, lineWidth: 3.5)
                    }
                    if let p = t.points.last {
                        Annotation(t.rider.capitalized + (t.isReplay ? " (replay)" : ""),
                                   coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                   anchor: .center) {
                            Circle().fill(color).frame(width: 14, height: 14)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .opacity(t.ended == nil && now - p.t > LiveTrails.quiet ? 0.55 : 1)
                        }
                    }
                }
                UserAnnotation()
            }
            .mapStyle(.hybrid(elevation: .flat))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                panel(trails, now: now)
            }
        }
        .navigationTitle("Live")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .navigationDestination(for: String.self) { PhoneRiderView(rider: $0) }
        .onAppear {
            visible = true
            out.start()
        }
        .onDisappear {
            visible = false
            out.stop()
        }
        .onChange(of: phase) { _, p in
            if p == .active, visible { out.start() } else if p != .active { out.stop() }
        }
    }

    private func panel(_ trails: [LiveTrails.Trail], now: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Live").font(.headline)
                Text(out.failing ? "Can't reach the live feed, retrying"
                     : "\(trails.isEmpty ? "none" : String(trails.count)) live"
                        + (out.polledAt.map { " · updated \(OutText.age(Date().timeIntervalSince($0))) ago" } ?? ""))
                    .font(.caption).foregroundStyle(out.failing ? .orange : .secondary)
                Spacer()
            }
            ScrollView {
                VStack(spacing: 6) {
                    if trails.isEmpty {
                        Text(out.polledAt == nil ? "Updating…"
                             : "Nobody's live right now. This fills in when someone starts a run with the Downwind Pro app.")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(trails) { t in
                        if let st = t.stats(now: now) { card(t, st) }
                    }
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .background(.ultraThinMaterial)
    }

    private func card(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats) -> some View {
        let color = RiderColor.of(t.rider)
        let me = out.position
        let bearing = me.map { Geo.bearing($0.lat, $0.lon, st.last.lat, st.last.lon) }
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(t.rider.capitalized).font(.headline)
                    Text(([t.spot.flatMap { Spot(rawValue: $0)?.label }, Self.when(t, st)] as [String?])
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let place = t.place(speed: st.speed) {
                    Text(place).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                }
                // Five equal columns, each a number over its unit: never wrapped.
                HStack(spacing: 6) {
                    num(st.speed.map { String(format: "%.1f", $0 * 3.6) }, "km/h")
                    num(st.max5.map { String(format: "%.1f", $0 * 3.6) }, "max 5′")
                    num(st.hr.map(String.init), "bpm")
                    num(String(format: "%.1f", st.meters / 1000), "km")
                    num(Slot.clockText(st.seconds), "time")
                }
                if let me, let bearing {
                    let km = Geo.meters(me.lat, me.lon, st.last.lat, st.last.lon) / 1000
                    Text(String(format: "%.1f km %@ (%d°) of you", km, Geo.compass(bearing), Int(bearing.rounded())))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if t.isReplay {
                    Text("▶ Replay of " + (t.replayOf.map { Self.dayClock.string(from: Date(timeIntervalSince1970: $0)) } ?? "an earlier run"))
                        .font(.caption.bold()).foregroundStyle(.yellow)
                }
            }
            Spacer(minLength: 0)
            NavigationLink(value: t.rider) {
                Pointer(bearing: bearing, heading: out.heading, color: color).frame(width: 40, height: 40)
            }
            .accessibilityLabel("Which way to \(t.rider.capitalized)")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground)))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation {
                camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: st.last.lat, longitude: st.last.lon),
                                           distance: 4000))
            }
        }
    }

    private func num(_ v: String?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(v ?? "–").font(.system(size: 17, weight: .bold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(unit).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func when(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats) -> String {
        if let e = t.ended { return "ended \(clock.string(from: Date(timeIntervalSince1970: e)))" }
        return st.age > LiveTrails.quiet ? "no signal for \(OutText.age(st.age))" : "\(OutText.age(st.age)) ago"
    }

    static let clock = hst("HH:mm")
    static let dayClock = hst("yyyy-MM-dd HH:mm")

    private static func hst(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
        f.dateFormat = format
        return f
    }
}
