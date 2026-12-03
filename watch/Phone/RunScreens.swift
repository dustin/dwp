import DwpFeed
import SwiftUI

// Recording on the phone and who's out (mockup: "Phone recording and Out
// now" artifact): Start, the run pages (the same setup as the watch's,
// RunScreenStore), the summary, and the Out now list.

/// Foil, board and Live, then Start. The spot comes from where the phone is.
struct StartRunSheet: View {
    @EnvironmentObject var recorder: Recorder
    @ObservedObject private var gearStore = GearStore.shared
    @AppStorage("run-foil") private var foil = ""
    @AppStorage("run-board") private var board = ""
    @AppStorage("run-live") private var live = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Spot", value: recorder.nearSpot.map { "\($0.label) (you're there)" } ?? "From where you start")
                    if let g = gearStore.gear, !g.foils.isEmpty {
                        Picker("Foil", selection: $foil) {
                            ForEach(g.foils, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Board", selection: $board) {
                            ForEach(g.boards, id: \.self) { Text($0).tag($0) }
                            Text("None").tag("")
                        }
                    }
                    Toggle("Share live", isOn: $live)
                } footer: {
                    if Pairing.watchRecordingNow {
                        Text("Your watch is recording this run too. The phone keeps its copy as a backup, and the watch's (with heart rate) is the one that uploads.")
                    }
                }
                if let p = recorder.problem {
                    Section { Text(p).foregroundStyle(.orange) }
                }
                Section {
                    Button {
                        recorder.start(spot: nil, foil: foil.isEmpty ? nil : foil, board: board.isEmpty ? nil : board,
                                       live: live)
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
            .navigationTitle("New run")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear {
            recorder.locate()
            if let g = gearStore.gear {
                if !g.foils.contains(foil) { foil = g.foils.first ?? "" }
                if !board.isEmpty, !g.boards.contains(board) { board = g.boards.first ?? "" }
            }
        }
    }
}

/// While recording, full screen: status, the pages, Out now and Stop.
struct PhoneRunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var screens = RunScreenStore.shared
    @State private var outNow = false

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
                TabView {
                    ForEach(screens.screen.pages) { p in PhonePage(page: p, now: n).padding(.bottom, 36) }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                HStack(spacing: 10) {
                    Button { outNow = true } label: {
                        Text("Out now").font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .background(Capsule().fill(Color(.systemGray5)))
                    HoldToStop { Task { await recorder.stop() } }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $outNow) { NavigationStack { OutNowView() } }
    }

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
        let lead = recorder.record?.header.spot.flatMap { store.feeds[$0]?.lead }
        return RunNow(now: date, started: Date(timeIntervalSince1970: st.started),
                      speed: st.speed(now: t), max5: st.max5(now: t), best: st.best, meters: st.meters,
                      windAvg: lead?.avg, windDir: lead?.dir, windAge: lead.map { TimeInterval($0.age) },
                      sharing: recorder.live && live.refused == nil, liveSentAt: live.sentAt,
                      lastFixAt: recorder.lastFix.map { Date(timeIntervalSince1970: $0.t) },
                      accuracy: recorder.lastFix?.acc)
    }
}

/// One page of the run screen, sized for the phone.
private struct PhonePage: View {
    let page: RunPage
    let now: RunNow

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

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .orange : slot.field.isSpeed ? .green : .white
        GeometryReader { g in
            let fs = max(20, min(size, (g.size.height - 50) * 0.95))
            VStack(spacing: 0) {
                Text(slot.field == .heartRate ? "HR (watch)" : slot.field.short)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(f.value).font(.system(size: fs, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.25).lineLimit(1)
                    if !f.unit.isEmpty {
                        Text(f.unit).font(.system(size: max(15, fs * 0.2))).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .opacity(f.dim ? 0.45 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemGray6)))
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
            }
            .navigationTitle("Run saved")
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

/// Everyone out, nearest first; tap one for the big arrow.
struct OutNowView: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let rows = out.rows(now: tl.date)
            List {
                if rows.isEmpty {
                    Text(out.polledAt == nil && out.board.asOf == nil ? "Updating…" : "Nobody's out.")
                        .foregroundStyle(.secondary)
                }
                if out.position == nil && !rows.isEmpty {
                    Text("Finding where you are…").foregroundStyle(.secondary)
                }
                ForEach(rows) { r in
                    NavigationLink(value: r.rider) {
                        HStack(spacing: 12) {
                            Pointer(bearing: r.bearing, heading: out.heading, color: RiderColor.of(r.rider))
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.rider.capitalized).font(.headline)
                                Text(OutText.line(r)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            if let m = r.meters {
                                let d = Geo.distance(m)
                                VStack(alignment: .trailing, spacing: 0) {
                                    Text(d.0).font(.title3.bold().monospacedDigit())
                                    Text(d.1).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .opacity(r.ended || r.replayOf != nil ? 0.5 : 1)
                    }
                }
            }
            .navigationTitle("Out now")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text(out.failing ? "Can't update" : out.polledAt.map { "updated \(OutText.age(tl.date.timeIntervalSince($0))) ago" } ?? "")
                        .font(.caption).foregroundStyle(out.failing ? .orange : .secondary)
                }
            }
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
}

/// One rider, big: which way and how far, where, how fast.
private struct PhoneRiderView: View {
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
                Text("\(rider.capitalized) isn't out any more.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(rider.capitalized)
    }
}
