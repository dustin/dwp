import DwpFeed
import DwpUI
import SwiftUI

// A spot's page, shared by the watch app and the iPhone app: the lead
// station, rating, runs today (RunCard), second station, Wailea water, tide, swell, swell forecast and forecast.
// Every number shows its age.

/// What the app knows about its own data: updating, failed, or current.
struct FetchStatus {
    var loading: Bool
    var behind: Bool
    var failedAt: Date?
    var fetchedAt: Date?

    @MainActor init(store: Store, now: Date) {
        loading = store.loading
        behind = store.behind(now: now)
        failedAt = store.cantUpdate(now: now) ? store.failedAt : nil
        fetchedAt = store.fetchedAt
    }
}

/// Updating or can't: a small spinner or warning sign in the toolbar, so
/// nothing on the page moves when a refresh starts or ends. Nothing at all
/// when current: no hidden spinner (a hidden one still animates).
struct StatusBadge: View {
    let status: FetchStatus

    var body: some View {
        if status.loading {
            #if os(iOS)
            ProgressView().controlSize(.small).accessibilityLabel("Updating")
            #else
            // A still sign on the watch: a spinning one in the toolbar kept
            // the watch busy (the swipe test's page-pick → page-out went
            // from under 2.5 s to 3.3 s once it was there).
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel("Updating")
            #endif
        } else if status.failedAt != nil {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(WindClass.hard.color)
                .accessibilityLabel("Can't update")
        }
    }
}

extension View {
    /// The fetch status as a StatusBadge in a toolbar item of its own: top
    /// right on the watch, top left on iPhone, away from the record button
    /// so that never moves. Declared in the page's content (as in 76859a5,
    /// the last build that launched fine), never inside the record button's
    /// toolbar item.
    func fetchStatus(_ status: FetchStatus) -> some View {
        toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) { StatusBadge(status: status) }
            #else
            ToolbarItem(placement: .topBarTrailing) { StatusBadge(status: status) }
            #endif
        }
    }
}

/// Surf alerts in force, one line each: red for a warning, orange for an
/// advisory. Tap a line for the original NWS text in a sheet.
struct AlertLines: View {
    let alerts: [SurfAlert]
    let now: Date
    @State private var shown: SurfAlert?

    var body: some View {
        if !alerts.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(alerts) { a in
                    Button {
                        if a.details != nil { shown = a }
                    } label: {
                        Text(a.line(now: now) + (a.details == nil ? "" : " ›"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(a.warning == true ? .red : .orange)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .sheet(item: $shown) { a in AlertSheet(alert: a, now: now) }
        }
    }
}

/// The original NWS text of a surf alert.
struct AlertSheet: View {
    let alert: SurfAlert
    let now: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("⚠ " + alert.event)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(alert.warning == true ? .red : .orange)
                    Text(alert.line(now: now).replacingOccurrences(of: "⚠ " + alert.event + " · ", with: "") + "\n" + alert.issued)
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(Array((alert.details ?? "").components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, p in
                        Text(p).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    #if !os(watchOS)
                    if let u = alert.url, let url = URL(string: u) {
                        Link("NWS Honolulu", destination: url).font(.footnote).padding(.top, 4)
                    }
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            #if !os(watchOS)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            #endif
        }
    }
}

/// A spot's page on the watch: its content in a scroll view of its own.
/// The iPhone puts SpotContent in the Conditions tab's one scroll view.
struct SpotPage: View {
    #if os(watchOS)
    static let inset: CGFloat = 8
    #else
    static let inset: CGFloat = 16
    #endif

    let spot: Spot
    let feed: SpotFeed?
    let now: Date
    let status: FetchStatus

    var body: some View {
        ScrollView {
            SpotContent(spot: spot, feed: feed, now: now, status: status)
                .padding(.horizontal, Self.inset)
        }
        .navigationTitle(spot.label)
    }
}

/// Everything on a spot's page, with no scroll view.
struct SpotContent: View {
    let spot: Spot
    let feed: SpotFeed?
    let now: Date
    let status: FetchStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let feed {
                AlertLines(alerts: feed.alerts(now: now), now: now)
                SwellHeadsUpLine(swell: feed.swell, now: now)
                Group {
                    #if os(iOS)
                    // The run prediction first, then the wind at both ends
                    // side by side; the picker above already names the spot.
                    RatingCard(rating: feed.rating, now: now)
                    WindPair(stations: feed.stations, now: now)
                    #else
                    NowSection(feed: feed, now: now)
                    #endif
                }
                // Off screen for a while: dim until the refresh lands.
                .opacity(status.behind && status.loading ? 0.4 : 1)
                #if os(iOS)
                // The phone: Wailea water right under the wind, then the
                // links to Cams, Wind and Tides (dwp #109), then Runs today.
                if let water = feed.water {
                    Divider()
                    WaterSection(water: water, now: now)
                }
                ConditionsLinks(spot: spot)
                Divider()
                RunCard(spot: spot, counts: feed.counts,
                        suggest: feed.forecast?.window.map { FeedTime.clock($0.from) }, now: now)
                #else
                Divider()
                RunCard(spot: spot, counts: feed.counts,
                        suggest: feed.forecast?.window.map { FeedTime.clock($0.from) }, now: now)
                if let water = feed.water {
                    Divider()
                    WaterSection(water: water, now: now)
                }
                #endif
                if let tide = feed.tide {
                    Divider()
                    TideSection(tide: tide, now: now)
                }
                if let buoys = feed.buoys, !buoys.isEmpty {
                    Divider()
                    SwellSection(buoys: buoys, now: now)
                }
                if let swell = feed.swell {
                    Divider()
                    SwellForecastSection(swell: swell, now: now)
                }
                if let fc = feed.forecast {
                    Divider()
                    ForecastSection(forecast: fc, now: now)
                }
                #if os(iOS)
                WhereLink(spot: spot)
                #endif
            } else {
                Text(spot.label).font(.headline)
                ProgressView()
            }
        }
    }
}

#if os(iOS)
/// The run prediction as a card: the score, ten bars filled to it, and
/// "best bet" when it's the better side. Nothing once the rating is over an
/// hour old.
struct RatingCard: View {
    let rating: Rating?
    let now: Date

    var body: some View {
        if let r = rating, Freshness(stamp: r.stamp, now: now) != .gone {
            let color = r.dark ? Color.secondary : Self.color(r.score)
            VStack(alignment: .leading, spacing: 6) {
                if r.dark {
                    Text("Dark: no run rating").font(.headline)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(r.score)").font(.system(size: 36, weight: .bold, design: .rounded))
                        Text("/10").foregroundStyle(.secondary)
                        if r.best {
                            Text("· best bet").font(.footnote.weight(.semibold))
                                .foregroundStyle(WindClass.good.color).padding(.leading, 4)
                        }
                    }
                    HStack(spacing: 3) {
                        ForEach(0..<10, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(i < r.score ? color : Color.secondary.opacity(0.25))
                                .frame(height: 6)
                        }
                    }
                }
                Text("Run prediction").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.15)))
            .accessibilityElement(children: .combine)
        }
    }

    static func color(_ score: Int) -> Color {
        score >= 7 ? WindClass.good.color : score >= 4 ? WindClass.hard.color : WindClass.nogo.color
    }
}

/// The spot's stations side by side: the first is the top of the run, the
/// next the bottom (Kīhei and Wailea, Hoʻokipa and Kanaha).
struct WindPair: View {
    let stations: [Station]
    let now: Date

    var body: some View {
        Text("Wind").font(.headline)
        if stations.isEmpty {
            Text("No station reading").foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(stations.prefix(2).enumerated()), id: \.element.id) { i, s in
                    StationCard(role: stations.count > 1 ? (i == 0 ? "Top" : "Bottom") : nil, station: s, now: now)
                }
            }
        }
    }
}

/// One station: its speed, gust and lull, an arrow downwind, direction and
/// class, and the last hour.
struct StationCard: View {
    let role: String?
    let station: Station
    let now: Date

    var body: some View {
        let s = station
        let fresh = Freshness(stamp: s.stamp, now: now)
        VStack(alignment: .leading, spacing: 2) {
            if let role {
                Text(role.uppercased()).font(.caption2).foregroundStyle(.secondary)
            }
            Text(s.label).font(.subheadline.weight(.semibold)).lineLimit(1)
            AgeLabel(stamp: s.stamp, now: now)
            if fresh == .gone {
                Text("No reading in the last hour").font(.footnote).foregroundStyle(.secondary)
            } else {
                if fresh == .stale {
                    Text("Old reading").font(.caption2.weight(.semibold))
                        .foregroundStyle(WindClass.hard.color)
                }
                Group {
                    HStack(alignment: .center) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(kn(s.avg)).font(.system(size: 34, weight: .semibold, design: .rounded))
                            Text(windUnit()).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        WindDial(from: s.dir, color: classColor(s.windClass))
                            .frame(width: 36, height: 36)
                    }
                    let gl = gustLine(s)
                    if !gl.isEmpty { Text(gl).font(.footnote) }
                    HStack(spacing: 4) {
                        if let d = s.dir { Text("\(d)° \(Compass.name(d))").font(.footnote) }
                        ClassBadge(s.windClass)
                    }
                    Sparkline(s.trend, color: classColor(s.windClass)).frame(height: 20)
                }
                .opacity(fresh == .stale ? 0.5 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.3)))
    }

    func gustLine(_ s: Station) -> String {
        var parts: [String] = []
        if let g = s.gust { parts.append("gust \(kn(g))") }
        if let l = s.lull { parts.append("lull \(kn(l))") }
        return parts.joined(separator: " · ")
    }
}
#endif

// MARK: - Now

struct NowSection: View {
    let feed: SpotFeed
    let now: Date

    var body: some View {
        if let lead = feed.lead {
            let fresh = Freshness(stamp: lead.stamp, now: now)
            Text(feed.label).font(.headline)
            AgeLabel(stamp: lead.stamp, now: now)
            if fresh == .gone {
                Text("No reading in the last hour").foregroundStyle(.secondary)
            } else {
                if fresh == .stale {
                    Text("Old reading").font(.caption2.weight(.semibold))
                        .foregroundStyle(WindClass.hard.color)
                }
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(kn(lead.avg)).font(.system(size: 44, weight: .semibold, design: .rounded))
                            Text(windUnit()).foregroundStyle(.secondary)
                        }
                        Text(gustLine(lead)).font(.footnote)
                    }
                    Spacer()
                    WindDial(from: lead.dir, color: classColor(lead.windClass))
                        .frame(width: 44, height: 44)
                }
                .opacity(fresh == .stale ? 0.5 : 1)
                HStack {
                    if let d = lead.dir { Text("\(d)° \(Compass.name(d))").font(.footnote) }
                    ClassBadge(lead.windClass)
                }
                Sparkline(lead.trend, color: classColor(lead.windClass)).frame(height: 22)
            }
        } else {
            Text(feed.label).font(.headline)
            Text("No station reading").foregroundStyle(.secondary)
        }
        if let r = feed.rating, Freshness(stamp: r.stamp, now: now) != .gone {
            Text(r.dark ? "Dark: no run rating" : "Run \(r.score)/10\(r.best ? " · best bet" : "")")
                .font(.footnote.weight(.semibold))
        }
        ForEach(feed.stations.dropFirst()) { s in
            if Freshness(stamp: s.stamp, now: now) != .gone {
                Text("\(s.label) \(knGust(s.avg, s.gust))\(s.dir.map { " \($0)°" } ?? "") · \(Freshness.ago(s.stamp, now: now))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    func gustLine(_ s: Station) -> String {
        var parts: [String] = []
        if let g = s.gust { parts.append("gust \(kn(g))") }
        if let l = s.lull { parts.append("lull \(kn(l))") }
        return parts.joined(separator: " · ")
    }
}

struct AgeLabel: View {
    let stamp: String
    let now: Date

    var body: some View {
        let fresh = Freshness(stamp: stamp, now: now)
        Text(Freshness.agoAndClock(stamp, now: now))
            .font(.caption2)
            .foregroundStyle(fresh == .live ? WindClass.good.color : WindClass.hard.color)
    }
}

// MARK: - Forecast

struct ForecastSection: View {
    let forecast: Forecast
    let now: Date

    var body: some View {
        Text("Forecast").font(.headline)
        Text("Today to sunset \(FeedTime.clock(forecast.sunset))").font(.footnote.weight(.semibold))
        if forecast.hours.isEmpty {
            Text("Dark, or nothing left for today").foregroundStyle(.secondary)
        }
        let top = max(25, forecast.hours.map(\.avg).max() ?? 0)
        ForEach(forecast.hours) { h in
            // Each label keeps its natural width on one line; the bar gets the rest.
            HStack(spacing: 4) {
                Text(FeedTime.clock(h.ts)).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(classColor(h.windClass).opacity(0.7))
                        .frame(width: max(2, g.size.width * h.avg / top), height: 8)
                        .frame(maxHeight: .infinity)
                }
                .frame(minWidth: 20)
                Text(kn(h.avg)).lineLimit(1).fixedSize()
                Text("\(h.dir)°").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            .font(.system(size: 12).monospacedDigit())
            .frame(height: 16)
        }
        if let w = forecast.window {
            Text("Rideable \(FeedTime.clock(w.from))–\(FeedTime.clock(w.to)), peak ~\(kn(w.peak)) \(windUnit())\(peakDir(w).map { " \($0)°" } ?? "")")
                .font(.footnote.weight(.semibold))
        } else if !forecast.hours.isEmpty {
            Text("Not rideable for the rest of today").font(.footnote)
        }
        if let days = forecast.days, !days.isEmpty {
            ForEach(days) { d in DaySection(day: d, now: now) }
        } else {
            ForEach(forecast.afternoons) { a in
                HStack {
                    Text(FeedTime.weekday(a.day, now: now)).font(.footnote)
                    Spacer()
                    Text("\(kn(a.avg)) \(windUnit()) \(a.dir)°").font(.footnote)
                    ClassBadge(a.windClass)
                }
            }
        }
        Text("Typically within \(kn(forecast.typicalError)) \(windUnit()) of the forecast")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

extension ForecastSection {
    /// The direction at the window's peak hour.
    func peakDir(_ w: RideWindow) -> Int? { forecast.hours.first { $0.ts == w.peakAt }?.dir }
}

/// A coming day: its afternoon, a strip of each daylight hour's class, and
/// the rideable window.
struct DaySection: View {
    let day: ForecastDay
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(FeedTime.weekday(day.day, now: now)).font(.footnote.weight(.semibold))
                Spacer()
                if let a = day.afternoon {
                    Text("\(kn(a.avg)) \(windUnit()) \(a.dir)°").font(.footnote)
                    ClassBadge(a.windClass)
                }
            }
            ClassStrip(hours: day.hours)
            if let w = day.window {
                let d = day.hours.first { $0.ts == w.peakAt }?.dir
                Text("\(FeedTime.clock(w.from))–\(FeedTime.clock(w.to)), peak ~\(kn(w.peak)) \(windUnit())\(d.map { " \($0)°" } ?? "")")
                    .font(.caption2)
            } else {
                Text("Not rideable").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }
}

/// One cell per daylight hour in its class color, sunrise to sunset, with
/// the first hour's time and the last's under it.
struct ClassStrip: View {
    let hours: [ForecastHour]

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 1) {
                ForEach(hours) { h in
                    Rectangle().fill(classColor(h.windClass).opacity(h.windClass?.rideable == true ? 1 : 0.45))
                        .frame(height: 8)
                }
            }
            if let first = hours.first, let last = hours.last {
                // First and last hour at the ends, noon under its own cell.
                GeometryReader { g in
                    let cell = (g.size.width - CGFloat(hours.count - 1)) / CGFloat(hours.count)
                    ZStack(alignment: .topLeading) {
                        HStack {
                            Text(FeedTime.clock(first.ts))
                            Spacer()
                            Text(FeedTime.clock(last.ts))
                        }
                        if let i = hours.firstIndex(where: { FeedTime.clock($0.ts) == "12:00" }),
                           i > 1, i < hours.count - 2 {
                            Text("12:00")
                                .position(x: CGFloat(i) * (cell + 1) + cell / 2, y: 6)
                        }
                    }
                }
                .frame(height: 12)
                .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Tide

/// The height now (worked out from the turns, so it stays right however old
/// the file is), rising or falling, the next turns, and for Kaipukaihina
/// whether there's enough water.
struct TideSection: View {
    let tide: TideInfo
    let now: Date

    var body: some View {
        let h = tide.height(at: now)
        let coming = tide.upcoming(after: now)
        HStack(alignment: .firstTextBaseline) {
            Text("Tide").font(.headline)
            Spacer()
            if let h {
                Text("\(Units.current.height(h.ft)) \(h.rising ? "↑ rising" : "↓ falling")").font(.footnote)
            } else {
                Text("No prediction").font(.footnote).foregroundStyle(.secondary)
            }
        }
        Text(tide.spot).font(.caption2).foregroundStyle(.secondary)
        if let enough = tide.enough, let h {
            Text(enoughLine(enough: enough, height: h.ft))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(h.ft >= enough ? WindClass.good.color : WindClass.hard.color)
        }
        ForEach(coming.prefix(2)) { t in
            HStack {
                Text(t.high ? "High" : "Low").font(.footnote)
                Spacer()
                Text("\(FeedTime.clock(t.ts))  \(Units.current.height(t.ft))").font(.footnote)
            }
        }
    }

    /// "Enough water until 16:20" / "Too shallow until 23:29" (1.5 ft).
    func enoughLine(enough: Double, height: Double) -> String {
        let change = tide.enoughChange.flatMap { c in FeedTime.date(c).flatMap { $0 > now ? c : nil } }
        let level = "\(Units.current.height(enough))"
        if height >= enough {
            return change.map { "Enough water (\(level)) until \(FeedTime.clock($0))" } ?? "Enough water (\(level))"
        }
        return change.map { "Under \(level) until \(FeedTime.clock($0))" } ?? "Under \(level)"
    }

    func ft(_ v: Double) -> String { String(format: "%.1f", v) }
}

// MARK: - Water

/// The Wailea cam: which way the water is moving and how hard, and the
/// latest vision read, each with its age. Over 3 hours old isn't shown.
struct WaterSection: View {
    let water: Water
    let now: Date

    var body: some View {
        Text("Wailea water").font(.headline)
        if let m = water.motion, let d = FeedTime.date(m.stamp), now.timeIntervalSince(d) < 3 * 3600 {
            if let dx = m.dx, let toward = m.toward {
                Text("\(String(format: "%.1f", abs(dx))) px/s toward \(toward)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(m.opposed == true ? WindClass.nogo.color
                                     : m.carries == true ? WindClass.good.color : .primary)
                Text(motionNote(m)).font(.caption2).foregroundStyle(.secondary)
                if let down = m.down {
                    Text("Cam down since \(FeedTime.clock(down))").font(.caption2).foregroundStyle(WindClass.hard.color)
                }
            } else {
                Text("Not measured\(m.skipped.map { " (\($0))" } ?? "")").font(.footnote).foregroundStyle(.secondary)
            }
            Text(Freshness.agoAndClock(m.stamp, now: now)).font(.caption2)
                .foregroundStyle(Freshness(stamp: m.stamp, now: now) == .live ? Color.secondary : WindClass.hard.color)
        }
        if let r = water.read, let d = FeedTime.date(r.stamp), now.timeIntervalSince(d) < 3 * 3600, r.daylight {
            let what = [r.sea, r.shorebreak.map { "shorebreak \($0)" }].compactMap { $0 }.joined(separator: ", ")
            if !what.isEmpty { Text(what.prefix(1).uppercased() + what.dropFirst()).font(.footnote) }
            if let desc = r.description { Text(desc).font(.caption2).foregroundStyle(.secondary) }
            Text("Cam read \(Freshness.agoAndClock(r.stamp, now: now))").font(.caption2).foregroundStyle(.secondary)
        }
        if water.motion == nil && water.read == nil {
            Text("No cam reading").font(.footnote).foregroundStyle(.secondary)
        }
    }

    func motionNote(_ m: Water.Motion) -> String {
        var parts: [String] = []
        if let s = m.share { parts.append("\(s)% of the moving water") }
        if let w = m.whitecaps { parts.append("\(w) whitecap\(w == 1 ? "" : "s")") }
        if m.opposed == true { parts.append("against the run") } else if m.carries == true { parts.append("finish carries") }
        return parts.joined(separator: " · ")
    }
}
