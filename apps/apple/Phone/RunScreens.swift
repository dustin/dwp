import DwpFeed
import SwiftUI

// Recording on the phone and who's out (mockup: "Phone recording and Out
// now" artifact): Start, the run pages (the same setup as the watch's,
// RunScreenStore), the summary, and the big arrow to one rider. The live
// map (Out now) is LiveMap.swift.

/// What the run is, its gear, where it's headed and Live, then Start
/// (#100). The spot comes from where the phone is.
struct StartRunSheet: View {
    @EnvironmentObject var recorder: Recorder
    @ObservedObject private var choice = RunChoiceStore.shared
    /// Every run starts live (Dustin 2026-12-29); off is for this run only.
    @State private var live = true
    /// The gear for this run, per kind: the guess until they pick.
    @State private var gear: [String: String] = [:]
    @State private var gearPicked = false
    @Environment(\.dismiss) private var dismiss
    /// Where they're headed (#62): the one last picked from this start beach until they pick.
    @State private var dest: Destination?
    @State private var destPicked = false
    @State private var picking = false

    private var here: (lat: Double, lon: Double)? {
        recorder.here.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }
    /// The beach they're starting from: the nearest, within 2 km.
    private var from: String? { here.flatMap { DestinationMemory.start(Fix(t: 0, lat: $0.lat, lon: $0.lon)) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ActivityLine()
                    // New or Unspecified: the run goes in as typed, or
                    // without one, and can be changed on the You page.
                    GearLine(activity: choice.activity, gear: choice.gear,
                             picks: Binding(get: { gear }, set: { gear = $0; gearPicked = true }), allowNew: true)
                    Button { picking = true } label: {
                        LabeledContent("Heading to", value: dest?.name ?? "Not set")
                    }
                    .foregroundStyle(.primary)
                    Toggle("Share live", isOn: $live)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Only downwinds count toward your stats.")
                        if Pairing.watchRecordingNow {
                            Text("Your watch is recording this run too. Both copies upload, and they become one run with your watch's heart rate.")
                        }
                    }
                }
                if let p = recorder.problem {
                    Section { Text(p).foregroundStyle(.orange) }
                }
                Section {
                    Button {
                        let picks = GearPicks.final(gear, for: choice.activity)
                        choice.used(picks, spot: recorder.nearSpot)
                        choice.starting(at: from)
                        recorder.start(spot: nil, choice: choice.choice, gear: picks, live: live, destination: dest)
                        if destPicked, let f = from { DestinationMemory.set(dest, for: f) }
                        dismiss()
                    } label: {
                        Text("Start").font(.title2.bold()).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .listRowBackground(Color.green)
                    .foregroundStyle(.black)
                } footer: {
                    Text("Recording carries on with the screen locked or the phone in a bag.")
                }
            }
            .sheet(isPresented: $picking) {
                DestinationList(current: dest, choices: Beach.destinations(near: here), routes: Beach.routeChoices(near: here),
                                suggested: nil, here: here) { d in
                    dest = d
                    destPicked = true
                    picking = false
                }
            }
            .onChange(of: from) { _, f in
                if !destPicked { dest = f.flatMap { DestinationMemory.get($0) } }
                choice.at(f)
            }
            .onChange(of: recorder.nearSpot) { _, _ in pickGear() }
            // Another activity takes other gear: guess again, picked or not.
            .onChange(of: choice.choice.slug) { _, _ in
                gearPicked = false
                pickGear()
            }
            .onChange(of: choice.gear) { _, _ in pickGear() }
            .navigationTitle("New run")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear {
            recorder.locate()
            choice.opened(at: from)
            if !destPicked { dest = from.flatMap { DestinationMemory.get($0) } }
            pickGear()
        }
    }

    private func pickGear() {
        if !gearPicked { gear = choice.guess(spot: recorder.nearSpot) }
    }
}

/// While recording, full screen: status, the pages, Out now and Stop.
struct PhoneRunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var screens = RunScreenStore.shared
    @State private var outNow = false
    @State private var messaging = false
    #if DEBUG
    @State private var faking = false
    #endif
    @State private var page = 0
    /// The page on screen when the route guidance took over, to go back to.
    @State private var beforeGuide: Int?
    /// The route guidance page's tag (#163), before the first page (0).
    static let guidePage = -3
    @ObservedObject private var nearby = Nearby.shared
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var quick = QuickMessagesStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let n = now(tl.date)
            VStack(spacing: 14) {
                HStack {
                    Label("Recording" + (recorder.record?.header.spot.map { " · \($0.label)" } ?? ""),
                          systemImage: "record.circle").foregroundStyle(.red)
                    Spacer()
                    Text(liveText(tl.date)).foregroundStyle(liveColor(tl.date))
                }
                .font(.subheadline)
                if let w = recorder.problem ?? gpsWarning(tl.date) {
                    Text(w).font(.footnote).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let beach = recorder.landAsk {
                    // Ashore after being out (#141).
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Landed at \(beach). Stop recording?").font(.headline)
                        HStack(spacing: 10) {
                            Button { Task { await recorder.stop() } } label: {
                                Text("Stop").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .background(Capsule().fill(Color.red))
                            Button { recorder.keepGoing() } label: {
                                Text("Keep going").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .background(Capsule().fill(Color(.systemGray5)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemGray6)))
                }
                let guide = GuideScreen.pick(route: recorder.route, place: nearby.place, at: tl.date.timeIntervalSince1970)
                TabView(selection: $page) {
                    // Near or off the route, or just back (#163): a page before the first,
                    // turned to when it comes up, so the rest stay a swipe away.
                    if let g = guide {
                        GuideView(screen: g, heading: nearby.heading)
                            .clipShape(RoundedRectangle(cornerRadius: 18)).padding(.bottom, 36).tag(Self.guidePage)
                    }
                    ForEach(Array(pages.enumerated()), id: \.element.id) { i, p in
                        PhonePage(page: p, now: n, units: screens.screen.showUnits).padding(.bottom, 36).tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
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
                .overlay {
                    // An escort's hint or a crew message (#164), over the pages only, so Stop and the rest stay in reach.
                    if let h = n.hint, h.full {
                        HintView(hint: h, heading: nearby.heading, course: recorder.route?.course) {
                            nearby.dismissHint(h.hint.id)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                    }
                }
                DestinationRow(windFrom: windFrom).buttonStyle(.plain)
                HStack(spacing: 10) {
                    Button { outNow = true } label: {
                        Text("Out now").font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .background(Capsule().fill(Color(.systemGray5)))
                    Button { messaging = true } label: {
                        Text("Message").font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .background(Capsule().fill(Color(.systemGray5)))
                    HoldToStop { Task { await recorder.stop() } }
                }
                .buttonStyle(.plain)
                #if DEBUG
                // Debug builds only: a made-up escort's messages and places, to try them on a simulated run (FakeEscort).
                Button("🛠 Fake escort") { faking = true }
                    .font(.subheadline)
                    .confirmationDialog("Fake escort", isPresented: $faking, titleVisibility: .visible) {
                        ForEach(FakeEscort.Pick.allCases) { p in
                            Button(p.words) { nearby.fakeAdd(p) }
                        }
                    } message: {
                        Text("Placed from where you are and the way you're going. Nothing is sent.")
                    }
                #endif
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .preferredColorScheme(.dark)
        .onAppear { nearby.show(wantsNearby); nearby.point(wantsCompass) }
        .onDisappear { nearby.show(false); nearby.point(false) }
        .onChange(of: wantsNearby) { _, w in nearby.show(w) }
        .onChange(of: wantsCompass) { _, w in nearby.point(w) }
        .liveSheet(isPresented: $outNow)
        .sheet(isPresented: $messaging) {
            QuickMessagesView(messages: quick.list, windFrom: windFrom).environmentObject(live).padding()
                .presentationDetents([.medium, .large])
        }
    }

    /// The page on screen has the radar or a Near field, with the app in
    /// front: only then does anything ask about riders nearby.
    private var wantsNearby: Bool {
        let ps = pages
        guard phase == .active, !outNow, !messaging, ps.indices.contains(page) else { return false }
        let p = ps[page]
        return p.layout == .radar || p.slots.contains { $0.field.nearby }
    }

    /// The page on screen has a Land or Beach field, screen awake: their
    /// arrows turn with the compass when standing still.
    private var wantsCompass: Bool {
        let ps = pages
        guard phase == .active, !outNow, !messaging, ps.indices.contains(page) else { return false }
        let p = ps[page]
        return p.slots.contains { $0.field.place }
    }

    private var windFrom: Int? { recorder.record?.header.spot.flatMap { store.feeds[$0]?.lead?.dir } }

    private func liveText(_ date: Date) -> String {
        guard recorder.live else { return "Live off" }
        if Pairing.watchLive { return "Live from your watch" }
        if let r = live.refused { return "Live off: \(r)" }
        guard let s = live.sentAt else { return live.failing.map { "Live: \($0)" } ?? "Live: starting" }
        return "● Live, \(OutText.age(date.timeIntervalSince(s))) ago"
    }

    private func liveColor(_ date: Date) -> Color {
        guard recorder.live, live.refused == nil else { return .secondary }
        if let s = live.sentAt, date.timeIntervalSince(s) < 60 { return .green }
        return Pairing.watchLive ? .green : .orange
    }

    private func gpsWarning(_ date: Date) -> String? {
        guard let f = recorder.lastFix else { return "No GPS yet" }
        let age = date.timeIntervalSince1970 - f.t
        // The phone pauses GPS when it sits still, so only say so once it's long.
        return age > 30 && (recorder.stats.lastMoved.map { date.timeIntervalSince1970 - $0 < 60 } ?? false)
            ? "GPS lost \(Int(age))s" : nil
    }

    private func now(_ date: Date) -> RunNow {
        let st = recorder.stats
        let t = date.timeIntervalSince1970
        let h = recorder.record?.header
        let w = WindEnds.winds(spot: h?.spot, feed: h?.spot.flatMap { store.feeds[$0] },
                               start: recorder.record?.fixes.first.map { ($0.lat, $0.lon) },
                               dest: h?.destination.map { ($0.lat, $0.lon) })
        var n = RunNow(now: date, started: Date(timeIntervalSince1970: st.started),
                      speed: st.speed(now: t), max5: st.max5(now: t), best: st.best, meters: st.meters,
                      windTop: w.top, windEnd: w.end,
                      sharing: recorder.live && live.refused == nil, liveSentAt: live.sentAt,
                      lastFixAt: recorder.lastFix.map { Date(timeIntervalSince1970: $0.t) },
                      accuracy: recorder.lastFix?.acc)
            .with(nearby: nearby, now: date)
        n.eta = Eta.of(recorder.record?.fixes ?? [], dest: h?.destination)
        if let f = recorder.lastFix {
            n.whereabouts = Whereabouts(lat: f.lat, lon: f.lon, land: Land.bundled(), beaches: Beach.all)
        }
        n.onFoilMeters = st.foil.meters
        n.paddleUps = st.foil.paddleUps
        n.route = recorder.route
        n.pins = DroppedPin.placed(recorder.record?.pins ?? [], fixes: recorder.record?.fixes ?? [])
        return n
    }

    /// The pages for the activity picked at the start (#102).
    private var pages: [RunPage] {
        let h = recorder.record?.header
        return screens.screen.pages(activity: h?.activity, downwind: h?.downwind, in: RunChoiceStore.shared.activities)
    }
}

/// One page of the run screen, sized for the phone.
private struct PhonePage: View {
    let page: RunPage
    let now: RunNow
    var units = true

    /// Never index past a short page. (Outside body: a mutating statement
    /// there is a ViewBuilder error.)
    private var slots: [Slot] {
        var fitted = page
        fitted.fit()
        return fitted.slots
    }

    var body: some View {
        let s = slots
        switch page.layout {
        case .one:
            PhoneCell(slot: s[0], now: now, size: 200)
        case .two:
            VStack(spacing: 10) {
                PhoneCell(slot: s[0], now: now, size: 140)
                PhoneCell(slot: s[1], now: now, size: 140)
            }
        case .three:
            GeometryReader { g in
                VStack(spacing: 10) {
                    PhoneCell(slot: s[0], now: now, size: 170).frame(height: (g.size.height - 10) * 0.6)
                    HStack(spacing: 10) {
                        PhoneCell(slot: s[1], now: now, size: 72)
                        PhoneCell(slot: s[2], now: now, size: 72)
                    }
                }
            }
        case .four:
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    PhoneCell(slot: s[0], now: now, size: 90)
                    PhoneCell(slot: s[1], now: now, size: 90)
                }
                GridRow {
                    PhoneCell(slot: s[2], now: now, size: 90)
                    PhoneCell(slot: s[3], now: now, size: 90)
                }
            }
        case .radar:
            RadarView(now: now, big: true)
        case .hero:
            GeometryReader { g in
                let h = g.size.height
                VStack(spacing: 0) {
                    PhoneCell(slot: s[0], now: now, size: 180, units: units, boxed: false).frame(height: h * 0.42)
                    HStack(spacing: 0) {
                        PhoneCell(slot: s[1], now: now, size: 96, units: units, boxed: false)
                        Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 1).padding(.vertical, 12)
                        PhoneCell(slot: s[2], now: now, size: 96, units: units, boxed: false)
                    }
                    .frame(height: h * 0.32)
                    Rectangle().fill(Color.secondary.opacity(0.4)).frame(height: 1)
                    HStack(spacing: 0) {
                        PhoneCell(slot: s[3], now: now, size: 70, units: units, boxed: false)
                        PhoneCell(slot: s[4], now: now, size: 70, units: units, boxed: false)
                    }
                }
            }
        }
    }
}

/// The label small in the corner, the value as big as the cell allows,
/// centered.
private struct PhoneCell: View {
    let slot: Slot
    let now: RunNow
    /// The largest the value gets; smaller when the cell is.
    let size: CGFloat
    var units = true
    var boxed = true

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .orange : slot.field.isSpeed ? .green
            : f.rider.map(RiderColor.of) ?? .white
        GeometryReader { g in
            let fs = max(20, min(units ? size : size * 1.15, (g.size.height - (boxed ? 50 : 34)) * 0.95))
            VStack(spacing: 0) {
                Text(slot.field == .heartRate ? "HR (watch)" : f.label ?? slot.field.short)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let a = f.arrow {
                        Arrow().fill(color).frame(width: fs * 0.5, height: fs * 0.6).rotationEffect(.degrees(a))
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                    }
                    Text(f.value).font(.system(size: fs, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.25).lineLimit(1)
                    if units, !f.unit.isEmpty {
                        Text(f.unit).font(.system(size: max(15, fs * 0.2))).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                if let note = f.note {
                    Text(note).font(.system(size: 16)).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
            .padding(boxed ? 14 : 6)
        }
        .opacity(f.dim ? 0.45 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(boxed ? Color(.systemGray6) : .clear))
    }
}

/// Hold 2 s to stop; letting go early keeps recording.
private struct HoldToStop: View {
    let action: () -> Void
    @State private var progress = 0.0
    static let hold = 2.0

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.red.opacity(0.35))
            GeometryReader { g in Capsule().fill(Color.red).frame(width: max(56, g.size.width * progress)) }
            Text("Hold to stop").font(.headline.bold()).frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("Stop recording")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
        .onLongPressGesture(minimumDuration: Self.hold) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            action()
        } onPressingChanged: { pressing in
            withAnimation(pressing ? .linear(duration: Self.hold) : .easeOut(duration: 0.2)) {
                progress = pressing ? 1 : 0
            }
        }
    }
}

/// After Stop: the run in a few numbers and where its upload stands.
struct PhoneRunSummary: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var uploads: Uploads
    @EnvironmentObject var live: LiveSender
    let id: String
    /// The run this one went to, for How was it (#71).
    @State private var run: String?

    var body: some View {
        let st = recorder.stats
        NavigationStack {
            List {
                Section {
                    Text(String(format: "%.1f km", st.meters / 1000)).font(.system(size: 44, weight: .bold).monospacedDigit())
                    Text(facts(recorder.record, st)).foregroundStyle(.secondary)
                    Text(uploads.log[id].map(UploadText.state) ?? "⏳ Saving")
                }
                if let p = recorder.problem { Section { Text(p).foregroundStyle(.orange) } }
                if let r = live.refused { Section { Text("Live was off: \(r)").foregroundStyle(.orange) } }
                if run != nil { Section { RateRun(run: run) } }
            }
            .navigationTitle("Run saved")
            .onAppear {
                if let rec = recorder.record {
                    run = Runs.shared.recorded(spot: rec.header.spot, start: Date(timeIntervalSince1970: rec.header.started),
                                               end: Date(timeIntervalSince1970: rec.ended ?? rec.lastTime))
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { recorder.dismiss() } } }
        }
    }

    private func facts(_ rec: RunRecord?, _ st: RunStats) -> String {
        var out: [String] = []
        if let rec, let end = rec.ended { out.append(Slot.clockText(end - rec.header.started)) }
        if let b = st.best { out.append(String(format: "top %.1f km/h", b * 3.6)) }
        return out.joined(separator: " · ")
    }
}

/// One rider, big: which way and how far, where, how fast.
struct PhoneRiderView: View {
    @ObservedObject private var out = WhosOut.shared
    let rider: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            if let r = out.rows(now: tl.date).first(where: { $0.rider == rider }) {
                VStack(spacing: 16) {
                    Pointer(bearing: r.bearing, heading: out.heading, color: RiderColor.of(rider))
                        .frame(width: 200, height: 200)
                    if let m = r.meters {
                        let d = Geo.distance(m)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(d.0).font(.system(size: 56, weight: .bold).monospacedDigit())
                            Text(d.1).font(.title3).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Finding where you are…").foregroundStyle(.secondary)
                    }
                    Text(OutText.place(r))
                        .font(.title3).multilineTextAlignment(.center)
                    Text(OutText.facts(r)).foregroundStyle(.secondary)
                    Text(OutText.age(r.age) + " ago").font(.footnote).foregroundStyle(r.age > 60 ? .orange : .secondary)
                }
                .padding()
            } else {
                Text("\(rider) isn't out any more.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(rider)
    }
}
