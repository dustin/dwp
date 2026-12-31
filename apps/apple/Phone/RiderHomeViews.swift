import Charts
import DwpFeed
import SwiftUI

// The rider home at the top of the You tab (dwp #106): totals for a year or
// all time, the last six months as a calendar, km by month, the latest
// achievements, and the calendar's and achievements' own pages. All from
// RiderRuns (runs.csv and summary.json, cached), so it draws at once.
// Android: apps/android/phone/.../RiderHome.kt.

/// The You tab's home sections. Empty until summary.json is cached.
struct RiderHomeSections: View {
    @ObservedObject private var store = RiderRuns.shared
    /// The year shown, or nil for all time.
    @State private var year: Int?
    @State private var picked = false

    var body: some View {
        let years = RiderHome.years(store.summary)
        if let latest = years.first {
            let shown = picked ? year : latest
            let t = RiderHome.totals(store.summary, year: shown)
            Section {
                Picker("Totals", selection: Binding(get: { shown ?? 0 }, set: { year = $0 == 0 ? nil : $0; picked = true })) {
                    Text(String(latest)).tag(latest)
                    Text("All time").tag(0)
                }
                .pickerStyle(.segmented)
                GlanceGrid(rows: [
                    [("Runs", HomeText.count(t.runs)), ("Distance", "\(HomeText.count(t.km)) km"),
                     ("Time", "\(HomeText.count(t.hours)) h")],
                    [("On foil", "\(HomeText.count(t.foilKm)) km"), ("Foil time", "\(HomeText.count(t.foilHours)) h"),
                     ("Days out", HomeText.count(t.days))],
                ])
            }
            Section {
                NavigationLink { HomeCalendarView() } label: {
                    HeatGrid(weeks: RiderHome.recentWeeks(26, days: store.summary.days))
                        .padding(.vertical, 4)
                }.opens("calendar")
            } header: { Text("Calendar") }
            Section {
                DistanceBars(summary: store.summary, year: shown)
            } header: { Text(shown == nil ? "Distance by year" : "Distance by month") }
            let latestRecords = store.achievements.flatMap { a in a.records.map { (a, $0) } }.prefix(2)
            if !latestRecords.isEmpty {
                Section {
                    ForEach(Array(latestRecords.enumerated()), id: \.offset) { _, ar in
                        NavigationLink { RunPageView(id: ar.0.runId) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((ar.1.holds ? "🏆 " : "") + [ar.1.title, ar.1.value].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                                Text(([RunText.day(ar.0.start)] + [ar.1.was].compactMap { $0 }).joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.opens("run:\(ar.0.runId)")
                    }
                    NavigationLink("All achievements") { AchievementsView() }.opens("achievements")
                } header: { Text("Latest achievements") }
            }
        }
    }
}

enum HomeText {
    private static let number: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    /// 1,490
    static func count(_ v: Double) -> String { number.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v.rounded()))" }
    static func count(_ v: Int) -> String { count(Double(v)) }

    private static let keyF: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = FeedTime.hawaii
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "Thu 2026-11-19" for "2026-11-19".
    static func day(_ key: String) -> String { keyF.date(from: key).map(RunText.day) ?? key }
}

/// Weeks as columns, Sunday at the top, brighter green for more km. Tapping
/// a day calls `tap` (when given) with it.
struct HeatGrid: View {
    let weeks: [[HomeCell?]]
    var selected: String? = nil
    var tap: ((String) -> Void)? = nil

    static let shades: [Color] = [
        Color(.tertiarySystemFill),
        Color(red: 0.12, green: 0.30, blue: 0.16),
        Color(red: 0.18, green: 0.49, blue: 0.24),
        Color(red: 0.31, green: 0.75, blue: 0.37),
        Color(red: 0.61, green: 0.91, blue: 0.54),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                VStack(spacing: 2) {
                    ForEach(0..<7, id: \.self) { i in
                        let c = i < week.count ? week[i] : nil
                        RoundedRectangle(cornerRadius: 2)
                            .fill(c.map { Self.shades[min($0.level, 4)] } ?? .clear)
                            .overlay {
                                if let c, c.day == selected { RoundedRectangle(cornerRadius: 2).stroke(.primary, lineWidth: 1.5) }
                            }
                            .aspectRatio(1, contentMode: .fit)
                            .contentShape(Rectangle())
                            .onTapGesture { if let c, let tap { tap(c.day) } }
                    }
                }
            }
        }
        // Without a tap action (the You page's card), the cells must not
        // take taps: their tap gestures swallowed the row's link, so the
        // calendar never opened (found by the navigation walk).
        .allowsHitTesting(tap != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Calendar of runs")
    }
}

/// km a month in one year (this month lighter), or km a year for all time.
struct DistanceBars: View {
    let summary: RiderSummary
    let year: Int?

    var body: some View {
        // Month names keep the x values apart; the axis shows their first letter.
        let bars: [(String, Double, Bool)] = {
            if let year {
                let now = Calendar.current.dateComponents(in: FeedTime.hawaii, from: Date())
                let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                return RiderHome.monthKm(summary, year: year).enumerated().map { i, km in
                    (names[i], km, now.year == year && now.month == i + 1)
                }
            }
            return RiderHome.yearKm(summary).map { (String($0.year), $0.km, false) }
        }()
        Chart {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, b in
                BarMark(x: .value("When", b.0), y: .value("km", b.1))
                    .foregroundStyle(b.2 ? Color.blue.opacity(0.55) : Color.blue)
            }
        }
        .chartXAxis {
            AxisMarks { v in
                AxisValueLabel { if let s = v.as(String.self) { Text(year == nil ? s : String(s.prefix(1))) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let km = v.as(Double.self) { Text("\(Int(km))") } }
            }
        }
        .frame(height: 110)
        .padding(.vertical, 4)
    }
}

/// Every year a card, newest first, in two halves; tap a day for its runs.
struct HomeCalendarView: View {
    @ObservedObject private var store = RiderRuns.shared
    @State private var selected: String?

    var body: some View { screenBody.screenName("calendar") }

    @ViewBuilder private var screenBody: some View {
        let days = store.summary.days
        List {
            if let selected {
                let runs = RiderHome.runs(store.runs, on: selected)
                Section(HomeText.day(selected)) {
                    if runs.isEmpty {
                        Text("No downwinds that day.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(runs) { r in
                        NavigationLink { RunPageView(id: r.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.startBeach) → \(r.endBeach)").font(.headline)
                                Text([RunText.clock(r.start), Units.current.distanceKm(r.distanceKm, 1), RunText.duration(r.durationSec)]
                                    .joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.opens("run:\(r.id)")
                    }
                }
            }
            ForEach(RiderHome.years(store.summary), id: \.self) { y in
                let t = RiderHome.totals(store.summary, year: y)
                Section {
                    VStack(spacing: 8) {
                        ForEach(Array(RiderHome.halves(y, days: days).enumerated()), id: \.offset) { _, half in
                            HeatGrid(weeks: half, selected: selected) { d in
                                selected = selected == d ? nil : d
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    HStack {
                        Text(String(y))
                        Spacer()
                        Text("\(HomeText.count(t.runs)) runs · \(HomeText.count(t.km)) km").monospacedDigit()
                    }
                }
            }
        }
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The achievements page: a card a run, newest first, with what it set and
/// the old mark; chips for the activity when there's more than one.
struct AchievementsView: View {
    @ObservedObject private var store = RiderRuns.shared
    @State private var activity: String?

    var body: some View { screenBody.screenName("achievements") }

    @ViewBuilder private var screenBody: some View {
        let byId = Dictionary(store.runs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let slug: (AchievementRun) -> String = { byId[$0.runId]?.activity ?? Activity.defaultSlug }
        let slugs = store.achievements.reduce(into: [String]()) { out, a in
            if !out.contains(slug(a)) { out.append(slug(a)) }
        }
        let rank: (String) -> Int = { s in Activity.builtIn.firstIndex { $0.slug == s } ?? Activity.builtIn.count }
        let ordered = slugs.sorted { (rank($0), $0) < (rank($1), $1) }
        let shown = activity ?? ordered.first
        List {
            if ordered.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ordered, id: \.self) { s in
                            Button(Activity.builtIn.first { $0.slug == s }?.name ?? s) { activity = s }
                                .buttonStyle(.bordered)
                                .tint(s == shown ? .blue : .secondary)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                .listRowBackground(Color.clear)
            }
            ForEach(store.achievements.filter { ordered.count <= 1 || slug($0) == shown }) { a in
                Section {
                    NavigationLink { RunPageView(id: a.runId) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(([RunText.day(a.start)] + [byId[a.runId].map { "\($0.startBeach) → \($0.endBeach)" }].compactMap { $0 })
                                .joined(separator: " · "))
                                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                            ForEach(Array(a.records.enumerated()), id: \.offset) { _, r in
                                HStack(alignment: .firstTextBaseline) {
                                    Text((r.holds ? "🏆 " : "") + r.title).font(.footnote).lineLimit(2)
                                    Spacer()
                                    Text(r.display).font(.footnote.bold()).monospacedDigit()
                                    if let w = r.was { Text(w).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
                                }
                                if r.event, let n = r.note, !n.isEmpty {
                                    Text(n).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.opens("run:\(a.runId)")
                }
            }
            if store.achievements.isEmpty {
                ContentUnavailableView("No achievements yet", systemImage: "trophy")
            }
        }
        .navigationTitle("Achievements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
