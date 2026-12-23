import Charts
import DwpFeed
import MapKit
import SwiftUI

// Other riders' runs in the app (dwp #108): rode together and compare (two
// tracks on one map, one scrub, who's ahead, at a glance side by side),
// the run page's "Compare with…", and Versus from You. Other riders' files
// come from the CDN like your own, cached; their opt-outs (runs/riders.csv
// versus, compare, together) are kept. Android: CompareScreens.kt.

/// Other riders' lists, summaries and tracks, cached first.
@MainActor
final class OtherRiders: ObservableObject {
    static let shared = OtherRiders()
    private var files: SiteFiles { RiderRuns.shared.files }
    @Published private(set) var riders: [SiteRider] = []
    @Published private(set) var runs: [String: [RunSummary]] = [:]
    @Published private(set) var summaries: [String: RiderSummary] = [:]

    func rider(_ slug: String) -> SiteRider? { riders.first { $0.rider == slug } }

    /// A file's cached copy at once, then the CDN's if it changed.
    private func get<T: Sendable>(_ path: String, _ parse: @escaping @Sendable (Data) -> T, _ take: (T) -> Void) async {
        let files = files
        if let c = await Task.detached(priority: .userInitiated, operation: { files.cached(path).map { parse($0.data) } }).value {
            take(c)
        }
        if let fresh = await files.refresh(path) {
            take(await Task.detached(priority: .userInitiated) { parse(fresh.data) }.value)
        }
    }

    func loadRiders() async {
        await get(SiteFiles.Path.riders, { SiteRider.list(csv: String(decoding: $0, as: UTF8.self)) }) { riders = $0 }
    }

    func load(_ rider: String) async {
        async let r: Void = get(SiteFiles.Path.runs(rider), { RunList.from(csv: String(decoding: $0, as: UTF8.self)) }) {
            runs[rider] = $0
        }
        async let s: Void = get(SiteFiles.Path.summary(rider), { RiderSummary.from(json: $0) }) { summaries[rider] = $0 }
        _ = await (r, s)
    }

    /// A run's track, cached first; [] until there's one.
    func track(_ rider: String, _ id: String, _ take: ([TrackPoint]) -> Void) async {
        await get(SiteFiles.Path.track(rider, id), { Track.from(csv: String(decoding: $0, as: UTF8.self)) }, take)
    }

    /// A run of rider's, from your own list or theirs.
    func run(_ rider: String, _ id: String) -> RunSummary? {
        rider == RiderRuns.shared.rider ? RiderRuns.shared.run(id) : runs[rider]?.first { $0.id == id }
    }
}

/// A rider and one of their runs.
struct RiderRun: Hashable, Identifiable {
    var rider: String
    var id: String
}

/// What Compare with… opens.
struct CompareTarget: Hashable, Identifiable {
    var runs: [RiderRun]
    var together: Bool
    var id: String { runs.map { $0.rider + "/" + $0.id }.joined(separator: ",") }
}

/// Blue for you, orange for the first other rider, as on the site; then more.
let compareColors: [Color] = [Color(hex: "#4c9bff"), Color(hex: "#e8743b"), Color(hex: "#3ca951"), Color(hex: "#a463f2")]

private func shownName(_ rider: String, _ others: OtherRiders) -> String {
    rider == RiderRuns.shared.rider ? "You" : others.rider(rider)?.name ?? rider.capitalized
}

/// Two or more runs: on the time of day when they rode together, from each
/// one's start when compared.
struct CompareView: View {
    @ObservedObject private var others = OtherRiders.shared
    let runs: [RiderRun]
    let together: Bool
    @State private var tracks: [String: [TrackPoint]] = [:]
    @State private var f = 1.0

    var body: some View {
        let clock = RunsOnOneClock(runs.map { tracks[$0.rider + "/" + $0.id] ?? [] }, together: together)
        let c = clock.clock(f)
        let summaries = runs.compactMap { others.run($0.rider, $0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Map(interactionModes: [.zoom, .pan]) {
                    ForEach(Array(clock.tracks.enumerated()), id: \.offset) { i, t in
                        MapPolyline(coordinates: t.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                            .stroke(compareColors[i % compareColors.count].opacity(0.85), lineWidth: 3)
                    }
                    ForEach(runs.indices, id: \.self) { i in
                        if let p = clock.at(i, c) {
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                                Circle().fill(compareColors[i % compareColors.count]).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                            }
                        }
                    }
                }
                .frame(height: 300)
                .overlay { if clock.tracks.allSatisfy(\.isEmpty) { ProgressView() } }
                VStack(alignment: .leading, spacing: 8) {
                    Text(readout(clock, c)).font(.subheadline.monospacedDigit().bold())
                    Slider(value: $f, in: 0...1)
                    legend
                    glance(summaries)
                }
                .padding(.horizontal)
            }
            .padding(.bottom)
        }
        .navigationTitle(together ? "Rode together" : "Compare")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            for r in runs where r.rider != RiderRuns.shared.rider && others.runs[r.rider] == nil {
                await others.load(r.rider)
            }
            for r in runs {
                await others.track(r.rider, r.id) { t in tracks[r.rider + "/" + r.id] = t }
            }
        }
    }

    private func readout(_ clock: RunsOnOneClock, _ c: Double) -> String {
        let when = together ? RunText.clock(Date(timeIntervalSince1970: c)) : RunText.duration(c - clock.start)
        guard let d = clock.ahead(c), runs.count > 1 else { return when }
        if abs(d) < 5 { return "\(when) · level" }
        let who = shownName(runs[d > 0 ? 0 : 1].rider, others)
        let label = runs[0].rider == runs[1].rider ? (d > 0 ? "This run" : "That run") : who
        return "\(when) · \(label) \(Int(abs(d).rounded())) m ahead"
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(Array(runs.enumerated()), id: \.offset) { i, r in
                HStack(spacing: 4) {
                    Circle().fill(compareColors[i % compareColors.count]).frame(width: 8, height: 8)
                    Text(together ? shownName(r.rider, others)
                         : others.run(r.rider, r.id).map { RunText.day($0.start) } ?? r.id)
                        .font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func glance(_ rs: [RunSummary]) -> some View {
        if rs.count == runs.count {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(RunsSideBySide.rows(rs)) { row in
                    let w = row.winner(rs)
                    GridRow {
                        Text(row.label).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                        ForEach(Array(rs.enumerated()), id: \.offset) { i, r in
                            Text(text(row, r)).font(.subheadline.monospacedDigit())
                                .fontWeight(w == i ? .bold : .regular)
                                .foregroundStyle(w == i ? compareColors[i % compareColors.count] : .primary)
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
        }
    }

    private func text(_ row: RunsSideBySide, _ r: RunSummary) -> String {
        guard let v = row.value(r) else { return "—" }
        switch row.label {
        case "Time", "Course": return RunText.duration(v)
        case "Distance", "On foil": return String(format: "%.1f km", v)
        case "Best km": return RunText.pace(kmh: v)
        case "Max": return String(format: "%.1f", v)
        default: return "\(Int(v.rounded()))"
        }
    }
}

/// The run page's "Compare with…": who rode with you that day, your runs
/// on the same course (the fastest marked), then any of your runs.
struct ComparePicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = RiderRuns.shared
    @ObservedObject private var others = OtherRiders.shared
    let run: RunSummary
    let pick: (RiderRun, Bool) -> Void
    @State private var any = false

    var body: some View {
        let me = store.rider ?? ""
        let together = (store.together[run.id] ?? []).filter { o in
            others.rider(o.rider).map { $0.compare && $0.together } ?? true
        }
        let course = store.runs.filter { $0.id != run.id && $0.startBeach == run.startBeach && $0.endBeach == run.endBeach }
            .sorted { $0.start > $1.start }
        let fastest = course.filter { $0.courseSec != nil }.min { ($0.courseSec ?? 0) < ($1.courseSec ?? 0) }?.id
        NavigationStack {
            List {
                if !together.isEmpty {
                    Section("Rode together · \(RunText.day(run.start))") {
                        ForEach(together, id: \.runId) { o in
                            Button { choose(RiderRun(rider: o.rider, id: o.runId), true) } label: {
                                VStack(alignment: .leading) {
                                    Text(shownName(o.rider, others)).foregroundStyle(.primary)
                                    Text(o.overlapSec.map { "together \(RunText.duration($0))" } ?? "")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !course.isEmpty {
                    Section("Your runs on this course") {
                        ForEach(course.prefix(20)) { r in
                            Button { choose(RiderRun(rider: me, id: r.id), false) } label: {
                                HStack {
                                    Text(RunText.day(r.start)).foregroundStyle(.primary)
                                    Spacer()
                                    if let s = r.courseSec {
                                        Text((r.id == fastest ? "🏆 " : "") + "course \(RunText.duration(s))")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Any run…") {
                        List(store.runs.filter { $0.id != run.id }) { r in
                            Button { choose(RiderRun(rider: me, id: r.id), false) } label: {
                                RunRow(run: r, best: store.bests.contains(r.id))
                            }
                        }
                        .navigationTitle("Pick a run")
                    }
                } footer: {
                    Text("Riders who opted out of compare or together aren't listed.")
                }
            }
            .navigationTitle("Compare with…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await others.loadRiders() }
        }
    }

    private func choose(_ r: RiderRun, _ together: Bool) {
        pick(r, together)
        dismiss()
    }
}

/// You against another rider (those with versus on): the site's versus
/// page in one column. You're blue, they're orange.
struct VersusView: View {
    @ObservedObject private var store = RiderRuns.shared
    @ObservedObject private var others = OtherRiders.shared
    @AppStorage("versus-rider") private var picked = ""
    @State private var allTime = false

    var body: some View {
        let me = store.rider ?? ""
        let choices = others.riders.filter { $0.versus && $0.rider != me }
        let them = choices.first { $0.rider == picked } ?? choices.first
        let a = store.summary.versus
        let b = them.flatMap { others.summaries[$0.rider]?.versus }
        List {
            Section {
                Picker("Against", selection: Binding(get: { them?.rider ?? "" }, set: { picked = $0 })) {
                    ForEach(choices) { Text($0.name).tag($0.rider) }
                }
                Picker("When", selection: $allTime) {
                    Text(String(a?.year ?? Calendar.current.component(.year, from: Date()))).tag(false)
                    Text("All time").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if let a, let b, let them {
                Section {
                    header(them.name)
                    ForEach(allTime ? VersusRow.allTime : VersusRow.thisYear(a.year)) { r in row(r, a, b) }
                }
                Section("Average run") { ForEach(VersusRow.average) { r in row(r, a, b) } }
                Section("Distance by month") { months(a, b, them.name) }
                Section("Records") {
                    ForEach(a.records) { ra in
                        let rb = b.records.first { $0.key == ra.key }
                        recordRow(ra, rb)
                    }
                }
                let shared = SharedCourse.of(store.summary, others.summaries[them.rider] ?? RiderSummary())
                if !shared.isEmpty {
                    Section("Course times") {
                        ForEach(shared) { c in
                            let w = VersusRow.winner(c.a, c.b, lower: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.caption).foregroundStyle(.secondary)
                                sides(RunText.duration(c.a), RunText.duration(c.b), w, label: "best")
                                Text("\(c.aRuns) runs · \(c.bRuns) runs").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else if choices.isEmpty {
                Text("Nobody else has versus on yet.").foregroundStyle(.secondary)
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .navigationTitle("Versus")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: them?.rider) {
            if others.riders.isEmpty { await others.loadRiders() }
            if let r = them?.rider { await others.load(r) }
        }
    }

    private func header(_ name: String) -> some View {
        HStack {
            Text("You").bold().foregroundStyle(compareColors[0])
            Spacer()
            Text("vs").foregroundStyle(.secondary)
            Spacer()
            Text(name).bold().foregroundStyle(compareColors[1])
        }
    }

    private func sides(_ a: String, _ b: String, _ w: Int, label: String) -> some View {
        HStack {
            Text(a).monospacedDigit().fontWeight(w == -1 ? .bold : .regular)
                .foregroundStyle(w == -1 ? compareColors[0] : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(label).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Text(b).monospacedDigit().fontWeight(w == 1 ? .bold : .regular)
                .foregroundStyle(w == 1 ? compareColors[1] : .primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func row(_ r: VersusRow, _ a: VersusSide, _ b: VersusSide) -> some View {
        let va = a.value(r.group, r.key), vb = b.value(r.group, r.key)
        return sides(r.text(va), r.text(vb), VersusRow.winner(va, vb, lower: r.lower, neutral: r.neutral), label: r.label)
    }

    @ViewBuilder
    private func recordRow(_ ra: VersusRecord, _ rb: VersusRecord?) -> some View {
        let w = VersusRow.winner(ra.value, rb?.value, lower: ra.lower)
        let mine = sides(ra.display ?? "–", rb?.display ?? "–", w, label: ra.label)
        if let id = ra.runId {
            NavigationLink { RunPageView(id: id) } label: { mine }
        } else {
            mine
        }
    }

    private func months(_ a: VersusSide, _ b: VersusSide, _ name: String) -> some View {
        let cal = FeedTime.hawaiiCalendar
        let now = Date()
        let letters = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
        let labels: [String] = (0..<12).reversed().map { back in
            let d = cal.date(byAdding: .month, value: -back, to: now) ?? now
            return letters[cal.component(.month, from: d) - 1]
        }
        return Chart {
            ForEach(0..<12, id: \.self) { i in
                BarMark(x: .value("Month", "\(i)"), y: .value("km", a.months.indices.contains(i) ? a.months[i] : 0))
                    .foregroundStyle(compareColors[0]).position(by: .value("Rider", "You"))
                BarMark(x: .value("Month", "\(i)"), y: .value("km", b.months.indices.contains(i) ? b.months[i] : 0))
                    .foregroundStyle(compareColors[1]).position(by: .value("Rider", name))
            }
        }
        .chartXAxis {
            AxisMarks(values: (0..<12).map { "\($0)" }) { v in
                AxisValueLabel { Text(labels[Int(v.as(String.self) ?? "0") ?? 0]) }
            }
        }
        .frame(height: 150)
    }
}
