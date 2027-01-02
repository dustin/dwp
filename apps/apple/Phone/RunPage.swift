import Charts
import DwpFeed
import MapKit
import SwiftUI

/// One run, as the site's run page has it (dwp #104): the map with a
/// finger scrub that drives the readout, at a glance, speed, heart rate
/// zones, splits, the wind and buoy, and who rode along. The numbers come
/// from runs.csv and publish's run.json (worked out by the site's own
/// code); only what follows the finger is worked out here. Everything is
/// drawn from cached files at once and refreshed in the background.
struct RunPageView: View {
    @EnvironmentObject var account: Runs
    @ObservedObject private var store = RiderRuns.shared
    @ObservedObject private var edits = RunEdits.shared
    @ObservedObject private var choices = RunChoiceStore.shared
    let id: String
    @State private var track: [TrackPoint] = []
    @State private var detail: RunDetail?
    /// The ocean current along the run (dwp #241), for Conditions; nil for runs it doesn't cover.
    @State private var current: RunCurrent?
    @State private var loading = true
    @State private var scrub: Double?
    @State private var fullMap = false
    @State private var allSplits = false
    /// When a trim change was asked for, to look for it on the CDN.
    @State private var trimSent: Date?
    /// The top speed's sheet: drop it as a GPS glitch, or put drops back.
    @State private var glitch = false
    /// Edit run: activity, Downwind and gear.
    @State private var editing = false
    /// Delete…: asked once, then gone from this phone's runs.
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    /// Compare with… (dwp #108): the picker, then the runs it opens.
    @State private var picking = false
    @State private var comparing: CompareTarget?

    var body: some View { screenBody.screenName("run:\(id)") }

    @ViewBuilder private var screenBody: some View {
        Group {
            if let run = store.run(id) {
                page(edits.shown(run))
            } else {
                ContentUnavailableView("Run not found", systemImage: "questionmark.circle",
                                       description: Text("It isn't in your runs on downwind.pro."))
            }
        }
        .task(id: id) { await load() }
        // The bot takes a minute or two to redo and republish the run.
        .task(id: trimSent) {
            guard trimSent != nil else { return }
            for wait in [60.0, 60, 120, 240] {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                await load()
            }
        }
    }

    private var rider: String? { store.rider }

    @ViewBuilder
    private func page(_ run: RunSummary) -> some View {
        let show = detail?.show ?? RunDetail.Show(foil: run.foil != nil, downwind: run.downwind,
                                                  foilDownwind: run.foil != nil && run.downwind)
        let recorded = track.filter { !$0.synthetic }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                RunMap(track: track, detail: detail, foil: show.foil, scrub: $scrub, interactive: false,
                       lines: BeachLines.forRun(store.lines, run))
                    .frame(height: 260)
                    .overlay(alignment: .bottomLeading) { Readout(track: track, scrub: scrub, run: run).padding(8) }
                    .overlay {
                        if loading && track.isEmpty { ProgressView() }
                        else if !run.hasTrack { Text("No GPS track for this run").font(.footnote).padding(6)
                            .background(.thinMaterial, in: Capsule()) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !track.isEmpty {
                            MapControls(top: ("arrow.up.left.and.arrow.down.right", "Full screen map", { fullMap = true }),
                                        layers: [], run: run, trim: detail?.trim,
                                        onTrimSent: { trimSent = Date() })
                                .padding(8)
                        }
                    }
                    .onTapGesture { if !track.isEmpty { fullMap = true } }
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(run)).font(.title3.bold())
                        Button { editing = true } label: {
                            Text([RunText.day(run.start) + " " + RunText.clock(run.start),
                                  ActivityChoice(slug: run.activity ?? Activity.defaultSlug, downwind: run.downwind)
                                    .label(choices.activities),
                                  run.gearText]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                    }
                    AtAGlance(run: run, show: show, recorded: recorded, best: store.bests.contains(run.id),
                              onMax: recorded.isEmpty ? nil : { glitch = true })
                    if recorded.count > 1 {
                        Heading("Speed")
                        SpeedChart(points: recorded, foil: show.foil, scrub: $scrub, hr: true).frame(height: 120)
                        // The map's readout again, for when the map has scrolled away. The
                        // line is always there, so scrubbing doesn't move the page.
                        Text(Readout.text(track: track, scrub: scrub, run: run) ?? "Drag along the chart to read any point")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(scrub == nil ? .secondary : .primary)
                    }
                    if let z = detail?.zones { ZonesBar(zones: z) }
                    if let splits = detail?.splits, !splits.isEmpty {
                        SplitsTable(splits: allSplits ? splits : Array(splits.prefix(4)), hr: recorded.contains { $0.hr != nil })
                        if splits.count > 4 {
                            Button(allSplits ? "Fewer splits" : "All \(splits.count) splits") { allSplits.toggle() }
                                .font(.footnote)
                        }
                    }
                    if show.foil, let segments = detail?.segments, !segments.isEmpty {
                        Heading("Segments")
                        SegmentList(segments: segments, scrub: $scrub)
                    }
                    if run.hasTrack || !(detail?.pins ?? []).isEmpty {
                        PinsSection(run: run, pins: detail?.pins ?? [], track: track)
                    }
                    conditions(run)
                    rodeWith(run)
                }
                .padding(.horizontal)
            }
            .padding(.bottom)
        }
        .navigationTitle(title(run))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Edit") {
                    Button("Activity and equipment…") { editing = true }.presents("edit-run")
                    if !recorded.isEmpty { Button("Top speed…") { glitch = true }.presents("glitch") }
                    Divider()
                    Button("Delete…", role: .destructive) { deleting = true }
                }
                .menuName("edit")
            }
            if let rider, let url = URL(string: "https://\(rider).downwind.pro/run.html?id=\(run.id)") {
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: url) }
            }
        }
        .sheet(isPresented: $picking) {
            ComparePicker(run: run) { picked, together in
                comparing = CompareTarget(runs: [RiderRun(rider: store.rider ?? "", id: run.id)] + picked, together: together)
            }
        }
        .navigationDestination(item: $comparing) { t in CompareView(runs: t.runs, together: t.together) }
        .sheet(isPresented: $editing) {
            RunEditSheet(run: run, onSent: { trimSent = Date() })
        }
        .confirmationDialog(deleteQuestion(run), isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                RecentlyDeleted.shared.delete(run, title: title(run))
                dismiss()
            }
        } message: {
            Text("You can bring it back from Recently deleted on the You page for 30 days, without trims, top speed fixes, activity or pin changes made since.")
        }
        .sheet(isPresented: $glitch) {
            GlitchSheet(run: run, recorded: recorded, dropped: detail?.dropped ?? [],
                        onSent: { trimSent = Date() })
                .presentationDetents([.medium])
        }
        .fullScreenCover(isPresented: $fullMap) {
            RunMapScreen(run: run, track: track, detail: detail, foil: show.foil,
                         buoy: store.buoys[run.id], lines: BeachLines.forRun(store.lines, run),
                         scrub: $scrub, onTrimSent: { trimSent = Date() },
                         together: (store.together[run.id] ?? []).filter { o in
                             OtherRiders.shared.rider(o.rider).map { $0.together } ?? true
                         },
                         loadCurrent: currentLoader(run))
        }
    }

    /// The current model covers Kīhei and the north shore (dwp #257): there,
    /// the full-screen map's Current layer loads the run's current minutes.
    private func currentLoader(_ run: RunSummary) -> (() async -> [RunCurrent.Minute])? {
        guard run.region == "Kihei" || run.region == "Maui North Shore",
              let rider = store.rider ?? linkedRider else { return nil }
        let files = store.files, path = SiteFiles.Path.current(rider, id)
        return {
            await Task.detached(priority: .userInitiated) {
                let c = await files.refresh(path) ?? files.cached(path)
                return c.map { RunCurrent.minutes(csv: String(decoding: $0.data, as: UTF8.self)) } ?? []
            }.value
        }
    }

    private func deleteQuestion(_ r: RunSummary) -> String {
        "Delete \(RunText.day(r.start)) \(RunText.clock(r.start)), \(Units.current.distanceKm(r.distanceKm, 1)), \(RunText.duration(r.durationSec))?"
    }

    private func title(_ r: RunSummary) -> String {
        r.startBeach == r.endBeach ? r.startBeach : "\(r.startBeach) → \(r.endBeach)"
    }

    @ViewBuilder
    private func conditions(_ run: RunSummary) -> some View {
        let wind = RunText.wind(run)
        let buoy = store.buoys[run.id]
        if wind != nil || buoy != nil || current != nil {
            Heading("Conditions")
            if let wind { Fact(label: run.region == "Kihei" ? "Wind (Kīhei)" : "Wind", value: wind) }
            if let current { Fact(label: "Current", value: current.text) }
            if let b = buoy {
                Fact(label: "Pauwela buoy", value: String(format: "%.1f ft %.0f s %@", b.heightFt, b.periodSec, Compass.name(Int(b.direction.rounded()))))
            }
        }
    }

    @ViewBuilder
    private func rodeWith(_ run: RunSummary) -> some View {
        let me = store.rider ?? ""
        let others = (store.together[run.id] ?? []).filter { o in
            OtherRiders.shared.rider(o.rider).map { $0.together } ?? true
        }
        if !others.isEmpty {
            Heading("Rode with you")
            if others.count > 1 {
                Button {
                    comparing = CompareTarget(runs: [RiderRun(rider: me, id: run.id)] + others.map { RiderRun(rider: $0.rider, id: $0.runId) },
                                              together: true)
                } label: {
                    HStack {
                        Fact(label: "Everyone", value: "\(others.count + 1) riders on one map")
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            ForEach(others, id: \.runId) { o in
                Button {
                    comparing = CompareTarget(runs: [RiderRun(rider: me, id: run.id), RiderRun(rider: o.rider, id: o.runId)],
                                              together: true)
                } label: {
                    HStack {
                        Fact(label: OtherRiders.shared.rider(o.rider)?.name ?? o.rider,
                             value: o.overlapSec.map { "together \(RunText.duration($0))" } ?? "")
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        if run.hasTrack {
            Button { picking = true } label: { Label("Compare with…", systemImage: "arrow.left.arrow.right") }
                .presents("compare-picker")
                .font(.subheadline)
                .padding(.top, 4)
        }
    }

    private func load() async {
        guard let rider = store.rider ?? linkedRider else { return }
        if store.rider == nil { store.load(rider: rider) }
        let files = store.files
        let trackPath = SiteFiles.Path.track(rider, id), jsonPath = SiteFiles.Path.runJSON(rider, id)
        // The cached copies at once, off the main thread.
        let cached = await Task.detached(priority: .userInitiated) {
            (files.cached(trackPath).map { Track.from(csv: String(decoding: $0.data, as: UTF8.self)) },
             files.cached(jsonPath).flatMap { RunDetail.from(json: $0.data) })
        }.value
        if let t = cached.0 { track = t }
        if let d = cached.1 { detail = d }
        // Then the CDN's, if they changed (a re-import, a trim).
        async let t = files.refresh(trackPath)
        async let j = files.refresh(jsonPath)
        let (tc, jc) = await (t, j)
        let fresh = await Task.detached(priority: .userInitiated) {
            (tc.map { Track.from(csv: String(decoding: $0.data, as: UTF8.self)) }, jc.flatMap { RunDetail.from(json: $0.data) })
        }.value
        if let t = fresh.0 { track = t }
        if let d = fresh.1 { detail = d }
        loading = false
        // The ocean current last: only Conditions shows it, and most runs have none.
        let currentPath = SiteFiles.Path.current(rider, id)
        let cur = await Task.detached(priority: .utility) {
            files.cached(currentPath).flatMap { RunCurrent.from(csv: String(decoding: $0.data, as: UTF8.self)) }
        }.value
        if let cur { current = cur }
        if let c = await files.refresh(currentPath) {
            current = RunCurrent.from(csv: String(decoding: c.data, as: UTF8.self))
        }
    }

    private var linkedRider: String? {
        guard let a = account.log.account, a.status == "linked" else { return nil }
        return a.name
    }
}

// MARK: - Pieces

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased()).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
    }
}

struct Fact: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.subheadline)
    }
}

/// The at-a-glance cards, the ones that apply to this run (relevance.js).
private struct AtAGlance: View {
    let run: RunSummary
    let show: RunDetail.Show
    let recorded: [TrackPoint]
    /// A best on its course when ridden.
    var best = false
    /// Tapping Max: the top speed's glitch sheet.
    var onMax: (() -> Void)? = nil

    /// A theme a row (Dustin, 2026-12-22), each its own row whatever the
    /// others have, so they line up from run to run: the run, speed,
    /// getting up and heart. The wind is under Conditions; how far from
    /// land shows on the map.
    private var rows: [[(String, String)]] {
        let hrs = recorded.compactMap(\.hr)
        var run1: [(String, String)] = [("Time", RunText.duration(run.durationSec)),
                                        ("Distance", Units.current.distanceKm(run.distanceKm, 2))]
        if let c = run.courseSec { run1.append((best ? "Course 🏆" : "Course", RunText.duration(c))) }
        var speed: [(String, String)] = [("Max", RunText.speed(run.maxSpeedKmh)), ("Best km", RunText.pace(kmh: run.bestKmKmh))]
        if show.foil, let f = run.onFoilFraction { speed.append(("On foil", String(format: "%.0f%%", f * 100))) }
        var up: [(String, String)] = []
        if show.foilDownwind {
            up.append(("Paddle ups", "\(run.paddleUps ?? 0)"))
            if let m = run.firstPaddleUp { up.append(("First up", String(format: "%.0f m", m))) }
        }
        if show.foil, let s = run.longestSegment { up.append(("Longest up", RunText.km(s))) }
        var heart: [(String, String)] = []
        if show.foilDownwind {
            if let hr = run.avgFoilingHr { heart.append(("Foiling HR", "\(Int(hr.rounded()))")) }
            if let hr = run.minFoilingHr { heart.append(("Min foiling HR", "\(Int(hr.rounded()))")) }
        } else if !hrs.isEmpty {
            heart.append(("Avg HR", "\(Int((hrs.reduce(0, +) / Double(hrs.count)).rounded()))"))
        }
        return [run1, speed, up, heart]
    }

    var body: some View { GlanceGrid(rows: rows, actions: onMax.map { ["Max": $0] } ?? [:]) }
}

/// Label-over-value cards, three to a row: a run's at a glance, a live
/// session's numbers.
struct GlanceGrid: View {
    /// At most three a row; an empty row is left out.
    let rows: [[(String, String)]]
    /// Cards that do something when tapped, by label.
    var actions: [String: () -> Void] = [:]

    init(rows: [[(String, String)]], actions: [String: () -> Void] = [:]) {
        self.rows = rows.filter { !$0.isEmpty }
        self.actions = actions
    }

    /// Flowing, three to a row.
    init(cards: [(String, String)]) {
        self.init(rows: stride(from: 0, to: cards.count, by: 3).map { Array(cards[$0..<min($0 + 3, cards.count)]) })
    }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        if i < row.count { card(row[i]) } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func card(_ c: (String, String)) -> some View {
        if let action = actions[c.0] {
            Button(action: action) { face(c, tappable: true) }.buttonStyle(.plain)
        } else {
            face(c, tappable: false)
        }
    }

    private func face(_ c: (String, String), tappable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Text(c.0).font(.caption2).foregroundStyle(.secondary)
                if tappable {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            Text(c.1).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
        .contentShape(Rectangle())
    }
}

/// The reading under the finger: time into the run, speed, heart rate, distance.
struct Readout: View {
    let track: [TrackPoint]
    let scrub: Double?
    var run: RunSummary? = nil
    var dark = true

    var body: some View {
        if let text = Self.text(track: track, scrub: scrub, run: run) {
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// "23:41 · 26.3 km/h · 141 bpm · 7.90 km", and "on course 21:10"
    /// between the course's lines; nil with nothing scrubbed.
    static func text(track: [TrackPoint], scrub: Double?, run: RunSummary? = nil) -> String? {
        guard let first = track.first, let t = scrub, let p = Track.at(t, in: track) else { return nil }
        return [RunText.duration(p.t - first.t), RunText.speed(p.speed), p.hr.map { "\(Int($0)) bpm" },
                RunText.km(p.distance), onCourse(p.t, run)].compactMap { $0 }.joined(separator: " · ")
    }

    static func onCourse(_ t: Double, _ run: RunSummary?) -> String? {
        guard let s = run?.courseStart, let sec = run?.courseSec, t >= s, t <= s + sec else { return nil }
        return "on course " + RunText.duration(t - s)
    }
}

/// Speed over time, on foil green, off it dark red (the site's colors);
/// dragging across it moves the scrub.
struct SpeedChart: View {
    let points: [TrackPoint]
    let foil: Bool
    @Binding var scrub: Double?
    var dark = false
    /// Heart rate as a second line, its bpm on the right-hand axis.
    var hr = false

    static let hrColor = Color(red: 0.94, green: 0.33, blue: 0.33)

    var body: some View {
        let shown = Self.thin(points, to: 600)
        let top = max(1, shown.compactMap(\.speed).max() ?? 1)
        let hrs = hr ? shown.compactMap(\.hr) : []
        // HR drawn on the speed scale: its range (padded) spans the chart's height.
        let lo = (hrs.min() ?? 0) - 5, hi = (hrs.max() ?? 1) + 5
        let toY = { (h: Double) in (h - lo) / max(1, hi - lo) * top }
        Chart {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Time", p.t), y: .value("km/h", p.speed ?? 0), series: .value("Line", "Speed"))
                    .foregroundStyle(dark ? Color.green : Color(red: 0.17, green: 0.54, blue: 0.24))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if !hrs.isEmpty {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, p in
                    if let h = p.hr {
                        LineMark(x: .value("Time", p.t), y: .value("km/h", toY(h)), series: .value("Line", "HR"))
                            .foregroundStyle(Self.hrColor.opacity(0.8))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
            }
            if let t = scrub {
                RuleMark(x: .value("Scrub", t)).foregroundStyle(dark ? Color.white : Color.blue)
            }
        }
        // Times are epoch seconds: without a domain, Charts starts the axis at zero.
        .chartXScale(domain: (points.first?.t ?? 0)...(points.last.map { max($0.t, (points.first?.t ?? 0) + 1) } ?? 1))
        .chartXAxis(.hidden)
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3))
            if !hrs.isEmpty {
                let ticks = stride(from: (lo / 20).rounded(.up) * 20, through: hi, by: 20).map { $0 }
                AxisMarks(position: .trailing, values: ticks.map(toY)) { v in
                    AxisValueLabel {
                        if let y = v.as(Double.self) {
                            Text("\(Int((y / top * max(1, hi - lo) + lo).rounded()))").foregroundStyle(Self.hrColor)
                        }
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        guard let frame = proxy.plotFrame else { return }
                        let x = g.location.x - geo[frame].origin.x
                        if let t: Double = proxy.value(atX: x) { scrub = t }
                    })
            }
        }
    }

    /// Every nth point, so a long run's chart stays quick to draw.
    static func thin(_ p: [TrackPoint], to n: Int) -> [TrackPoint] {
        guard p.count > n else { return p }
        let step = Double(p.count) / Double(n)
        return (0..<n).map { p[Int(Double($0) * step)] }
    }
}

/// The run's foil segments, one compact row each like the site's segment
/// table on a phone (segment-table.js): up green, down red, paddling out
/// and in plain. A tap puts the readout at the segment's start.
private struct SegmentList: View {
    let segments: [RunDetail.Segment]
    @Binding var scrub: Double?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { i, s in
                if i > 0 { Divider() }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(s.label).fontWeight(.semibold).frame(minWidth: 84, alignment: .leading)
                        Text(RunText.duration(s.duration)).fontWeight(.semibold)
                        Spacer()
                        Text(Self.meters(s.distance))
                    }
                    let detail = Self.detail(s)
                    if !detail.isEmpty { Text(detail).font(.caption).opacity(0.7) }
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Self.color(s))
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { scrub = s.fromT }
            }
        }
    }

    static func color(_ s: RunDetail.Segment) -> Color {
        s.paddle != nil ? .primary : s.up ? Color(red: 0.51, green: 0.78, blue: 0.52) : Color(red: 0.90, green: 0.45, blue: 0.45)
    }

    static func meters(_ m: Double) -> String {
        Units.current.distance(m)
    }

    static func detail(_ s: RunDetail.Segment) -> String {
        var bits: [String] = []
        if let l = s.landAvg { bits.append("land " + meters(l)) }
        if let h = s.hrAvg { bits.append("HR \(Int(h.rounded()))") }
        if let v = s.speedAvg { bits.append(Units.current.pace(v)) }
        return bits.joined(separator: " · ")
    }
}

/// Time in heart rate zones as one bar, in the watch's zone colors.
private struct ZonesBar: View {
    let zones: RunDetail.Zones
    static let colors: [Color] = [Color(white: 0.54), Color(red: 0.23, green: 0.51, blue: 0.96),
                                  Color(red: 0.13, green: 0.77, blue: 0.37), Color(red: 0.96, green: 0.62, blue: 0.04),
                                  Color(red: 0.94, green: 0.27, blue: 0.27)]

    @State private var open = false

    var body: some View {
        let total = max(1, zones.seconds.reduce(0, +))
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Heading(open ? "Heart rate zones (bpm)" : "Heart rate zones")
                Spacer()
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            if open { rows(total: total) } else { bar(total: total) }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(open ? "Shows the zones as one bar" : "Shows a bar for each zone")
    }

    /// One bar per zone, longest zone full width, like Apple Health and the
    /// site: zone, its heart rates, time and share of the run.
    private func rows(total: Double) -> some View {
        let most = max(1, zones.seconds.max() ?? 1)
        // One line a zone: Z5, its bpm, the bar, time and share, in fixed columns.
        return VStack(spacing: 4) {
            ForEach(Array(Array(zones.seconds.enumerated()).reversed()), id: \.offset) { i, s in
                HStack(spacing: 8) {
                    Text("Z\(i + 1)").font(.caption.bold()).frame(width: 22, alignment: .leading)
                    Text(Self.range(i, zones.bounds)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1).frame(width: 52, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(Self.colors[min(i, Self.colors.count - 1)])
                            .frame(width: max(s > 0 ? 4 : 0, geo.size.width * s / most))
                            .frame(maxHeight: .infinity)
                    }
                    .frame(height: 8)
                    Text(RunText.duration(s)).font(.caption.monospacedDigit()).lineLimit(1).frame(width: 40, alignment: .trailing)
                    Text(String(format: "%.0f%%", s / total * 100)).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).lineLimit(1).frame(width: 30, alignment: .trailing)
                }
                .frame(height: 18)
            }
        }
    }

    /// "<125", "125–136", "161+" (bpm) from the zone's bounds.
    static func range(_ i: Int, _ b: [Double]) -> String {
        let lo = i > 0 && i - 1 < b.count ? Int(b[i - 1]) : nil
        let hi = i < b.count ? Int(b[i]) : nil
        switch (lo, hi) {
        case let (l?, h?): return "\(l)–\(h - 1)"
        case let (nil, h?): return "<\(h)"
        case let (l?, nil): return "\(l)+"
        default: return ""
        }
    }

    private func bar(total: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(Array(zones.seconds.enumerated()), id: \.offset) { i, s in
                        Self.colors[min(i, Self.colors.count - 1)].frame(width: geo.size.width * s / total)
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())
            Text(zones.seconds.enumerated().filter { $0.element > 0 }
                    .map { "Z\($0.offset + 1) \(RunText.duration($0.element))" }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct SplitsTable: View {
    let splits: [RunDetail.Split]
    let hr: Bool

    var body: some View {
        Heading("Splits")
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("km").gridColumnAlignment(.leading)
                Text("Pace")
                Text("Avg")
                Text("Max")
                if hr { Text("HR") }
            }
            .font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(splits, id: \.split) { s in
                GridRow {
                    Text("\(s.split)")
                    Text(RunText.pace(minutes: s.avgPace))
                    Text(s.avgSpeed.map { String(format: "%.1f", $0) } ?? "—")
                    Text(s.maxSpeed.map { String(format: "%.1f", $0) } ?? "—")
                    if hr { Text(s.avgHr.map { "\(Int($0))" } ?? "—") }
                }
                .font(.subheadline.monospacedDigit())
            }
        }
    }
}

// MARK: - The map

/// The run's track on satellite, on foil green and off it dark red (a run
/// with no foil colored by speed, as the site does), with the scrub's marker. Not interactive
/// on the run page (a drag scrubs along the track); RunMapScreen pans and
/// zooms, and only there draws the annotations (the layers): the run
/// page's map is just the track.
struct RunMap: View {
    let track: [TrackPoint]
    let detail: RunDetail?
    let foil: Bool
    @Binding var scrub: Double?
    var interactive: Bool
    var callouts = false
    /// The course's start and finish lines.
    var courseLines: [BeachLine] = []
    @Binding var camera: MapCameraPosition
    /// Others on the same clock in a run replay (#110): a dot each.
    var heads: [MapHead] = []
    /// Their whole tracks, when Tracks is on (#224).
    var otherTracks: [MapTrack] = []
    /// The current's minutes, when the Current layer is on (dwp #257).
    var current: [RunCurrent.Minute] = []
    private var layers = MapLayers()
    /// The map's heading, so the current arrows keep pointing the right way when it turns.
    @State private var heading = 0.0
    /// Full screen, where the scrub came to rest, and how far its line to
    /// land has grown (0...1): drawn once the finger stops, not while it moves.
    @State private var rested: Double?
    @State private var grow = 0.0

    init(track: [TrackPoint], detail: RunDetail?, foil: Bool, scrub: Binding<Double?>, interactive: Bool,
         callouts: Bool = false, lines: [BeachLine] = [], camera: Binding<MapCameraPosition> = .constant(.automatic),
         heads: [MapHead] = [], otherTracks: [MapTrack] = [], current: [RunCurrent.Minute] = []) {
        self.courseLines = lines
        self.current = current
        self.heads = heads
        self.otherTracks = otherTracks
        self.track = track
        self.detail = detail
        self.foil = foil
        self._scrub = scrub
        self.interactive = interactive
        self.callouts = callouts
        self._camera = camera
    }

    static let onFoil = Color(red: 0.6, green: 0.88, blue: 0.36)
    static let offFoil = Color(red: 0.6, green: 0.05, blue: 0.05)
    static let land = Color(red: 1, green: 0.42, blue: 0.42)

    var body: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: interactive ? .all : []) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    MapPolyline(coordinates: line.coords).stroke(.black.opacity(0.35), lineWidth: 5)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    MapPolyline(coordinates: line.coords).stroke(line.color, lineWidth: 3)
                }
                // What the trim cut off, faint, from the start and finish dots out.
                if interactive, layers.trimmed, let trim = detail?.trim {
                    if let first = track.first, !trim.head.points.isEmpty {
                        MapPolyline(coordinates: trim.head.coordinates + [first.coordinate])
                            .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [3, 4]))
                    }
                    if let last = track.last, !trim.tail.points.isEmpty {
                        MapPolyline(coordinates: [last.coordinate] + trim.tail.coordinates)
                            .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [3, 4]))
                    }
                }
                if interactive, layers.course {
                    ForEach(Array(courseLines.enumerated()), id: \.offset) { _, l in
                        let cs = l.coords.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
                        MapPolyline(coordinates: cs).stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    }
                }
                if interactive, layers.nearestLand, grow > 0, let t = rested, let p = Track.at(t, in: track),
                   let la = p.landLat, let lo = p.landLon, (p.distanceToLand ?? 0) > 0 {
                    let end = CLLocationCoordinate2D(latitude: p.lat + (la - p.lat) * grow, longitude: p.lon + (lo - p.lon) * grow)
                    MapPolyline(coordinates: [p.coordinate, end])
                        .stroke(Self.land.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                }
                // The furthest point from land, a dashed line to the land and how far.
                if interactive, layers.land, let f = Track.furthestFromLand(track), let d = f.distanceToLand {
                    if let la = f.landLat, let lo = f.landLon {
                        MapPolyline(coordinates: [f.coordinate, CLLocationCoordinate2D(latitude: la, longitude: lo)])
                            .stroke(Self.land, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    }
                    Annotation("", coordinate: f.coordinate, anchor: .bottom) {
                        Text("\(RunText.km(d)) from land")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Self.land.opacity(0.85)))
                            .padding(.bottom, 4)
                    }
                }
                if interactive, layers.fastest, let f = detail?.fastestKm {
                    let km = track.filter { $0.t >= f.fromT && $0.t <= f.toT }.map(\.coordinate)
                    MapPolyline(coordinates: km).stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                // The current, one arrow every few minutes where the rider was then.
                ForEach(currentArrows, id: \.minute.t) { a in
                    Annotation("", coordinate: a.at) {
                        CurrentArrow(minute: a.minute).rotationEffect(.degrees(a.minute.towardDeg - heading))
                    }
                    .annotationTitles(.hidden)
                }
                if let first = track.first {
                    Annotation("", coordinate: first.coordinate) { Circle().fill(.red).frame(width: 8, height: 8) }
                }
                if let last = track.last {
                    Annotation("", coordinate: last.coordinate) { Circle().fill(.green).frame(width: 8, height: 8) }
                }
                if callouts, layers.callouts, let cs = detail?.callouts {
                    ForEach(Array(cs.enumerated()), id: \.offset) { _, c in
                        Annotation(c.text, coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon), anchor: .bottom) {
                            CalloutBadge(callout: c) { if let t = c.t { scrub = t } }
                        }
                        .annotationTitles(.hidden)
                    }
                }
                ForEach(otherTracks) { t in
                    MapPolyline(coordinates: t.coords).stroke(t.color.opacity(0.85), lineWidth: 3)
                }
                ForEach(heads) { h in
                    Annotation("", coordinate: h.coordinate) {
                        Circle().fill(h.color).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2))
                    }
                }
                if let t = scrub, let p = Track.at(t, in: track) {
                    Annotation("", coordinate: p.coordinate) {
                        Circle().fill(.white).frame(width: 12, height: 12).overlay(Circle().stroke(.blue, lineWidth: 3))
                    }
                }
            }
            .mapStyle(.imagery(elevation: .flat))
            .onMapCameraChange { ctx in heading = ctx.camera.heading }
            // On the run page a drag scrubs along the track; full screen, the map pans.
            .gesture(DragGesture(minimumDistance: 8).onChanged { g in
                guard let c = proxy.convert(g.location, from: .local) else { return }
                scrub = nearest(c)?.t
            }, including: interactive ? .subviews : .all)
        }
        .task(id: scrub) {
            guard interactive else { return }
            grow = 0
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            rested = scrub
            for i in 1...10 {
                grow = Double(i) / 10
                try? await Task.sleep(for: .milliseconds(25))
                if Task.isCancelled { return }
            }
        }
    }

    /// Every fifth clock minute's current, as the web draws it.
    private var currentArrows: [(minute: RunCurrent.Minute, at: CLLocationCoordinate2D)] {
        current.filter { Int(($0.t / 60).rounded(.down)) % 5 == 0 }
            .compactMap { c in Track.at(c.t, in: track).map { (c, $0.coordinate) } }
    }

    /// The track cut where it goes on or off the foil, simplified for drawing.
    private var lines: [(coords: [CLLocationCoordinate2D], color: Color)] {
        guard track.count > 1 else { return [] }
        guard foil else { return Self.speedLines(Track.simplify(track)) }
        guard let segs = detail?.segments, !segs.isEmpty else {
            return [(Track.simplify(track).map(\.coordinate), Self.onFoil)]
        }
        return segs.map { s in
            // One point of overlap so the pieces join up.
            let pts = track.filter { $0.t >= s.fromT - 1 && $0.t <= s.toT + 1 }
            return (Track.simplify(pts).map(\.coordinate), s.up ? Self.onFoil : Self.offFoil)
        }
    }

    /// The site's speed colors (map.js speedColor): dark red at or under
    /// 11 km/h, and the faster points split into six equal-count bands from
    /// yellow to green, so a wave or a sprint stands out on a slow run.
    static let slow = Color(red: 0.6, green: 0, blue: 0)
    static let speedBands: [Color] = [
        Color(red: 1, green: 1, blue: 0), Color(red: 0.8, green: 1, blue: 0), Color(red: 0.6, green: 1, blue: 0),
        Color(red: 0.4, green: 1, blue: 0), Color(red: 0.2, green: 1, blue: 0), Color(red: 0, green: 1, blue: 0),
    ]
    static let foilThresholdKph = 11.0

    /// The track cut wherever its speed color changes, one point of overlap
    /// so the pieces join up.
    static func speedLines(_ pts: [TrackPoint]) -> [(coords: [CLLocationCoordinate2D], color: Color)] {
        let fast = pts.compactMap(\.speed).filter { $0 > foilThresholdKph }.sorted()
        // d3.scaleQuantile's thresholds: the 1/6 ... 5/6 quantiles.
        let cuts: [Double] = fast.isEmpty ? [] : (1..<speedBands.count).map { i in
            let h = Double(fast.count - 1) * Double(i) / Double(speedBands.count)
            let lo = Int(h.rounded(.down)), hi = min(lo + 1, fast.count - 1)
            return fast[lo] + (fast[hi] - fast[lo]) * (h - Double(lo))
        }
        func band(_ p: TrackPoint) -> Int {
            guard let v = p.speed, v > foilThresholdKph else { return -1 }
            return cuts.firstIndex { v < $0 } ?? cuts.count
        }
        var out: [(coords: [CLLocationCoordinate2D], color: Color)] = []
        var run: [CLLocationCoordinate2D] = []
        var current = -2
        for p in pts {
            let b = band(p)
            if b != current, !run.isEmpty {
                out.append((run + [p.coordinate], current < 0 ? slow : speedBands[current]))
                run = []
            }
            current = b
            run.append(p.coordinate)
        }
        if run.count > 1 || (run.count == 1 && out.isEmpty) {
            out.append((run, current < 0 ? slow : speedBands[current]))
        }
        return out
    }

    private func nearest(_ c: CLLocationCoordinate2D) -> TrackPoint? {
        let k = cos(c.latitude * .pi / 180)
        return track.min { a, b in
            let da = pow(a.lat - c.latitude, 2) + pow((a.lon - c.longitude) * k, 2)
            let db = pow(b.lat - c.latitude, 2) + pow((b.lon - c.longitude) * k, 2)
            return da < db
        }
    }
}

/// A callout as the site draws it: its emoji on a white badge.
private struct CalloutBadge: View {
    let callout: RunDetail.Callout
    let tap: () -> Void
    @State private var open = false

    /// Long enough to wrap at the popover's width.
    private var wraps: Bool { callout.text.count + (callout.detail?.count ?? 0) > 40 }

    var body: some View {
        Button {
            open.toggle()
            tap()
        } label: {
            Text(callout.icon).font(.system(size: 15))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white))
                .overlay(Circle().stroke(Color(white: 0.2), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(callout.text)
        .popover(isPresented: $open) {
            // Wrapped, never cut off: a pin's description can run long.
            VStack(alignment: .leading, spacing: 4) {
                Text(callout.text).font(.footnote).fontWeight(callout.detail == nil ? .regular : .semibold)
                if let d = callout.detail { Text(d).font(.footnote) }
            }
            // A popover takes its content's ideal size, and wrapped text's
            // ideal height is measured at its one-line width: give long text
            // a fixed width so its height is measured wrapped, and scroll
            // past a screenful.
            .frame(width: wraps ? 280 : nil, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding()
            .modifier(ScrollsPast(height: 400, on: (callout.detail?.count ?? 0) > 500))
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Its content in a scroll view of at most this height, when on.
private struct ScrollsPast: ViewModifier {
    let height: CGFloat
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            ScrollView { content }.frame(height: height)
        } else {
            content
        }
    }
}

extension TrackPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// The map full screen, as the site's "Open map" (track.html): the title
/// over it, the callouts, the best km dashed, the buoy's swell, the wind,
/// and at the bottom the readout and a speed strip to scrub.
struct RunMapScreen: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunSummary
    let track: [TrackPoint]
    let detail: RunDetail?
    let foil: Bool
    let buoy: RunBuoy?
    var lines: [BeachLine] = []
    @Binding var scrub: Double?
    var onTrimSent: () -> Void = {}
    /// Who rode with you, for the replay.
    var together: [RodeWith] = []
    /// The run's current minutes (dwp #257), fetched only once the Current
    /// layer is on; nil for a run the current model doesn't cover.
    var loadCurrent: (() async -> [RunCurrent.Minute])? = nil
    @State private var currentMinutes: [RunCurrent.Minute] = []
    @State private var camera: MapCameraPosition = .automatic
    /// Not private: a private stored property makes the memberwise init private.
    var layers = MapLayers()
    /// The station's readings that day, for the wind where the scrub is.
    @State private var wind: [WindReading] = []
    /// Run replay (#110): playing at speed× from the scrub, with the
    /// riders switched on playing on the same clock.
    @State private var playing = false
    @State private var speed = 30.0
    @State private var shownWith: Set<String> = []
    @State private var withTracks: [String: [TrackPoint]] = [:]
    /// Each rider's track, simplified for drawing (#224).
    @State private var withLines: [String: [CLLocationCoordinate2D]] = [:]
    @AppStorage("replayTracks") private var tracksOn = false

    static let pauwela = CLLocationCoordinate2D(latitude: 21.018, longitude: -156.421)

    var body: some View {
        let recorded = track.filter { !$0.synthetic }
        RunMap(track: track, detail: detail, foil: foil, scrub: $scrub, interactive: true, callouts: true,
               lines: lines, camera: $camera, heads: heads, otherTracks: otherTracks,
               current: showCurrent ? currentMinutes : [])
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Button { dismiss() } label: { Image(systemName: "chevron.left").font(.title2.bold()) }
                            .accessibilityLabel("Back to the run")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(run.startBeach == run.endBeach ? run.startBeach : "\(run.startBeach) → \(run.endBeach)")
                                .font(.headline).lineLimit(1)
                            Text([RunText.day(run.start) + " " + RunText.clock(run.start), run.foil ?? run.board]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.black.opacity(0.75))
                    HStack(alignment: .top) {
                        let showWind = layers.wind && RunText.wind(run) != nil
                        let showBuoy = layers.buoy && buoy != nil
                        VStack(alignment: .leading, spacing: 8) {
                            if showWind || showBuoy {
                                WindCard(run: run, buoy: showBuoy ? buoy : nil,
                                         now: scrub.flatMap { StationWind.at($0, in: wind) }, wind: showWind)
                            }
                            if showCurrent, !currentMinutes.isEmpty { CurrentLegend() }
                        }
                        Spacer()
                        MapControls(top: ("scope", "Show the whole run", { camera = .automatic }),
                                    layers: mapLayers, run: run, trim: detail?.trim, onTrimSent: onTrimSent)
                    }
                    .padding(.horizontal, 10)
                }
                .foregroundStyle(.white)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    if recorded.count > 1 { replayBar(recorded) }
                    ScrubNumbers(track: track, scrub: scrub)
                    if showCurrent, let t = scrub, let c = RunCurrent.at(t, in: currentMinutes) {
                        Text(c.text).font(.subheadline.bold())
                            .foregroundStyle(c.label == "slack" ? Color(white: 0.87) : CurrentArrow.fill(c.label))
                    }
                    if recorded.count > 1 {
                        SpeedChart(points: recorded, foil: foil, scrub: $scrub, dark: true).frame(height: 56)
                    }
                }
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                .background(Color.black.opacity(0.75))
                .foregroundStyle(.white)
            }
            .statusBarHidden()
            .onAppear { if scrub == nil { scrub = recorded.first?.t } }
            .task(id: run.id) { wind = await RunWind.load(run) }
            .task(id: showCurrent) {
                guard showCurrent, currentMinutes.isEmpty, let loadCurrent else { return }
                currentMinutes = await loadCurrent()
            }
            .task(id: playing) {
                guard playing, let end = recorded.last?.t else { return }
                if (scrub ?? 0) >= end { scrub = recorded.first?.t }
                var last = Date()
                while playing && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(33))
                    let now = Date()
                    let s = (scrub ?? recorded.first?.t ?? end) + now.timeIntervalSince(last) * speed
                    last = now
                    scrub = min(s, end)
                    if s >= end { playing = false }
                }
            }
    }

    private var showCurrent: Bool { loadCurrent != nil && layers.current }

    /// The others' dots where they were at the scrub, on the time of day.
    private var heads: [MapHead] {
        guard let t = scrub else { return [] }
        return together.enumerated().compactMap { i, o in
            guard shownWith.contains(o.runId), let pts = withTracks[o.runId], let first = pts.first, let last = pts.last,
                  t >= first.t, t <= last.t, let p = Track.at(t, in: pts) else { return nil }
            return MapHead(id: o.runId, color: compareColors[(i + 1) % compareColors.count], coordinate: p.coordinate)
        }
    }

    /// The switched-on riders' whole tracks, when Tracks is on.
    private var otherTracks: [MapTrack] {
        guard tracksOn else { return [] }
        return together.enumerated().compactMap { i, o in
            guard shownWith.contains(o.runId), let cs = withLines[o.runId], cs.count > 1 else { return nil }
            return MapTrack(id: o.runId, color: compareColors[(i + 1) % compareColors.count], coords: cs)
        }
    }

    /// ▶ and the speed; the riders who rode with you, to switch on.
    private func replayBar(_ recorded: [TrackPoint]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { playing.toggle() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.title3)
                }
                .accessibilityLabel(playing ? "Pause the replay" : "Play the run")
                Picker("Speed", selection: $speed) {
                    ForEach([10.0, 30.0, 60.0], id: \.self) { Text("\(Int($0))×").tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 180)
                Spacer()
            }
            if !together.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button { tracksOn.toggle() } label: {
                            Label("Tracks", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(.white.opacity(tracksOn ? 0.25 : 0.08)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tracksOn ? "Hide the riders' tracks" : "Show the riders' tracks")
                        ForEach(Array(together.enumerated()), id: \.element.runId) { i, o in
                            let on = shownWith.contains(o.runId)
                            Button {
                                if on { shownWith.remove(o.runId) } else { shownWith.insert(o.runId) }
                            } label: {
                                HStack(spacing: 4) {
                                    Circle().fill(compareColors[(i + 1) % compareColors.count]).frame(width: 8, height: 8)
                                    Text(OtherRiders.shared.rider(o.rider)?.name ?? o.rider).font(.caption)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(.white.opacity(on ? 0.25 : 0.08)))
                            }
                            .buttonStyle(.plain)
                            .task(id: on) {
                                guard on, withTracks[o.runId] == nil else { return }
                                await OtherRiders.shared.track(o.rider, o.runId) { pts in
                                    let recorded = pts.filter { !$0.synthetic }
                                    withTracks[o.runId] = recorded
                                    withLines[o.runId] = Track.simplify(recorded).map(\.coordinate)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The layers this run has something for.
    private var mapLayers: [MapLayer] {
        MapLayer.allCases.filter { l in
            switch l {
            case .callouts: !(detail?.callouts.isEmpty ?? true)
            case .fastest: detail?.fastestKm != nil
            case .wind: RunText.wind(run) != nil
            case .buoy: buoy != nil
            case .trimmed: detail?.trim?.trimmed ?? false
            case .course: !lines.isEmpty
            case .land, .nearestLand: Track.furthestFromLand(track) != nil
            case .current: loadCurrent != nil
            }
        }
    }
}

/// A run's wind station readings for its day, cached like the run's files.
enum RunWind {
    static let files = SiteFiles(base: SiteFiles.windBase, cacheDir: SiteFiles.windCacheDir)

    static func load(_ run: RunSummary) async -> [WindReading] {
        guard let site = StationWind.site(region: run.region) else { return [] }
        let path = StationWind.path(site: site, day: StationWind.day(run.start.timeIntervalSince1970))
        let end = run.start.addingTimeInterval(run.durationSec + StationWind.maxGap)
        return await Task.detached(priority: .userInitiated) {
            // A copy fetched after the run (and the readings past it) is all there will be.
            if let c = files.cached(path), c.fetched > end { return StationWind.from(csv: String(decoding: c.data, as: UTF8.self)) }
            let c = await files.refresh(path) ?? files.cached(path)
            return c.map { StationWind.from(csv: String(decoding: $0.data, as: UTF8.self)) } ?? []
        }.value
    }
}

/// An ocean current arrow (dwp #257), as the web's (current-map.js): pointing
/// up (turned to the water's way by the caller), bright, outlined in black,
/// 72 pt long at 1 kn and 29 pt when slack.
struct CurrentArrow: View {
    let minute: RunCurrent.Minute

    static func fill(_ label: String) -> Color {
        switch label {
        case "with": Color(red: 0.18, green: 0.9, blue: 0.42)
        case "against": Color(red: 1, green: 0.29, blue: 0.23)
        default: .white
        }
    }

    /// 0.4 at 0 kn, 1 at 1 kn, 1.5 at 2 kn and over.
    private var scale: Double {
        let k = minute.speedKn
        return k <= 1 ? 0.4 + 0.6 * k : min(1.5, 1 + 0.5 * (k - 1))
    }

    var body: some View {
        let shape = ArrowShape()
        shape.fill(Self.fill(minute.label))
            .overlay(shape.stroke(.black, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)))
            .frame(width: 30 * scale, height: 72 * scale)
            .accessibilityLabel(minute.text)
    }

    /// In a 30 × 72 box: the head's tip at the top.
    struct ArrowShape: Shape {
        func path(in r: CGRect) -> Path {
            let sx = r.width / 30, sy = r.height / 72
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
            var path = Path()
            path.move(to: p(15, 3))
            [p(27, 26), p(20, 22), p(20, 69), p(10, 69), p(10, 22), p(3, 26)].forEach { path.addLine(to: $0) }
            path.closeSubpath()
            return path
        }
    }
}

/// What the current arrows mean, under the wind card.
private struct CurrentLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Current: arrows point the way the water moved; longer is faster").fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach([("with", "with you"), ("against", "against"), ("slack", "across/slack")], id: \.0) { k, t in
                    Label(t, systemImage: "arrowtriangle.up.fill").foregroundStyle(CurrentArrow.fill(k))
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: 230, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.6)))
    }
}

/// The full-screen map's readout: big numbers for the reading under the finger.
private struct ScrubNumbers: View {
    let track: [TrackPoint]
    let scrub: Double?

    var body: some View {
        let p = scrub.flatMap { Track.at($0, in: track) }
        let first = track.first?.t ?? 0
        HStack(alignment: .firstTextBaseline) {
            number(p.map { RunText.duration($0.t - first) } ?? "—", "")
            Spacer()
            number(p?.speed.map { Units.current.speedNum($0) } ?? "—", Units.current.speedLabel)
            Spacer()
            number(p?.hr.map { "\(Int($0))" } ?? "—", "bpm")
            Spacer()
            number(p.map { Units.fixed(Units.current.distanceOf($0.distance), 2) } ?? "—", Units.current.distanceLabel)
        }
        .monospacedDigit()
        if let d = p?.distanceToLand {
            Text("\(RunText.km(d)) from land").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
        }
    }

    private func number(_ v: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(v).font(.title3.bold())
            if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.white.opacity(0.7)) }
        }
    }
}

/// The run's wind and, on the North Shore, the Pauwela buoy: an arrow the
/// way each one goes, with its numbers.
private struct WindCard: View {
    let run: RunSummary
    let buoy: RunBuoy?
    /// The wind at the scrub, interpolated between the station's readings.
    var now: WindReading? = nil
    /// Show the wind (the layers can show only the buoy).
    var wind = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !wind {
                EmptyView()
            } else if let now, let text = now.short {
                HStack(spacing: 6) {
                    if let d = now.wdir { Image(systemName: "arrow.down").rotationEffect(.degrees(d)) }
                    Text("Wind " + (now.approx ? "≈" : "") + text).bold()
                }
                if let w = RunText.wind(run) { Text("Run average \(w)").foregroundStyle(.white.opacity(0.75)) }
            } else if let w = RunText.wind(run) {
                HStack(spacing: 6) {
                    if let d = run.windDir { Image(systemName: "arrow.down").rotationEffect(.degrees(d)) }
                    Text("Wind \(w)")
                }
            }
            if let b = buoy {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down").rotationEffect(.degrees(b.direction)).foregroundStyle(.cyan)
                    Text(String(format: "Pauwela %.1f ft %.0f s %@", b.heightFt, b.periodSec, Compass.name(Int(b.direction.rounded()))))
                }
            }
        }
        .font(.caption.monospacedDigit())
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
    }
}

/// Another rider's dot on the run map, in a run replay.
struct MapHead: Identifiable {
    var id: String
    var color: Color
    var coordinate: CLLocationCoordinate2D
}

/// Another rider's whole track on the run map, as Compare draws it (#224).
struct MapTrack: Identifiable {
    var id: String
    var color: Color
    var coords: [CLLocationCoordinate2D]
}
