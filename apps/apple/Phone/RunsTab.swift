import Charts
import DwpFeed
import SwiftUI

/// The rider's own runs from the site's published files (SiteFiles, dwp
/// #103): shown from the cached copy at once, refreshed in the background.
/// Parsing runs off the main thread, so nothing here holds up a screen.
@MainActor
final class RiderRuns: ObservableObject {
    static let shared = RiderRuns()
    let files = SiteFiles()

    @Published private(set) var rider: String?
    @Published private(set) var runs: [RunSummary] = []
    /// Every beach's start and finish lines, for the run map.
    @Published private(set) var lines: [BeachLine] = []
    @Published private(set) var together: [String: [RodeWith]] = [:]
    @Published private(set) var buoys: [String: RunBuoy] = [:]
    /// The rider's summary.json: totals, calendar, achievements, courses
    /// (dwp #106, #155).
    @Published private(set) var summary = RiderSummary()
    /// The rider's achievements, newest first.
    var achievements: [AchievementRun] { summary.achievements }
    /// The runs that were a best on their course when ridden (🏆).
    var bests: Set<String> { summary.courseBests }
    /// When runs.csv was last fetched (or confirmed unchanged).
    @Published private(set) var fetched: Date?
    @Published private(set) var refreshing = false

    /// runs without those this phone deleted (DeleteRun.swift).
    private static func shown(_ runs: [RunSummary]) -> [RunSummary] {
        let hidden = RecentlyDeleted.shared.hidden
        return hidden.isEmpty ? runs : runs.filter { !hidden.contains($0.id) }
    }

    /// A run just deleted: out of the list now, not at the next publish.
    func hide(_ id: String) { runs.removeAll { $0.id == id } }

    func load(rider: String) {
        if rider != self.rider {
            self.rider = rider
            runs = []
            together = [:]
            buoys = [:]
            summary = RiderSummary()
            fetched = nil
            let files = files
            Task.detached(priority: .userInitiated) {
                let r = files.cached(SiteFiles.Path.runs(rider))
                let parsed = r.map { RunList.from(csv: String(decoding: $0.data, as: UTF8.self)) }
                let t = files.cached(SiteFiles.Path.together(rider)).map { Together.from(csv: String(decoding: $0.data, as: UTF8.self)) }
                let b = files.cached(SiteFiles.Path.runBuoy(rider)).map { RunBuoys.from(csv: String(decoding: $0.data, as: UTF8.self)) }
                let l = files.cached(SiteFiles.Path.beachLines).map { BeachLines.from(json: $0.data) }
                let a = files.cached(SiteFiles.Path.summary(rider)).map { RiderSummary.from(json: $0.data) }
                await MainActor.run {
                    if self.lines.isEmpty, let l { self.lines = l }
                    guard self.rider == rider else { return }
                    if self.runs.isEmpty, let parsed { self.runs = Self.shown(parsed); self.fetched = r?.fetched }
                    if self.together.isEmpty, let t { self.together = t }
                    if self.buoys.isEmpty, let b { self.buoys = b }
                    if self.summary.isEmpty, let a { self.summary = a }
                }
            }
        }
        Task { await refresh() }
    }

    func refresh() async {
        guard let rider, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let files = files
        async let r = files.refresh(SiteFiles.Path.runs(rider))
        async let t = files.refresh(SiteFiles.Path.together(rider))
        async let b = files.refresh(SiteFiles.Path.runBuoy(rider))
        async let l = files.refresh(SiteFiles.Path.beachLines)
        async let s = files.refresh(SiteFiles.Path.summary(rider))
        let (runsCopy, togetherCopy, buoyCopy, linesCopy, summaryCopy) = await (r, t, b, l, s)
        if let linesCopy { lines = BeachLines.from(json: linesCopy.data) }
        let parsed = await Task.detached(priority: .userInitiated) {
            (runsCopy.map { RunList.from(csv: String(decoding: $0.data, as: UTF8.self)) },
             togetherCopy.map { Together.from(csv: String(decoding: $0.data, as: UTF8.self)) },
             buoyCopy.map { RunBuoys.from(csv: String(decoding: $0.data, as: UTF8.self)) },
             summaryCopy.map { RiderSummary.from(json: $0.data) })
        }.value
        guard self.rider == rider else { return }
        if let p = parsed.0 { runs = Self.shown(p); fetched = runsCopy?.fetched }
        if let p = parsed.1 { together = p }
        if let p = parsed.2 { buoys = p }
        if let p = parsed.3 { summary = p }
    }

    func run(_ id: String) -> RunSummary? { runs.first { $0.id == id } }
}

/// The Runs tab: newest first, by month, with search and filter chips
/// (dwp #105). Filters stay set while the app runs.
struct RunsTab: View {
    @EnvironmentObject var account: Runs
    @ObservedObject private var store = RiderRuns.shared
    /// The phone's own runs, before the server has them (dwp #176).
    @ObservedObject private var local = LocalRuns.shared
    @ObservedObject private var uploads = Uploads.shared
    let record: RecordButton
    @State private var filter = RunFilter()
    @State private var picking: RunFacet?

    var body: some View {
        NavigationStack {
            Group {
                if let rider = linkedRider {
                    list(rider)
                } else {
                    ContentUnavailableView("No rider yet", systemImage: "person.crop.circle.badge.questionmark",
                                           description: Text("Link this phone to your rider name in You to see your runs here."))
                }
            }
            .navigationTitle("Runs")
            .screenName("runs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { record } }
            .navigationDestination(for: String.self) { RunPageView(id: $0) }
            .navigationDestination(for: LocalRunLink.self) { UploadDetail(id: $0.upload).environmentObject(uploads) }
        }
    }

    @ObservedObject private var runEdits = RunEdits.shared
    private var all: [RunSummary] {
        LocalRun.merged(uploads.log, server: store.runs, computed: local.runs.mapValues { runEdits.shown($0) })
    }

    @ViewBuilder
    private func list(_ rider: String) -> some View {
        let all = self.all
        let shown = filter.apply(all)
        List {
            Section {
                chips
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                if filter.isEmpty {
                    TimelineView(.periodic(from: .now, by: 30)) { tl in
                        Text(status(now: tl.date)).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    totals(shown)
                }
            }
            ForEach(RunList.byMonth(shown)) { group in
                Section(group.month) {
                    ForEach(group.runs) { r in
                        if r.isLocal {
                            NavigationLink(value: LocalRunLink(upload: r.id)) { RunRow(run: r) }.opens("upload:\(r.id)")
                        } else {
                            NavigationLink(value: r.id) { RunRow(run: r, best: store.bests.contains(r.id)) }.opens("run:\(r.id)")
                        }
                    }
                }
            }
        }
        .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search runs")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .refreshable { await Task { await store.refresh() }.value }
        .overlay {
            if all.isEmpty && store.fetched == nil && store.refreshing {
                ProgressView()
            } else if shown.isEmpty && !all.isEmpty {
                ContentUnavailableView.search
            }
        }
        .sheet(item: $picking) { f in
            FacetPicker(facet: f, options: filter.options(f, in: all), picked: filter.picks[f]) { v in
                filter.picks[f] = v
                picking = nil
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear { store.load(rider: rider); local.start() }
    }

    /// Year, Region, Beach, Foil, Board: tap to pick, a picked one shows its value and clears with ✕.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(RunFacet.allCases) { f in
                    if let v = filter.picks[f] {
                        Button { filter.picks[f] = nil } label: {
                            Label(v, systemImage: "xmark").labelStyle(TrailingIcon())
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button(f.title) { picking = f }.buttonStyle(.bordered).presents("facet:\(f.title)")
                    }
                }
            }
            .font(.footnote)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .padding(.horizontal, 16)
        }
    }

    private func totals(_ shown: [RunSummary]) -> some View {
        let t = RunTotals(shown)
        return HStack {
            Text("\(t.runs) of \(all.count) runs · \(Units.current.distanceKm(t.km, 0)) · \(RunText.duration(t.seconds))")
                .monospacedDigit()
            Spacer()
            Button("Clear all") { filter = RunFilter() }.buttonStyle(.borderless)
        }
        .font(.footnote).foregroundStyle(.secondary)
    }

    private func status(now: Date) -> String {
        let n = store.runs.count
        let count = n == 1 ? "1 run" : "\(n) runs"
        if store.refreshing && store.fetched == nil { return "Loading your runs…" }
        guard let at = store.fetched else { return store.refreshing ? "Updating…" : "Can't reach downwind.pro" }
        return "\(count) · updated \(RunText.ago(at, now: now))"
    }

    private var linkedRider: String? {
        guard let a = account.log.account, a.status == "linked" else { return nil }
        return a.name
    }
}

/// A label with its icon after the text (a picked chip's ✕).
private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.imageScale(.small)
        }
    }
}

/// A facet's values with run counts, most used first; tap one to filter by it.
private struct FacetPicker: View {
    let facet: RunFacet
    let options: [RunFacetOption]
    let picked: String?
    let pick: (String?) -> Void

    var body: some View { screenBody.screenName("facet:\(facet.title)") }

    @ViewBuilder private var screenBody: some View {
        NavigationStack {
            List {
                row("Any \(facet.rawValue)", nil, count: nil)
                ForEach(options) { o in row(o.value, o.value, count: o.count) }
                Section {} footer: { Text("Counts follow the other filters and the search.") }
            }
            .navigationTitle(facet.title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ title: String, _ value: String?, count: Int?) -> some View {
        Button { pick(value) } label: {
            HStack {
                Image(systemName: "checkmark").opacity(picked == value ? 1 : 0).foregroundStyle(.tint)
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let count { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
            }
        }
    }
}

/// A run on this phone that downwind.pro doesn't have yet: its upload's page.
struct LocalRunLink: Hashable { let upload: String }

struct RunRow: View {
    let run: RunSummary
    var best = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(run.startBeach == run.endBeach ? run.startBeach : "\(run.startBeach) → \(run.endBeach)")
                    .font(.headline)
                Text([RunText.day(run.start), RunText.clock(run.start), run.foil ?? run.board]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
                if run.isLocal {
                    Text("On this phone, not on downwind.pro yet").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Units.current.distanceKm(run.distanceKm, 1)).font(.headline).monospacedDigit()
                Text(RunText.duration(run.durationSec)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                if let c = run.courseSec {
                    Text((best ? "🏆 " : "") + "course " + RunText.duration(c))
                        .font(.footnote.bold()).monospacedDigit()
                        .foregroundStyle(best ? Color.orange : Color.primary)
                }
            }
        }
        .opacity(run.downwind ? 1 : 0.7)
    }
}

/// How the run screens say times, durations, speeds and paces: 24-hour
/// clocks and ISO dates in Hawaii time, km/h, m:ss per km (dwp #135).
enum RunText {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = FeedTime.hawaii
        f.dateFormat = format
        return f
    }

    private static let weekdayF = formatter("EEE")

    // In the person's units (dwp #255), Hawaii time.
    static func day(_ d: Date) -> String { "\(weekdayF.string(from: d)) \(Units.current.date(d.timeIntervalSince1970))" }
    static func clock(_ d: Date) -> String { Units.current.clock(d.timeIntervalSince1970) }
    static func clockSeconds(_ d: Date) -> String { Units.current.clockSeconds(d.timeIntervalSince1970) }

    /// 54:47, or 1:02:05 past an hour.
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func speed(_ kmh: Double?) -> String { kmh.map { Units.current.speed($0) } ?? "—" }

    /// A speed's pace, bare m:ss (per km).
    static func pace(kmh: Double?) -> String {
        guard let kmh, kmh > 0 else { return "—" }
        return pace(minutes: 60 / kmh)
    }

    static func pace(minutes: Double?) -> String {
        guard let m = minutes, m.isFinite, m > 0 else { return "—" }
        let s = Int((m * 60).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "7.90 km", "850 m", "4.91 mi": the person's distance unit.
    static func km(_ meters: Double?) -> String { meters.map { Units.current.distance($0) } ?? "—" }

    static func ago(_ d: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(d))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        return day(d)
    }

    /// Wind as the site says it: 21g26 kn 75°.
    static func wind(_ r: RunSummary) -> String? {
        guard let a = r.windAvg else { return nil }
        let g = r.windGust.map { "g\(Int($0.rounded()))" } ?? ""
        let d = r.windDir.map { " \(Int($0.rounded()))°" } ?? ""
        return "\(Int(a.rounded()))\(g) kn\(d)"
    }
}

/// You → Courses (dwp #138): each start → finish with a time, best and
/// median, opening its page.
struct CoursesView: View {
    @ObservedObject private var store = RiderRuns.shared

    var body: some View { screenBody.screenName("courses") }

    @ViewBuilder private var screenBody: some View {
        let courses = Courses.from(store.summary, runs: store.runs)
        Group {
            if courses.isEmpty {
                ContentUnavailableView("No course times yet", systemImage: "flag.checkered")
            } else {
                List(courses) { c in
                    NavigationLink { CourseView(name: c.name) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.headline)
                                Text([c.runs.count == 1 ? "1 run" : "\(c.runs.count) runs",
                                      c.last.map { "last \(RunText.day($0))" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(RunText.duration(c.best)).font(.headline).monospacedDigit().foregroundStyle(.orange)
                                Text("best · median \(RunText.duration(c.median))")
                                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Courses")
    }
}

/// One course: best, median and count, a graph of every run by date, and
/// its runs fastest first.
struct CourseView: View {
    @ObservedObject private var store = RiderRuns.shared
    let name: String
    /// The run picked on the graph (the best until one is tapped).
    @State private var picked: String?

    var body: some View {
        if let c = Courses.from(store.summary, runs: store.runs).first(where: { $0.name == name }) {
            List {
                Section {
                    GlanceGrid(cards: [("Best", RunText.duration(c.best)), ("Median", RunText.duration(c.median)),
                                       ("Runs", "\(c.runs.count)")])
                    if c.runs.count > 1 { graph(c) }
                }
                Section("Fastest") {
                    ForEach(Array(c.runs.enumerated()), id: \.element.id) { i, r in
                        NavigationLink { RunPageView(id: r.id) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(i + 1). \(RunText.day(r.start))").font(.headline)
                                    Text([r.foil ?? r.board, RunText.wind(r)].compactMap { $0 }.joined(separator: " · "))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(RunText.duration(r.courseSec ?? 0)).font(.headline).monospacedDigit()
                                    .foregroundStyle(i == 0 ? Color.orange : Color.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("No course times", systemImage: "flag.checkered")
        }
    }

    /// A dot a run by date, lower is faster, on an axis from just under the
    /// best (Course.axis); slower runs sit on its top edge as triangles. The
    /// line is the median of the last 15 runs. Tapping picks the nearest run
    /// for the row below, which opens it. Two rows, so tapping the graph
    /// doesn't follow the link.
    @ViewBuilder private func graph(_ c: Course) -> some View {
        let runs = c.byDate.filter { $0.courseSec != nil }
        let ax = c.axis
        let best = c.runs.first?.id
        let pick = runs.first { $0.id == (picked ?? best) } ?? c.runs[0]
        let over = runs.contains { ($0.courseSec ?? 0) > ax.hi }
        let y: (Double) -> Double = { min($0, ax.hi) / 60 }
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(runs) { r in
                    let s = r.courseSec ?? ax.hi
                    PointMark(x: .value("Day", r.start), y: .value("Minutes", y(s)))
                        .symbol(s > ax.hi ? BasicChartSymbolShape.triangle : BasicChartSymbolShape.circle)
                        .symbolSize(r.id == best ? 70 : 24)
                        .foregroundStyle(r.id == best ? Color.orange : Color.green.opacity(0.55))
                }
                ForEach(c.rollingMedian, id: \.run.id) { m in
                    LineMark(x: .value("Day", m.run.start), y: .value("Median", y(m.sec)))
                        .interpolationMethod(.stepEnd)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color(red: 0.11, green: 0.49, blue: 0.23))
                }
                if pick.id != best {
                    PointMark(x: .value("Day", pick.start), y: .value("Minutes", y(pick.courseSec ?? ax.hi)))
                        .symbol(BasicChartSymbolShape.circle.strokeBorder(lineWidth: 2))
                        .symbolSize(110)
                        .foregroundStyle(Color.primary)
                }
            }
            .chartYScale(domain: ax.lo / 60 ... ax.hi / 60)
            .chartYAxis {
                AxisMarks(position: .leading, values: Array(stride(from: ax.lo / 60, through: ax.hi / 60, by: ax.step / 60))) { v in
                    AxisGridLine()
                    AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m))′") } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { at in
                            guard let plot = proxy.plotFrame else { return }
                            let o = geo[plot].origin
                            picked = runs.min { a, b in
                                dist(proxy, a, at, o, y) < dist(proxy, b, at, o, y)
                            }?.id
                        }
                }
            }
            .frame(height: 200)
            Text("Each dot is a run. Lower is faster. Line: median of the last 15 runs."
                 + (over ? " Slower than \(Int(ax.hi / 60)) min sits on the top edge." : ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
        NavigationLink { RunPageView(id: pick.id) } label: {
            HStack {
                Circle().fill(pick.id == best ? Color.orange : Color.green).frame(width: 9, height: 9)
                Text(([pick.id == best ? "Best" : nil, RunText.day(pick.start), pick.foil ?? pick.board] as [String?])
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).lineLimit(1)
                Spacer()
                Text(RunText.duration(pick.courseSec ?? 0)).font(.footnote).monospacedDigit()
            }
        }
    }

    /// How far a run's dot is from a tap, in points.
    private func dist(_ proxy: ChartProxy, _ r: RunSummary, _ at: CGPoint, _ o: CGPoint, _ y: (Double) -> Double) -> CGFloat {
        guard let px = proxy.position(forX: r.start), let py = proxy.position(forY: y(r.courseSec ?? 0)) else { return .infinity }
        return hypot(px + o.x - at.x, py + o.y - at.y)
    }
}
