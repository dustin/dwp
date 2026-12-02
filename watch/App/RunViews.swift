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
    @State private var spot: Spot?
    @State private var foil: String?
    @State private var board: String?
    @State private var picked = false

    var body: some View {
        // A List, so each picker is one tidy "Foil  Spitfire ›" row. Gear rows
        // only show once the phone has sent a gear list (a rider with runs).
        List {
            if !prefs.foils.isEmpty {
                Picker("Foil", selection: $foil) {
                    ForEach(prefs.foils, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            if !prefs.boards.isEmpty {
                Picker("Board", selection: $board) {
                    ForEach(prefs.boards, id: \.self) { Text($0).tag(Optional($0)) }
                    Text("None").tag(String?.none)
                }
            }
            Toggle("Live", isOn: Binding(get: { prefs.live }, set: { prefs.live = $0 }))
            if let p = recorder.problem {
                Text(p).font(.footnote).foregroundStyle(.yellow)
            }
            Button {
                prefs.used(spot: spot, foil: foil, board: board)
                // The spot comes from GPS (Recorder: nearest within 15 km, else none).
                Task { await recorder.start(spot: nil, foil: foil, board: board, live: prefs.live) }
            } label: {
                Text("Start").font(.title3.bold()).frame(maxWidth: .infinity)
            }
            .listRowBackground(RoundedRectangle(cornerRadius: 12).fill(Color.green))
            .foregroundStyle(.black)
        }
        .onAppear {
            recorder.locate()
            Task { await recorder.askPermissions() }
            if !picked {
                picked = true
                spot = recorder.nearSpot
                pickGear()
            }
        }
        .onChange(of: recorder.here) { _, _ in
            if let s = recorder.nearSpot, s != spot {
                spot = s
                pickGear()
            }
        }
    }

    private func pickGear() {
        foil = prefs.foil(at: spot)
        board = prefs.board(at: spot)
    }
}

/// While recording: Stop on the left, then the pages. Water Lock blocks
/// touches; once the crown clears it, swipe right for Stop.
struct RunView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var store: Store
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var prefs = WatchPrefs.shared
    @State private var page = 0
    @State private var locked = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let n = now(tl.date)
            let screen = prefs.screen
            VStack(spacing: 2) {
                // watchOS already shows the time and the Water Lock drop up top;
                // this line is only for something wrong.
                if let p = recorder.problem ?? live.refused.map({ "Live off: \($0)" })
                    ?? live.failing.map({ "Live: \($0)" }) ?? gpsWarning(tl.date) {
                    Text(p).font(.caption2).foregroundStyle(.yellow).lineLimit(1)
                }
                TabView(selection: $page) {
                    StopPage(locked: locked).tag(-1) // left of the pages, like Workout's controls
                    ForEach(Array(screen.pages.enumerated()), id: \.element.id) { i, p in
                        PageView(page: p, now: n).tag(i)
                    }
                }
                .tabViewStyle(.page)
            }
            .onChange(of: tl.date) { _, _ in
                // Water Lock blocks touches, so pages only change once it's off.
                let l = WKInterfaceDevice.current().isWaterLockEnabled
                if l != locked { locked = l }
            }
        }
        .ignoresSafeArea(edges: .bottom)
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
        let lead = recorder.record?.header.spot.flatMap { store.feeds[$0]?.lead }
        return RunNow(now: date, started: Date(timeIntervalSince1970: st.started),
                      heartRate: recorder.heartRate?.bpm,
                      heartRateAt: recorder.heartRate.map { Date(timeIntervalSince1970: $0.t) },
                      speed: st.speed(now: t), max5: st.max5(now: t), best: st.best, meters: st.meters,
                      windAvg: lead?.avg, windDir: lead?.dir, windAge: lead.map { TimeInterval($0.age) },
                      sharing: recorder.live && live.refused == nil, liveSentAt: live.sentAt,
                      lastFixAt: recorder.lastFix.map { Date(timeIntervalSince1970: $0.t) },
                      accuracy: recorder.lastFix?.acc)
    }
}

/// One page: its layout's slots.
struct PageView: View {
    let page: RunPage
    let now: RunNow

    var body: some View {
        let s = page.slots
        switch page.layout {
        case .one:
            Cell(slot: s[0], now: now, size: 64)
        case .two:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 40)
                Cell(slot: s[1], now: now, size: 40)
            }
        case .three:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 48).layoutPriority(1)
                HStack(spacing: 4) {
                    Cell(slot: s[1], now: now, size: 24)
                    Cell(slot: s[2], now: now, size: 24)
                }
            }
        case .four:
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Cell(slot: s[0], now: now, size: 28)
                    Cell(slot: s[1], now: now, size: 28)
                }
                GridRow {
                    Cell(slot: s[2], now: now, size: 28)
                    Cell(slot: s[3], now: now, size: 28)
                }
            }
        }
    }
}

private struct Cell: View {
    let slot: Slot
    let now: RunNow
    let size: CGFloat

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .yellow
            : slot.field.isSpeed ? .green : slot.field == .heartRate ? .red : .white
        VStack(alignment: .leading, spacing: 0) {
            Text(slot.field.short).font(.system(size: 10, weight: .semibold)).foregroundStyle(color.opacity(0.8))
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(f.value).font(.system(size: size, weight: .bold).monospacedDigit())
                    .minimumScaleFactor(0.5).lineLimit(1)
                Text(f.unit).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .foregroundStyle(color)
        }
        .opacity(f.dim ? 0.45 : 1)
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
    }
}

/// Hold the ring for 2 s to stop; letting go early keeps recording.
private struct StopPage: View {
    @EnvironmentObject var recorder: Recorder
    var locked: Bool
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
                Button("Done") { recorder.dismiss() }
            }
            .padding(.horizontal, 4)
        }
        .onAppear { uploads.kick() }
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
        case .failed: return "❌ " + (u.report?.why ?? "Failed")
        case .held, .backup: return "📱 Phone's copy"  // phone-only states; never on the watch
        }
    }
}
