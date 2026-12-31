import DwpFeed
import MapKit
import UIKit
import SwiftUI

/// Everyone live on one map, like downwind.pro/live.html
/// (web/lib/components/live-map.js): each rider's whole trail in their
/// color, broken where the device had no fix, a dot with their name at the
/// head (faded after a minute without signal), and a card each with speed,
/// max of the last 5 min, heart rate, distance and time out, and how far
/// and which way they are from you. Tap a card for that rider's live
/// session page (LiveRun.swift, #104); the arrow opens the big arrow page. Your own position comes from the phone
/// and never leaves it. Polling and the trails are WhosOut's.
///
/// Hold a card to watch that rider: the map then shows only the riders
/// being watched (several can be) and frames them; the cards stay, the
/// watched ones first. Kept between visits; riders who aren't out don't
/// count, so a stale pick never empties the map.
///
/// Routes (#160, runs/routes.json) can be drawn too (#169): the corridor
/// lightly shaded between dashed edges, the start and finish areas. Off
/// unless asked for from the toolbar; kept between visits. The toolbar
/// button shows only while a route is in the map's view (#231).
///
/// Escorts (#68, Escort.swift) show with an icon and a short grey tail, and
/// their own cards under the riders'. Anyone can become one from the bar
/// at the top of the panel.
struct LiveMapView: View {
    @ObservedObject private var out = WhosOut.shared
    @ObservedObject private var screens = RunScreenStore.shared
    @ObservedObject private var escort = EscortSender.shared
    @ObservedObject private var runs = Runs.shared
    @ObservedObject private var admin = AdminStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var watching = Set(UserDefaults.standard.stringArray(forKey: "liveWatching") ?? [])
    /// A rider to center on once their trail is in (a tapped notification).
    var focus: String? = nil
    /// In the Live tab: Record instead of Done. Nil in a sheet (the run screen's Out now).
    var record: RecordButton? = nil
    @State private var focused = false
    /// A rider whose live session page is open (a tapped card).
    @State private var openRun: String?
    @AppStorage("liveRoutes") private var routesOn = false
    /// The routes as last read: the copy in memory at first (nothing read
    /// from disk while drawing), then the cached or fetched one.
    @State private var routes: [Routes.Route] = Routes.last?.routes ?? []
    /// What the map shows, as of the camera's last stop: the routes button
    /// is there only while a route is in it (#231).
    @State private var region: MKCoordinateRegion?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            // The server's clock, counted up since the last poll (as the web page does).
            let now = (out.trails.asOf ?? tl.date.timeIntervalSince1970)
                + (out.polledAt.map { tl.date.timeIntervalSince($0) } ?? 0)
            let all = out.trails.shown
            // Anyone asking for help is always on the map and first in the list.
            let help = all.filter { $0.message?.urgent == true }
            let watched = all.filter { watching.contains($0.rider) && $0.message?.urgent != true }
            let rest = all.filter { !watching.contains($0.rider) && $0.message?.urgent != true }
            let trails = help + watched + rest
            let onMap = watched.isEmpty ? all : help + watched
            MapReader { proxy in
            Map(position: $camera) {
                if routesOn { RouteLayer(routes: routes) }
                ForEach(onMap) { t in
                    let color = RiderColor.of(t.rider)
                    ForEach(Array(t.lines.enumerated()), id: \.offset) { _, line in
                        let coords = line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                        MapPolyline(coordinates: coords).stroke(.black.opacity(0.35), lineWidth: 6)
                        MapPolyline(coordinates: coords).stroke(color, lineWidth: 3.5)
                    }
                    if let p = t.points.last {
                        let urgent = t.message?.urgent == true
                        Annotation(t.rider + (t.isReplay ? " (replay)" : "")
                                   + (t.message.map { ": " + OutText.said($0) } ?? ""),
                                   coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                   anchor: .center) {
                            ZStack {
                                if urgent { HelpPulse() }
                                // their map emoji inside a bigger dot; "!" asking for help
                                let mark = urgent ? "!" : t.emoji
                                let size: CGFloat = mark == nil ? 14 : 24
                                Circle().fill(urgent ? .red : color).frame(width: size, height: size)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                                if let mark {
                                    Text(mark).font(.system(size: 14, weight: .black)).foregroundStyle(.white)
                                }
                                // off the route they picked (#170)
                                if t.offCourse { Circle().stroke(.orange, lineWidth: 3).frame(width: size + 10, height: size + 10) }
                            }
                            .opacity(!urgent && (t.finished || now - p.t > LiveTrails.quiet) ? 0.55 : 1)
                        }
                    }
                }
                ForEach(out.trails.escortsShown) { e in
                    ForEach(Array(e.lines.enumerated()), id: \.offset) { _, line in
                        MapPolyline(coordinates: line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                            .stroke(Color(white: 0.85).opacity(0.8), style: StrokeStyle(lineWidth: 2.5, dash: [4, 3]))
                    }
                    // Its placed hints (#164): a hazard, a place to head for.
                    ForEach(e.escort.hints ?? []) { h in
                        if let k = h.known, k.placed, let lat = h.lat, let lon = h.lon, now - h.t < HintTracker.shown {
                            Annotation(k.words, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), anchor: .center) {
                                Text(k.emoji).font(.system(size: 20)).shadow(color: .black, radius: 2)
                            }
                        }
                    }
                    // Your own escort is the user location below, with your icon.
                    if let p = e.points.last, !(escort.on && e.id == escort.session) {
                        Annotation([e.escort.title, e.escort.with].compactMap { $0 }.joined(separator: " · "),
                                   coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                   anchor: .center) {
                            Text(e.escort.icon).font(.system(size: 22)).shadow(color: .black, radius: 2)
                        }
                    }
                }
                // Escorting: you show as your icon, not the blue dot plus your escort marker.
                if let mine = escort.info {
                    UserAnnotation(anchor: .center) {
                        Text(mine.icon).font(.system(size: 22)).shadow(color: .black, radius: 2)
                    }
                } else {
                    UserAnnotation()
                }
            }
            .mapStyle(.hybrid(elevation: .flat))
            .onMapCameraChange(frequency: .onEnd) { ctx in region = ctx.region }
            // An escort placing a Hazard or Head here (#164): the tap is the place.
            .onTapGesture(coordinateSpace: .local) { pt in
                guard let m = escort.placing, let c = proxy.convert(pt, from: .local) else { return }
                escort.send(m, at: (c.latitude, c.longitude))
            }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                panel(trails, watched: watched.count, now: now)
            }
            // How the escort's last message is doing, over the map for a while (#171).
            .overlay(alignment: .top) {
                VStack(spacing: 6) {
                    // Push off stops Need help alerts too: an admin watching the map must see it.
                    if runs.isAdmin && admin.pushOff {
                        PushOffBanner(since: admin.data?.push.since)
                    }
                    if escort.on {
                        SendBanner(mine: out.trails.escorts[escort.session]?.escort, now: tl.date.timeIntervalSince1970) { messagesOpen = true }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
        }
        .navigationTitle("Live")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if routesInView {
                ToolbarItem(placement: .topBarLeading) {
                    Button { routesOn.toggle() } label: {
                        Image(systemName: "road.lanes").foregroundStyle(routesOn ? Color.yellow : Color.secondary)
                    }
                    .accessibilityLabel(routesOn ? "Hide routes" : "Show routes")
                }
            }
            if let record {
                ToolbarItem(placement: .topBarTrailing) { record }
            } else {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .navigationDestination(for: String.self) { PhoneRiderView(rider: $0) }
        .navigationDestination(item: $openRun) { LiveRunView(rider: $0) }
        .onAppear(perform: center)
        .task { if runs.isAdmin { await admin.refresh() } }
        .onChange(of: out.trails.asOf) { _, _ in center() }
        // The cached copy (the app reads it at start), so the button knows
        // whether a route is in view even while routes are off.
        .task { if let r = await Routes.load() { routes = r.routes } }
    }

    /// A route's corridor or ends overlap what the map shows (#231).
    private var routesInView: Bool {
        guard let v = region else { return false }
        let s = v.center.latitude - v.span.latitudeDelta / 2, n = v.center.latitude + v.span.latitudeDelta / 2
        let w = v.center.longitude - v.span.longitudeDelta / 2, e = v.center.longitude + v.span.longitudeDelta / 2
        return routes.contains { r in
            let pts = r.left + r.right + [[r.start.lat, r.start.lon], [r.finish.lat, r.finish.lon]]
            let lats = pts.map { $0[0] }, lons = pts.map { $0[1] }
            guard let lo = lats.min(), let hi = lats.max(), let lw = lons.min(), let le = lons.max() else { return false }
            return lo <= n && hi >= s && lw <= e && le >= w
        }
    }

    /// The map on `focus` as soon as there's a point of theirs, once.
    private func center() {
        guard let focus, !focused,
              let p = out.trails.shown.first(where: { $0.rider == focus })?.points.last else { return }
        focused = true
        withAnimation {
            camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                       distance: 4000))
        }
    }

    /// Hold a card: watch that rider, or stop watching them.
    private func toggle(_ rider: String) {
        if watching.contains(rider) { watching.remove(rider) } else { watching.insert(rider) }
        UserDefaults.standard.set(Array(watching), forKey: "liveWatching")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        frame()
    }

    /// Fit the map to the riders it shows.
    private func frame() {
        let all = out.trails.shown
        let watched = all.filter { watching.contains($0.rider) }
        let heads = (watched.isEmpty ? all : watched).compactMap(\.points.last)
        guard !heads.isEmpty else { return }
        withAnimation {
            if heads.count == 1, let p = heads.first {
                camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                           distance: 4000))
            } else {
                let pts = heads.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
                let rect = pts.dropFirst().reduce(MKMapRect(origin: pts[0], size: MKMapSize(width: 0, height: 0))) {
                    $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 0, height: 0)))
                }
                let pad = max(rect.width, rect.height) * 0.3 + 2000
                camera = .rect(rect.insetBy(dx: -pad, dy: -pad))
            }
        }
    }

    /// The riders and the escort's messages open as sheets over the map,
    /// one at a time, so the panel stays two lines (Dustin 2026-12-24).
    @State private var ridersOpen = false
    @State private var messagesOpen = false

    private func panel(_ trails: [LiveTrails.Trail], watched: Int, now: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Live").font(.headline)
                Text(out.failing ? "Can't reach the live feed, retrying"
                     : "\(trails.isEmpty ? "none" : String(trails.count)) live"
                        + (out.polledAt.map { " · updated \(OutText.age(Date().timeIntervalSince($0))) ago" } ?? ""))
                    .font(.caption).foregroundStyle(out.failing ? .orange : .secondary)
                Spacer()
                if watched > 0 {
                    Button("Show everyone") {
                        watching = []
                        UserDefaults.standard.set([String](), forKey: "liveWatching")
                        frame()
                    }
                    .font(.caption)
                }
            }
            EscortBar()
            HStack(spacing: 8) {
                if escort.on {
                    Button { messagesOpen = true } label: {
                        Label("Messages", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { ridersOpen = true } label: {
                    Label(trails.isEmpty ? "Riders" : "Riders (\(trails.count))", systemImage: "person.2.fill")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .sheet(isPresented: $ridersOpen) {
            NavigationStack { ridersList(trails, now: now) }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $messagesOpen) {
            NavigationStack { MessagesView(riders: escort.info?.riders ?? [], mine: out.trails.escorts[escort.session]?.escort) }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
    }

    /// Who's out (and the other escorts), in a sheet: Riders on the panel.
    private func ridersList(_ trails: [LiveTrails.Trail], now: Double) -> some View {
        ScrollView {
            VStack(spacing: 6) {
                if escort.on {
                    let with = trails.filter { t in (escort.info?.riders ?? []).contains { $0.lowercased() == t.rider.lowercased() } }
                    if !with.isEmpty { RiderStrip(with: with, here: out.trails.escorts[escort.session]?.points.last, now: now) }
                }
                if trails.isEmpty {
                    Text(out.polledAt == nil ? "Updating…"
                         : "Nobody's live right now. This fills in when someone starts a run with the Downwind Pro app.")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Hold a rider to watch").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(trails) { t in
                    if let st = t.stats(now: now) { card(t, st, watched: watching.contains(t.rider)) }
                }
                // Not yourself: your own escort is the panel's line.
                let escorts = out.trails.escortsShown.filter { !(escort.on && $0.id == escort.session) }
                if !escorts.isEmpty {
                    Text("ESCORTS").font(.caption2.bold()).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    ForEach(escorts) { e in escortCard(e, now: now) }
                }
            }
            .padding(.horizontal, 12)
        }
        .navigationTitle("Riders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { ridersOpen = false } } }
    }

    private func card(_ t: LiveTrails.Trail, _ st: LiveTrails.Stats, watched: Bool) -> some View {
        let color = RiderColor.of(t.rider)
        let me = out.position
        let bearing = me.map { Geo.bearing($0.lat, $0.lon, st.last.lat, st.last.lon) }
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text((t.emoji.map { $0 + " " } ?? "") + t.rider).font(.headline)
                    if watched {
                        Image(systemName: "eye.fill").font(.caption).foregroundStyle(color)
                            .accessibilityLabel("Watching")
                    }
                    // The foil last, so it's what gives way when the line is full (#60).
                    Text(([t.spot.flatMap { Spot(rawValue: $0)?.label }, Self.when(t, st), t.foil] as [String?])
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let m = t.message {
                    Text(OutText.said(m)).font(.subheadline.bold()).foregroundStyle(m.urgent ? .red : .primary)
                }
                if t.offCourse, let off = t.route?.offWords {
                    Label(off, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold()).foregroundStyle(.orange).lineLimit(1).minimumScaleFactor(0.8)
                }
                if let place = t.place(speed: st.speed) {
                    Text(place).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                }
                if let to = t.heading {
                    Text(to).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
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
            VStack(spacing: 6) {
                NavigationLink(value: t.rider) {
                    Pointer(bearing: bearing, heading: out.heading, color: color).frame(width: 40, height: 40)
                }
                .accessibilityLabel("Which way to \(t.rider)")
                if !t.isReplay { ArrivalBell(rider: t.rider, showMinutes: true) }  // #75
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(t.message?.urgent == true ? Color.red.opacity(0.18)
                                                           : Color(.secondarySystemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.message?.urgent == true ? .red : color,
                                                          lineWidth: watched || t.message?.urgent == true ? 2 : 0))
        .contentShape(Rectangle())
        .onLongPressGesture { toggle(t.rider) }
        .onTapGesture { openRun = t.rider }
    }

    private func escortCard(_ e: LiveTrails.EscortTrail, now: Double) -> some View {
        let p = e.points.last!
        let me = out.position
        let place = Beach.describe(lat: p.lat, lon: p.lon, course: nil, moving: false, beaches: Beach.all).here
        return HStack(spacing: 10) {
            Text(e.escort.icon).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.escort.title).font(.headline).lineLimit(1)
                Text([place.isEmpty ? nil : place, "\(OutText.age(max(0, now - p.t))) ago"].compactMap { $0 }
                        .joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let w = e.escort.with { Text(w).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let me {
                    let b = Geo.bearing(me.lat, me.lon, p.lat, p.lon)
                    let (v, u) = Geo.distance(Geo.meters(me.lat, me.lon, p.lat, p.lon))
                    Text("\(v) \(u) \(Geo.compass(b)) of you").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            // Its messages reach you during a run when it's in one of your crews.
            if LiveAlerts.shared.crewRiders.contains(e.escort.name.lowercased()) {
                Label("Crew", systemImage: "person.3.fill")
                    .font(.caption.bold()).foregroundStyle(.blue)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground)))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation {
                camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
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
        if t.state == "quiet" { return "\(OutText.age(st.age)) ago" }
        if t.finished { return clock.string(from: Date(timeIntervalSince1970: t.ended ?? st.last.t)) }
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

/// The live map as a sheet, optionally centered on one rider (a tapped
/// notification). The poller runs while the sheet is up, whichever page of
/// it shows: the rider page needs it as much as the map.
/// The Live tab: the live map, polling while it's on screen.
struct LiveTab: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    var rider: String?
    let record: RecordButton
    /// The tab is on screen. The phase change at launch reaches this tab
    /// even when another one shows; without this it started polling every
    /// 10 s, with GPS, from launch (found with apps/apple/timing).
    @State private var shown = false

    var body: some View {
        NavigationStack { LiveMapView(focus: rider, record: record).id(rider) }
            .onAppear { shown = true; out.start() }
            .onDisappear { shown = false; out.stop() }
            .onChange(of: phase) { _, p in if p == .active { if shown { out.start() } } else { out.stop() } }
    }
}

struct LiveSheet: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    var rider: String? = nil

    var body: some View {
        NavigationStack { LiveMapView(focus: rider) }
            .onAppear { out.start() }
            .onDisappear { out.stop() }
            .onChange(of: phase) { _, p in if p == .active { out.start() } else { out.stop() } }
    }
}

extension View {
    /// The live map over this view: a sheet on an iPhone, full screen on an
    /// iPad (a sheet there is a small window in the middle).
    func liveSheet(isPresented: Binding<Bool>) -> some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                fullScreenCover(isPresented: isPresented) { LiveSheet() }
            } else {
                sheet(isPresented: isPresented) { LiveSheet() }
            }
        }
    }
}

/// The routes on a map (#169), as live.html draws them: a light yellow
/// corridor between dashed edges, a green start area and a white finish
/// area, each named.
struct RouteLayer: MapContent {
    var routes: [Routes.Route]

    var body: some MapContent {
        ForEach(routes) { r in
            let left = r.left.map(Self.coord), right = r.right.map(Self.coord)
            MapPolygon(coordinates: left + right.reversed())
                .foregroundStyle(Color.yellow.opacity(0.1))
            MapPolyline(coordinates: left)
                .stroke(Color.yellow.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            MapPolyline(coordinates: right)
                .stroke(Color.yellow.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            spot(r.start, name: "\(r.name) start", color: .green)
            spot(r.finish, name: r.finish.name ?? r.name, color: .white)
        }
    }

    @MapContentBuilder
    private func spot(_ s: Routes.Spot, name: String, color: Color) -> some MapContent {
        let c = CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon)
        MapCircle(center: c, radius: s.r > 0 ? s.r : 200)
            .foregroundStyle(color.opacity(0.18))
            .stroke(color.opacity(0.8), lineWidth: 1.5)
        Annotation(name, coordinate: c, anchor: .center) {
            Circle().fill(color).frame(width: 6, height: 6)
        }
    }

    private static func coord(_ p: [Double]) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: p[0], longitude: p[1])
    }
}

/// A red ring growing out of a rider asking for help.
private struct HelpPulse: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Circle().stroke(.red, lineWidth: 3)
            .frame(width: 14, height: 14)
            .scaleEffect(on ? 3 : 1)
            .opacity(on ? 0 : 0.8)
            .onAppear {
                guard !still else { return }
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true }
            }
    }
}
