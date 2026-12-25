import DwpFeed
import SwiftUI
import WatchKit

// The run screens (mockup: "Watch run screens" artifact): Start, the run
// pages from the phone's setup (WatchPrefs.screen), Stop, and the summary.

/// Gear (once there's a history) and Live, then Start. No spot to pick:
/// the run's spot comes from where the watch is. Opened by
/// the Action button or downwindpro://run, over whatever's on screen; it
/// never starts a run by itself.
struct StartRunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @ObservedObject private var prefs = WatchPrefs.shared
    @ObservedObject private var choice = RunChoiceStore.shared
    @State private var spot: Spot?
    /// The gear for this run, per kind: the guess until they pick.
    @State private var gear: [String: String] = [:]
    @State private var picked = false
    @State private var gearPicked = false
    /// Where they're headed (#62), by beach name: the one last picked from
    /// this start beach until they pick.
    @State private var dest: String?
    @State private var destPicked = false
    /// Routes (#160), kept here so the list redraws when they've loaded:
    /// a screen drawn before the launch load finished would never show them.
    @State private var routes: Routes? = Routes.last

    private var here: (lat: Double, lon: Double)? {
        recorder.here.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }
    /// The beach they're starting from: the nearest, within 2 km.
    private var from: String? { here.flatMap { DestinationMemory.start(Fix(t: 0, lat: $0.lat, lon: $0.lon)) } }

    /// The picker's tag for a destination: a route's "route:<id>", else the beach's name.
    static func tag(_ d: Destination) -> String { d.route.map { "route:" + $0 } ?? d.name }

    var body: some View {
        // The approved order (#100): activity, gear, Heading to, Live, Start.
        List {
            ActivityLine()
            GearLine(activity: choice.activity, gear: choice.gear,
                     picks: Binding(get: { gear }, set: { gear = $0; gearPicked = true }))
            Picker("Heading to", selection: Binding(get: { dest }, set: { dest = $0; destPicked = true })) {
                Text("None").tag(String?.none)
                ForEach(Beach.destinations(near: here, routes: routes), id: \.name) { Text($0.name).tag(Optional($0.name)) }
                // Routes starting near here (#160), last under their own heading: the finish, guided along the route.
                let choices = Beach.routeChoices(near: here, routes: routes)
                if !choices.isEmpty {
                    Section("Courses") {
                        ForEach(choices) { r in
                            Text("\(r.finish.name ?? r.name) · \(r.name)").tag(Optional("route:" + r.route))
                        }
                    }
                }
            }
            Toggle("Live", isOn: Binding(get: { prefs.live }, set: { prefs.live = $0 }))
            if let p = recorder.problem {
                Text(p).font(.footnote).foregroundStyle(.yellow)
            }
            Button {
                let picks = GearPicks.final(gear, for: choice.activity)
                choice.used(picks, spot: spot)
                let d: Destination? = dest.flatMap { n in
                    if n.hasPrefix("route:") {
                        return routes?.routes.first { "route:" + $0.route == n }.map { Destination($0) }
                    }
                    return Beach.all.first { $0.name == n }.map { Destination($0) }
                }
                if destPicked, let f = from { DestinationMemory.set(d, for: f) }
                // The spot comes from GPS (Recorder: nearest within 15 km, else none).
                Task {
                    await recorder.start(spot: nil, choice: choice.choice, activity: choice.activity, gear: picks,
                                         live: prefs.live, destination: d)
                }
            } label: {
                Text("Start").font(.title3.bold()).frame(maxWidth: .infinity)
            }
            .listRowBackground(RoundedRectangle(cornerRadius: 12).fill(Color.green))
            .foregroundStyle(.black)
        }
        .task { if let r = await Routes.load() { routes = r } }
        .onAppear {
            recorder.locate()
            Task { await recorder.askPermissions() }
            if !picked {
                picked = true
                spot = recorder.nearSpot
                pickGear()
            }
            if !destPicked { dest = from.flatMap { DestinationMemory.get($0) }.map(Self.tag) }
        }
        .onChange(of: from) { _, f in if !destPicked { dest = f.flatMap { DestinationMemory.get($0) }.map(Self.tag) } }
        .onChange(of: recorder.here) { _, _ in
            if let s = recorder.nearSpot, s != spot {
                spot = s
                pickGear()
            }
        }
        // Another activity takes other gear: guess again, picked or not.
        .onChange(of: choice.choice.slug) { _, _ in
            gearPicked = false
            pickGear()
        }
        .onChange(of: choice.gear) { _, _ in pickGear() }
    }

    private func pickGear() {
        if !gearPicked { gear = choice.guess(spot: spot) }
    }
}

/// While recording: the pages, then Stop just off their left edge, then the
/// messages behind Stop (dwp #134). Water Lock blocks touches; once the
/// crown clears it, swipe right for Stop.
struct RunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var prefs = WatchPrefs.shared
    @ObservedObject private var nearby = Nearby.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    /// The route guidance page's tag (#163): between Stop (-1) and the first page (0).
    static let guidePage = -3
    @State private var page = 0
    /// The page on screen when the route guidance took over, to go back to.
    @State private var beforeGuide: Int?
    @State private var locked = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let n = now(tl.date)
            let screen = prefs.screen
            let guide = GuideScreen.pick(route: recorder.route, place: nearby.place, at: tl.date.timeIntervalSince1970)
            VStack(spacing: 2) {
                // watchOS already shows the time and the Water Lock drop up top;
                // this line is only for something wrong, or a pin just dropped.
                if let t = recorder.lastPin, tl.date.timeIntervalSince1970 - t < 3 {
                    Text("📍 Pin \(recorder.pinCount) dropped").font(.caption2).foregroundStyle(.green).lineLimit(1)
                } else if let p = recorder.problem ?? live.refused.map({ "Live off: \($0)" })
                    ?? live.failing.map({ "Live: \($0)" }) ?? gpsWarning(tl.date) {
                    Text(p).font(.caption2).foregroundStyle(.yellow).lineLimit(1)
                }
                TabView(selection: $page) {
                    // Stop is the page nearest the run pages, like Workout's
                    // controls; the messages are one further out.
                    QuickMessagesView(messages: prefs.messages, locked: locked, destination: false,
                                      windFrom: windFrom).tag(-2)
                    StopPage(locked: locked, windFrom: windFrom).tag(-1)
                    // Near or off the route, or just back (#163), or an escort's place (#160): a page
                    // between Stop and the first, turned to when it comes up, so the rest stay a swipe away.
                    if let g = guide {
                        GuideView(screen: g, heading: nearby.heading).tag(Self.guidePage)
                    }
                    ForEach(Array(pages.enumerated()), id: \.element.id) { i, p in
                        if p.layout == .radar {
                            RadarPage(now: n).tag(i)
                        } else {
                            PageView(page: p, now: n, units: screen.showUnits).tag(i)
                                .environment(\.hrZoneColors, screen.hrZoneColors)
                        }
                    }
                }
                .tabViewStyle(.page)
            }
            .onChange(of: guide?.jump) { was, jump in
                // to it when it comes up or gets worse
                if let jump, jump != was {
                    if page != Self.guidePage { beforeGuide = page }
                    page = Self.guidePage
                }
            }
            .onChange(of: guide == nil) { _, gone in
                // back to the page they were on once it's gone
                if gone {
                    if page == Self.guidePage { page = beforeGuide ?? 0 }
                    beforeGuide = nil
                }
            }
            .onChange(of: tl.date) { _, _ in
                // Water Lock blocks touches, so pages only change once it's off.
                let l = WKInterfaceDevice.current().isWaterLockEnabled
                if l != locked { locked = l }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .overlay {
            if let beach = recorder.landAsk {
                LandAskView(beach: beach, locked: locked)
            } else if let h = nearby.hint(now: Date()), h.full {
                HintView(hint: h, heading: nearby.heading, course: recorder.route?.course) { nearby.dismissHint(h.hint.id) }
            }
        }
        .onAppear { nearby.show(wantsNearby); nearby.point(wantsCompass) }
        .onDisappear { nearby.show(false); nearby.point(false) }
        .onChange(of: wantsNearby) { _, w in nearby.show(w) }
        .onChange(of: wantsCompass) { _, w in nearby.point(w) }
    }

    /// Where the wind is from (the spot's station), for the downwind pick.
    private var windFrom: Int? {
        recorder.record?.header.spot.flatMap { store.feeds[$0]?.lead?.dir }
    }

    /// The pages for the activity picked at the start (#102).
    private var pages: [RunPage] {
        let h = recorder.record?.header
        return prefs.screen.pages(activity: h?.activity, downwind: h?.downwind, in: RunChoiceStore.shared.activities)
    }

    /// The page on screen has the radar or a Near field, and the screen is
    /// awake: only then does anything ask about riders nearby.
    private var wantsNearby: Bool {
        let ps = pages
        guard phase == .active, !dimmed, ps.indices.contains(page) else { return false }
        let p = ps[page]
        return p.layout == .radar || p.slots.contains { $0.field.nearby }
    }

    /// The page on screen has a Land or Beach field, screen awake: their
    /// arrows turn with the compass when standing still.
    private var wantsCompass: Bool {
        let ps = pages
        guard phase == .active, !dimmed, ps.indices.contains(page) else { return false }
        let p = ps[page]
        return p.slots.contains { $0.field.place }
    }

    /// Always on the top line, whatever the pages hold: no fix, or a stale one.
    private func gpsWarning(_ date: Date) -> String? {
        guard let f = recorder.lastFix else {
            return "No GPS yet (location \(recorder.locationAuth), \(recorder.callbacks) updates)"
        }
        let age = date.timeIntervalSince1970 - f.t
        return age > 5 ? "GPS lost \(Int(age))s" : nil
    }

    private func now(_ date: Date) -> RunNow {
        let st = recorder.stats
        let t = date.timeIntervalSince1970
        let h = recorder.record?.header
        let w = WindEnds.winds(spot: h?.spot, feed: h?.spot.flatMap { store.feeds[$0] },
                               start: recorder.record?.fixes.first.map { ($0.lat, $0.lon) },
                               dest: h?.destination.map { ($0.lat, $0.lon) })
        var n = RunNow(now: date, started: Date(timeIntervalSince1970: st.started),
                      heartRate: recorder.heartRate?.bpm,
                      heartRateAt: recorder.heartRate.map { Date(timeIntervalSince1970: $0.t) },
                      speed: st.speed(now: t), max5: st.max5(now: t), best: st.best, meters: st.meters,
                      windTop: w.top, windEnd: w.end,
                      sharing: recorder.live && live.refused == nil, liveSentAt: live.sentAt,
                      lastFixAt: recorder.lastFix.map { Date(timeIntervalSince1970: $0.t) },
                      accuracy: recorder.lastFix?.acc)
            .with(nearby: nearby, now: date)
        n.hrZones = recorder.hrZones
        n.onFoilMeters = st.foil.meters
        n.paddleUps = st.foil.paddleUps
        n.eta = Eta.of(recorder.record?.fixes ?? [], dest: h?.destination)
        if let f = recorder.lastFix {
            n.whereabouts = Whereabouts(lat: f.lat, lon: f.lon, land: Land.bundled(), beaches: Beach.all)
        }
        n.route = recorder.route
        return n
    }
}

/// The radar, and once the crown has cleared Water Lock, scroll down for
/// who's out nearby (the Who's out rows), then the escorts, each with its
/// Trust button (Dustin 2026-12-24: couldn't trust an escort mid-run; Out
/// now isn't there during a run). As on Wear OS.
///
/// The crown does the scrolling, one step per rider (a wet screen won't
/// swipe, Dustin 2026-12-05): the page takes the crown's focus itself
/// rather than leaving it to the scroll view inside the paged TabView,
/// which didn't get it.
private struct RadarPage: View {
    let now: RunNow
    @State private var crown = 0.0
    @FocusState private var focused: Bool

    var body: some View {
        let rows = now.nearby
        let escorts = now.escorts
        let steps = rows.count + escorts.count
        GeometryReader { g in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 6) {
                        RadarView(now: now).frame(height: g.size.height).id(0)
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                            OutRowView(row: r, heading: now.heading).id(i + 1)
                        }
                        ForEach(Array(escorts.enumerated()), id: \.element.id) { i, e in
                            VStack(alignment: .leading, spacing: 2) {
                                EscortRowView(row: e, heading: now.heading)
                                EscortTrustButton(name: e.escort.name)
                            }
                            .id(rows.count + i + 1)
                        }
                    }
                }
                .scrollDisabled(true)  // the crown moves it; a wet swipe only fought it
                .focusable()
                .focused($focused)
                .digitalCrownRotation($crown, from: 0, through: Double(max(steps, 1)), by: 1,
                                      sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                .onChange(of: crown) { _, c in
                    let i = min(steps, max(0, Int(c.rounded())))
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(i, anchor: i == 0 ? .top : .center) }
                }
                .onChange(of: steps) { _, n in if crown > Double(n) { crown = Double(n) } }
            }
        }
        .onAppear { focused = true }
    }
}

/// Ashore at a beach after being out (#141): stop, or keep going. Over the
/// run pages; while Water Lock is on it only says to hold the crown.
private struct LandAskView: View {
    @EnvironmentObject var recorder: Recorder
    let beach: String
    let locked: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if locked {
                VStack(spacing: 6) {
                    Image(systemName: "figure.walk").font(.title2).foregroundStyle(.secondary)
                    Text("Landed at \(beach)?").font(.headline).multilineTextAlignment(.center)
                    Text("Hold the crown to answer").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Landed at \(beach)").font(.headline)
                        Text("Stop recording? \(summary)").font(.footnote).foregroundStyle(.secondary)
                        Button("Stop", role: .destructive) { Task { await recorder.stop() } }
                            .buttonStyle(.borderedProminent).tint(.red)
                        Button("Keep going") {
                            recorder.keepGoing()
                            WKInterfaceDevice.current().enableWaterLock()
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
        }
    }

    private var summary: String {
        let st = recorder.stats
        let (n, u) = Geo.distance(st.meters)
        let s = Int(Date().timeIntervalSince1970 - st.started)
        return "\(n) \(u) · \(s / 3600):" + String(format: "%02d:%02d", s / 60 % 60, s % 60)
    }
}

/// Hold the ring for 2 s to stop; letting go early keeps recording. Below
/// it, where you're headed (dwp #134) and the rest of the run's controls.
private struct StopPage: View {
    @EnvironmentObject var recorder: Recorder
    var locked: Bool
    /// Where the wind is from (the spot's station), for the downwind pick.
    var windFrom: Int?
    @State private var progress = 0.0
    static let hold = 2.0

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Color.red.opacity(0.25), lineWidth: 8)
                    Circle().trim(from: 0, to: progress).stroke(Color.red, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("Hold").font(.headline).foregroundStyle(.red)
                }
                .frame(width: 90, height: 90)
                .contentShape(Circle())
                .onLongPressGesture(minimumDuration: Self.hold) {
                    Task { await recorder.stop() }
                } onPressingChanged: { pressing in
                    withAnimation(pressing ? .linear(duration: Self.hold) : .easeOut(duration: 0.2)) {
                        progress = pressing ? 1 : 0
                    }
                }
                Text("Hold 2 s to stop. Let go early and it keeps recording.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                DestinationRow(locked: locked, windFrom: windFrom)
                Toggle("Live", isOn: Binding(get: { recorder.live }, set: { recorder.setLive($0) }))
                if !locked {
                    Button {
                        WKInterfaceDevice.current().enableWaterLock()
                    } label: {
                        Label("Lock again", systemImage: "drop.fill")
                    }
                }
            }
            .padding(.horizontal, 6)
        }
    }
}

/// After Stop: the run in a few numbers and where it stands.
struct RunSummaryView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var uploads: RunUploads
    @EnvironmentObject var live: LiveSender
    let id: String
    /// The run this one went to, for How was it (#71).
    @State private var run: String?

    var body: some View {
        let rec = recorder.record
        let st = recorder.stats
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Run saved").font(.headline)
                Text(String(format: "%.1f km", st.meters / 1000)).font(.system(size: 34, weight: .bold).monospacedDigit())
                Text(facts(rec, st)).font(.footnote).foregroundStyle(.secondary)
                Text(state).font(.footnote)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.15)))
                HStack {
                    Text("Health")
                    Spacer()
                    Text(recorder.savedToHealth ? "Saved" : "Saving…").foregroundStyle(recorder.savedToHealth ? .green : .secondary)
                }
                .font(.footnote)
                if let p = recorder.problem { Text(p).font(.footnote).foregroundStyle(.yellow) }
                if let r = live.refused { Text("Live was off: \(r)").font(.footnote).foregroundStyle(.yellow) }
                RateRun(run: run)
                Button("Done") { recorder.dismiss() }
            }
            .padding(.horizontal, 4)
        }
        .onAppear {
            uploads.kick()
            if let rec {
                run = Runs.shared.recorded(spot: rec.header.spot, start: Date(timeIntervalSince1970: rec.header.started),
                                           end: Date(timeIntervalSince1970: rec.ended ?? rec.lastTime))
            }
        }
    }

    private func facts(_ rec: RunRecord?, _ st: RunStats) -> String {
        var out: [String] = []
        if let rec, let end = rec.ended { out.append(Slot.clockText(end - rec.header.started)) }
        if let b = st.best { out.append(String(format: "top %.1f km/h", b * 3.6)) }
        let beats = rec?.beats.map(\.bpm) ?? []
        if !beats.isEmpty { out.append("avg HR \(Int((beats.reduce(0, +) / Double(beats.count)).rounded()))") }
        return out.joined(separator: " · ")
    }

    private var state: String {
        guard let u = uploads.log[id] else { return "⏳ Saving" }
        return RecentRuns.state(u, uploads)
    }
}

/// The runs recorded on this watch (the last 10), newest first, with where
/// each one stands. On the You page.
struct RecentRuns: View {
    @EnvironmentObject var uploads: RunUploads

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Runs").font(.headline)
            if uploads.log.uploads.isEmpty {
                Text("None recorded on this watch yet.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(uploads.log.uploads) { u in
                VStack(alignment: .leading, spacing: 1) {
                    Text(u.fileName.replacingOccurrences(of: ".gpx", with: "")).font(.footnote.bold())
                    Text(([u.summary.map { String(format: "%.1f km", $0.meters / 1000) }]
                          + [u.summary?.duration.map { "\(Int(($0 / 60).rounded())) min" }])
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(Self.state(u, uploads)).font(.caption2)
                }
            }
        }
        .onAppear { uploads.kick() }
    }

    @MainActor
    static func state(_ u: Upload, _ uploads: RunUploads) -> String {
        switch u.state {
        case .accepted:
            if (uploads.notLinkedUntil ?? .distantPast) > Date() {
                return uploads.atPhone(u.id) ? "📱 With your phone, which sends it" : "⏳ Waiting for your phone"
            }
            return "⏳ Sending to downwind.pro"
        case .queued: return "⏳ Waiting to import"
        case .importing: return "⏳ Importing"
        case .done: return "✅ " + (u.report?.text?.components(separatedBy: "\n").first ?? "Imported")
        case .trial: return "🧪 Kept for comparison"
        case .failed:
            // a try of this one is coming, or it has tried enough (dwp #84)
            let end = u.report?.why.map { ": " + $0 } ?? ""
            if u.retryAt != nil { return "⏳ Will try again\(end)" }
            if u.stuck == true { return "❌ Needs a look\(end)" }
            return "❌ " + (u.report?.why ?? "Failed")
        case .held, .backup: return "📱 Phone's copy"  // phone-only states; never on the watch
        }
    }
}
