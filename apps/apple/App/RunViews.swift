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
    /// Every run starts live (Dustin 2026-12-29); off is for this run only.
    @State private var live = true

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
            Toggle("Live", isOn: $live)
            if let p = recorder.problem {
                Text(p).font(.footnote).foregroundStyle(.yellow)
            }
            Button {
                let picks = GearPicks.final(gear, for: choice.activity)
                choice.used(picks, spot: spot)
                choice.starting(at: from)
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
                                         live: live, destination: d)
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
                choice.opened(at: from)
                spot = recorder.nearSpot
                pickGear()
            }
            if !destPicked { dest = from.flatMap { DestinationMemory.get($0) }.map(Self.tag) }
        }
        .onChange(of: from) { _, f in
            if !destPicked { dest = f.flatMap { DestinationMemory.get($0) }.map(Self.tag) }
            choice.at(f)
        }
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

/// While recording (mockup water-messages/mockup-v2.png, 2026-12-25): the
/// crown moves up and down one stack of pages, Water Lock or not. Top to
/// bottom: Need help, the messages (the first one nearest the run pages),
/// route guidance when it's up (#163), the run pages from the phone's
/// setup, and Who's out under the radar page. Stop is a swipe to the left
/// once the crown has cleared Water Lock.
///
/// The stack is its own crown pager rather than a paged TabView: the
/// crown has to move it with Water Lock on, and keep turning up at Need
/// help fills the ring that sends it (MessagePages.swift).
struct RunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var prefs = WatchPrefs.shared
    @ObservedObject private var nearby = Nearby.shared
    @ObservedObject private var messages = RunMessages.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed

    /// One page of the stack.
    enum Slot: Hashable {
        case help(QuickMessage)
        case message(QuickMessage, Int)
        case guide
        case run(Int)
        case whosOut
    }

    /// -1 Stop, 0 the stack.
    @State private var side = 0
    @State private var at: Slot = .run(0)
    /// The crown's place in the stack, in `perPage` units a page (0 = top). Below 0 is the
    /// "keep turning up" past Need help.
    @State private var crown = 0.0
    @State private var placed = false
    @FocusState private var focused: Bool
    /// When the crown last moved, for going back to the run pages.
    @State private var moved = Date()
    /// Turning up past Need help, after holding the crown still: the ring is filling.
    @State private var spinning = false
    /// The slot on screen when the route guidance took over, to go back to.
    @State private var beforeGuide: Slot?
    @State private var locked = true

    /// Crown units past the top to send Need help (about 1½ turns; tune on a watch).
    static let spin = 8.0
    /// Crown units per page in the stack: one unit a page flipped through pages far too
    /// fast (Dustin 2026-12-27). Raise to make page turns slower still.
    static let perPage = 3.0
    /// Need help's crown send (Dustin 2026-12-25: scrolling around must never send it): the crown
    /// held still this long on Need help, then turned up steadily; turning back or stopping for `resetAfter` resets.
    static let still = 3.0
    static let resetAfter = 2.0
    /// Left on a message page this long, the stack goes back to the run pages.
    static let idle = 10.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let n = now(tl.date)
            let screen = prefs.screen
            let guide = GuideScreen.pick(route: recorder.route, place: nearby.place, at: tl.date.timeIntervalSince1970)
            let slots = slots(guide: guide != nil)
            VStack(spacing: 2) {
                // watchOS already shows the time and the Water Lock drop up top;
                // this line is only for something wrong, a pin just dropped, or a message's state.
                if let t = recorder.lastPin, tl.date.timeIntervalSince1970 - t < 3 {
                    Text("📍 Pin \(recorder.pinCount) dropped").font(.caption2).foregroundStyle(.green).lineLimit(1)
                } else if let p = recorder.problem ?? live.refused.map({ "Live off: \($0)" })
                    ?? live.failing.map({ "Live: \($0)" }) ?? gpsWarning(tl.date) {
                    Text(p).font(.caption2).foregroundStyle(.yellow).lineLimit(1)
                } else if case .run = at, case let (s, c)? = RunMessages.status(nil, live: live, now: tl.date) {
                    Text(s).font(.caption2).foregroundStyle(c).lineLimit(1)
                }
                TabView(selection: $side) {
                    StopPage(locked: locked, windFrom: windFrom).tag(-1)
                    stack(slots, n: n, guide: guide, screen: screen, date: tl.date).tag(0)
                }
                .tabViewStyle(.page)
            }
            .onChange(of: slots) { _, s in
                // a page came or went (guidance, the message list): stay on the same one
                place(s.firstIndex(of: at) ?? firstRun(s), in: s)
            }
            .onChange(of: guide?.jump) { was, jump in
                // to it when it comes up or gets worse
                if let jump, jump != was, let i = slots.firstIndex(of: .guide) {
                    if at != .guide { beforeGuide = at }
                    side = 0
                    place(i, in: slots)
                }
            }
            .onChange(of: guide == nil) { _, gone in
                // back to the page they were on once it's gone
                if gone {
                    if at == .guide { place(slots.firstIndex(of: beforeGuide ?? .run(0)) ?? firstRun(slots), in: slots) }
                    beforeGuide = nil
                }
            }
            .onChange(of: tl.date) { _, d in
                // Water Lock blocks touches, so Stop is only a swipe away once it's off.
                let l = WKInterfaceDevice.current().isWaterLockEnabled
                if l != locked { locked = l }
                // the crown back to the pages once nothing covers them (#252)
                if side == 0, !focused, !covered { focused = true }
                // a message page left alone goes back to the run pages
                switch at {
                case .help, .message:
                    if d.timeIntervalSince(moved) > (Self.isHelp(at) ? Self.idle * 2 : Self.idle), !spinning, messages.queued == nil, messages.armedAt == nil {
                        place(firstRun(slots), in: slots)
                    }
                default: break
                }
            }
            .onAppear {
                if !placed {
                    placed = true
                    place(firstRun(slots), in: slots)
                }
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
        .onAppear { nearby.show(wantsNearby); nearby.point(wantsCompass); tell() }
        .onDisappear { nearby.show(false); nearby.point(false); messages.showing = .other }
        .onChange(of: wantsNearby) { _, w in nearby.show(w) }
        .onChange(of: wantsCompass) { _, w in nearby.point(w) }
        .onChange(of: at) { _, _ in tell() }
        .onChange(of: side) { _, _ in tell() }
        // Something full-screen owns the crown while it's up, and the pages
        // underneath must let go of it at once: a turn would turn their pages
        // instead of answering it, and with Water Lock on a tap can't put that
        // right (#252). They take it back once it's gone.
        .onChange(of: covered) { _, c in
            if c { focused = false } else if side == 0 { focused = true }
        }
    }

    /// A full-screen message or the land prompt is over the pages.
    private var covered: Bool {
        recorder.landAsk != nil || nearby.hint(now: Date())?.full == true
    }

    /// The stack, showing the page the crown is on.
    private func stack(_ slots: [Slot], n: RunNow, guide: GuideScreen?, screen: RunScreen, date: Date) -> some View {
        let count = slots.filter { if case .message = $0 { return true } else { return false } }.count
        return ZStack {
            switch at {
            case .help(let q):
                HelpPage(message: q, locked: locked, spin: spinFill, ready: helpReady(date), now: date)
            case .message(let q, let i):
                MessagePage(message: q, index: i, count: count, locked: locked, now: date)
            case .guide:
                if let g = guide { GuideView(screen: g, heading: nearby.heading) }
            case .run(let i):
                if pages.indices.contains(i) {
                    let p = pages[i]
                    if p.layout == .radar {
                        RadarView(now: n)
                    } else {
                        PageView(page: p, now: n, units: screen.showUnits)
                            .environment(\.hrZoneColors, screen.hrZoneColors)
                    }
                }
            case .whosOut:
                WhosOutRunPage(now: n)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(at)
        .transition(.opacity)
        .overlay(alignment: .trailing) { Dots(slots: slots, at: at) }
        // not while something covers them (#252): the crown is its
        .focusable(!covered)
        .focused($focused)
        .digitalCrownRotation($crown, from: slots.first.map(Self.isHelp) == true ? -Self.spin - 0.5 : 0,
                              through: Double(max(slots.count - 1, 0)) * Self.perPage, by: nil,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: false)
        .onChange(of: crown) { was, c in turned(from: was, to: c, slots: slots) }
        // The crown only reaches a focused view. Asking at once on appear can be too
        // early, and a full-screen message (HintView) takes focus and keeps it after it goes.
        .task(id: side) {
            guard side == 0 else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, !covered else { return }
            focused = true
        }
        .onTapGesture { if !covered { focused = true } }
    }

    private static func isHelp(_ s: Slot) -> Bool { if case .help = s { return true } else { return false } }

    /// The stack's pages for this run, top to bottom.
    private func slots(guide: Bool) -> [Slot] {
        let list = prefs.messages.filter { !QuickMessage.clean($0.text).isEmpty }
        var out: [Slot] = list.filter(\.urgent).map { .help($0) }
        let normal = list.filter { !$0.urgent }
        // the first message sits nearest the run pages
        out += normal.enumerated().reversed().map { Slot.message($0.element, $0.offset + 1) }
        if guide { out.append(.guide) }
        for (i, p) in pages.enumerated() {
            out.append(.run(i))
            if p.layout == .radar && !out.contains(.whosOut) { out.append(.whosOut) }
        }
        return out
    }

    private func firstRun(_ slots: [Slot]) -> Int { slots.firstIndex(of: .run(0)) ?? 0 }

    private func place(_ i: Int, in slots: [Slot]) {
        guard slots.indices.contains(i) else { return }
        at = slots[i]
        crown = Double(i) * Self.perPage
        moved = Date()
        spinning = false
    }

    /// How far the Need help ring has filled (shown as soon as it's started).
    private var spinFill: Double { spinning ? max(0.001, min(1, -crown / Self.spin)) : 0 }

    /// The crown has been still long enough on Need help that turning up starts the ring.
    private func helpReady(_ date: Date) -> Bool {
        Self.isHelp(at) && date.timeIntervalSince(moved) >= Self.still
    }

    @State private var drain: Task<Void, Never>?

    private func resetSpin() {
        drain?.cancel()
        let was = spinning
        spinning = false
        if crown != 0 { withAnimation(.easeOut(duration: 0.3)) { crown = 0 } }
        if was { WKInterfaceDevice.current().play(.directionDown) }
    }

    private func turned(from was: Double, to c: Double, slots: [Slot]) {
        let now = Date()
        let stillFor = now.timeIntervalSince(moved)
        moved = now
        if spinning {
            // turning back cancels; so does stopping (the drain below)
            if c > was {
                resetSpin()
                return
            }
            let before = Int(min(1, -was / Self.spin) * 5)
            if -c >= Self.spin {
                spinning = false
                crown = 0
                if case .help(let q) = at { messages.sendNow(q) }
                return
            }
            // a tick at each fifth, so the wrist feels it building
            if Int(-c / Self.spin * 5) > before { WKInterfaceDevice.current().play(.directionUp) }
            drain?.cancel()
            drain = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.resetAfter))
                guard !Task.isCancelled else { return }
                resetSpin()
            }
            return
        }
        if c < 0 {
            // past the top: only on Need help, only after holding still, never mid-scroll
            guard Self.isHelp(at), stillFor >= Self.still, c < was else {
                crown = 0
                return
            }
            spinning = true
            WKInterfaceDevice.current().play(.retry)
            drain?.cancel()
            drain = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.resetAfter))
                guard !Task.isCancelled else { return }
                resetSpin()
            }
            return
        }
        let i = min(slots.count - 1, max(0, Int((c / Self.perPage).rounded())))
        guard slots.indices.contains(i), slots[i] != at else { return }
        withAnimation(.easeOut(duration: 0.15)) { at = slots[i] }
        WKInterfaceDevice.current().play(.click)
    }

    /// Tells the Action button what's on screen.
    private func tell() {
        guard side == 0 else {
            messages.showing = .other
            return
        }
        switch at {
        case .help(let q): messages.showing = .help(q)
        case .message(let q, _): messages.showing = .message(q)
        default: messages.showing = .other
        }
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

    /// The run page on screen, if one is.
    private var runPage: RunPage? {
        guard side == 0, case .run(let i) = at, pages.indices.contains(i) else { return nil }
        return pages[i]
    }

    /// The page on screen has the radar or a Near field, or is Who's out, and
    /// the screen is awake: only then does anything ask about riders nearby.
    private var wantsNearby: Bool {
        guard phase == .active, !dimmed else { return false }
        if side == 0, at == .whosOut { return true }
        guard let p = runPage else { return false }
        return p.layout == .radar || p.slots.contains { $0.field.nearby }
    }

    /// The page on screen has a Land or Beach field, screen awake: their
    /// arrows turn with the compass when standing still.
    private var wantsCompass: Bool {
        guard phase == .active, !dimmed, let p = runPage else { return false }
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
        n.pins = DroppedPin.placed(recorder.record?.pins ?? [], fixes: recorder.record?.fixes ?? [])
        return n
    }
}

/// Under the radar: who's out nearby (the Who's out rows), then the
/// escorts, those in the rider's crews marked so. Its own page now that the
/// crown moves between pages; as many as fit, nearest first.
private struct WhosOutRunPage: View {
    let now: RunNow
    static let fit = 4

    var body: some View {
        let rows = now.nearby
        let escorts = now.escorts
        VStack(alignment: .leading, spacing: 4) {
            Text("Who's out").font(.caption2).foregroundStyle(.secondary)
            if rows.isEmpty && escorts.isEmpty {
                Text("Nobody else out nearby").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(Self.fit)) { r in OutRowView(row: r, heading: now.heading) }
            if rows.count > Self.fit {
                Text("+\(rows.count - Self.fit) more").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(escorts.prefix(2)) { e in
                VStack(alignment: .leading, spacing: 2) {
                    EscortRowView(row: e, heading: now.heading)
                    EscortCrewBadge(name: e.escort.name)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 6)
    }
}

/// Where the crown is in the stack: a dot per page, Need help in red.
private struct Dots: View {
    let slots: [RunView.Slot]
    let at: RunView.Slot

    var body: some View {
        VStack(spacing: 3) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, s in
                let on = s == at
                Capsule()
                    .fill(color(s, on))
                    .frame(width: 4, height: on ? 9 : 4)
            }
        }
        .padding(.trailing, 1)
        .allowsHitTesting(false)
    }

    private func color(_ s: RunView.Slot, _ on: Bool) -> Color {
        if case .help = s { return on ? .red : .red.opacity(0.5) }
        return on ? .white : .gray.opacity(0.5)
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
                Text(Units.current.distanceKm(st.meters / 1000, 1)).font(.system(size: 34, weight: .bold).monospacedDigit())
                Text(facts(rec, st)).font(.footnote).foregroundStyle(.secondary)
                // the rest of its numbers: on foil, best km, foiling HR (#244)
                if let u = uploads.log[id] { RunStatsCard(upload: u) }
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
        if let b = st.best { out.append("top " + Units.current.speed(b * 3.6)) }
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
/// each one stands; a tap shows its numbers (#244). On the You page.
struct RecentRuns: View {
    @EnvironmentObject var uploads: RunUploads

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Runs").font(.headline)
            if uploads.log.uploads.isEmpty {
                Text("None recorded on this watch yet.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(uploads.log.uploads) { u in
                // a tap for its numbers (#244)
                NavigationLink { RecentRunView(upload: u) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(u.fileName.replacingOccurrences(of: ".gpx", with: "")).font(.footnote.bold())
                        Text(([u.summary.map { Units.current.distanceKm($0.meters / 1000, 1) }]
                              + [u.summary?.duration.map { "\(Int(($0 / 60).rounded())) min" }])
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(Self.state(u, uploads)).font(.caption2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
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
