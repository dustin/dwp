import DwpFeed
import DwpUI
import SwiftUI

/// One page per spot, best bet first; swipe sideways between them and
/// scroll down a page for its forecast.
struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        // Ticks every 10 s so ages count up while the screen is on.
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            TabView {
                ForEach(store.order) { spot in
                    SpotPage(spot: spot, feed: store.feeds[spot], now: tl.date,
                             status: FetchStatus(store: store, now: tl.date))
                }
            }
            .tabViewStyle(.page)
        }
    }
}

/// What the app knows about its own data: updating, failed, or current.
struct FetchStatus {
    var loading: Bool
    var behind: Bool
    var failedAt: Date?
    var fetchedAt: Date?

    @MainActor init(store: Store, now: Date) {
        loading = store.loading
        behind = store.behind(now: now)
        failedAt = store.failedAt
        fetchedAt = store.fetchedAt
    }
}

struct StatusLine: View {
    let status: FetchStatus

    var body: some View {
        if status.loading {
            Label("Updating…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption2).foregroundStyle(.secondary)
        } else if status.failedAt != nil {
            Label("Can't update", systemImage: "exclamationmark.triangle")
                .font(.caption2).foregroundStyle(WindClass.hard.color)
        }
    }
}

struct SpotPage: View {
    let spot: Spot
    let feed: SpotFeed?
    let now: Date
    let status: FetchStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                StatusLine(status: status)
                if let feed {
                    NowSection(feed: feed, now: now)
                        // Off screen for a while: dim until the refresh lands.
                        .opacity(status.behind && status.loading ? 0.4 : 1)
                    if let fc = feed.forecast {
                        Divider()
                        ForecastSection(forecast: fc)
                    }
                } else {
                    Text(spot.label).font(.headline)
                    ProgressView()
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle(spot.label)
    }
}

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
                            Text("kn").foregroundStyle(.secondary)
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
                Text("\(s.label) \(kn(s.avg)) kn\(s.dir.map { " " + Compass.name($0) } ?? "") · \(Freshness.ago(s.stamp, now: now))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if let next = feed.tides?.first(where: { (FeedTime.date($0.ts) ?? .distantPast) > now }) {
            Text("\(next.type == "H" ? "High" : "Low") \(FeedTime.clock(next.ts)) \(String(format: "%.1f", next.ft)) ft")
                .font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(feed.buoy ?? [], id: \.self) { line in
            Text(line).font(.footnote).foregroundStyle(.secondary)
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

    var body: some View {
        Text("Forecast to sunset \(FeedTime.clock(forecast.sunset))").font(.headline)
        if forecast.hours.isEmpty {
            Text("Dark, or nothing left for today").foregroundStyle(.secondary)
        }
        let top = max(25, forecast.hours.map(\.avg).max() ?? 0)
        ForEach(forecast.hours) { h in
            HStack(spacing: 6) {
                Text(FeedTime.clock(h.ts)).font(.caption2).foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .leading)
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(classColor(h.windClass).opacity(0.6))
                        .frame(width: max(2, g.size.width * h.avg / top))
                }
                .frame(height: 10)
                Text(kn(h.avg)).font(.caption2).frame(width: 20, alignment: .trailing)
            }
        }
        if let w = forecast.window {
            Text("Rideable \(FeedTime.clock(w.from))–\(FeedTime.clock(w.to)), peak ~\(kn(w.peak)) kn")
                .font(.footnote.weight(.semibold))
        } else if !forecast.hours.isEmpty {
            Text("Not rideable for the rest of today").font(.footnote)
        }
        ForEach(forecast.afternoons) { a in
            HStack {
                Text(FeedTime.weekday(a.day)).font(.footnote)
                Spacer()
                Text("\(kn(a.avg)) kn \(Compass.name(a.dir))").font(.footnote)
                ClassBadge(a.windClass)
            }
        }
        Text("Afternoons 12–16; typically within \(kn(forecast.typicalError)) kn")
            .font(.caption2).foregroundStyle(.secondary)
    }
}
