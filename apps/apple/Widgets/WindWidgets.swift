import DwpFeed
import DwpUI
import SwiftUI
import WidgetKit

// Complications: one per spot (Kīhei, Maliko), each in the circular,
// corner, rectangular and inline families. Each reload fetches that spot's
// file; WidgetKit allows a reload about every 15 minutes.

@main
struct WindWidgets: WidgetBundle {
    var body: some Widget {
        KiheiWidget()
        MalikoWidget()
        PickWidget()
        NearWidget()
    }
}

struct WindEntry: TimelineEntry {
    let date: Date
    let spot: Spot
    let feed: SpotFeed?
    /// Drawn for the face's complication picker: name the spot. On the
    /// face itself the space goes to bigger numbers.
    var preview = false
}

struct Provider: TimelineProvider {
    let spot: Spot

    /// Fresh if the CDN answers within its short timeout, else the last good
    /// copy on disk (the complication shows its age).
    static func feed(_ spot: Spot) async -> SpotFeed? {
        let client = FeedClient()
        if let f = try? await client.spot(spot) { return f }
        return client.cachedSpot(spot)
    }

    func placeholder(in context: Context) -> WindEntry {
        WindEntry(date: Date(), spot: spot, feed: nil, preview: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (WindEntry) -> Void) {
        Task {
            let feed = await Self.feed(spot)
            completion(WindEntry(date: Date(), spot: spot, feed: feed, preview: context.isPreview))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WindEntry>) -> Void) {
        Task {
            let now = Date()
            let feed = await Self.feed(spot)
            // Extra entries redraw the staleness (dimmed past 15 min, hidden
            // past an hour) even if the next reload is late.
            let entries = [0, 10, 15, 20, 30, 45, 60].map {
                WindEntry(date: now.addingTimeInterval(Double($0) * 60), spot: spot, feed: feed)
            }
            // No reloads overnight, so daylight gets watchOS's reload allowance.
            completion(Timeline(entries: entries, policy: .after(FeedTime.nextFetch(after: now, every: 15 * 60))))
        }
    }
}

// Widget needs a plain init(), so one small type per spot. The names and
// descriptions must be string literals: WidgetKit asserts (and the
// extension crashes, so no complications show) on interpolated ones.
struct KiheiWidget: Widget {
    var body: some WidgetConfiguration {
        spotConfiguration(.kihei)
            .configurationDisplayName("Kīhei wind")
            .description("Wind speed, direction and how good it is at Kīhei.")
    }
}

struct MalikoWidget: Widget {
    var body: some WidgetConfiguration {
        spotConfiguration(.maliko)
            .configurationDisplayName("Maliko wind")
            .description("Wind speed, direction and how good it is at Maliko.")
    }
}

func spotConfiguration(_ spot: Spot) -> some WidgetConfiguration {
    StaticConfiguration(kind: "wind-\(spot.rawValue)", provider: Provider(spot: spot)) { entry in
        WindComplication(entry: entry)
            .widgetURL(URL(string: "downwindpro://\(spot.rawValue)"))
            .containerBackground(.clear, for: .widget)
    }
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
}

struct WindComplication: View {
    let entry: WindEntry
    @Environment(\.widgetFamily) private var family

    /// The lead station's reading, unless it's over an hour old.
    var lead: Station? {
        guard let s = entry.feed?.lead, Freshness(stamp: s.stamp, now: entry.date) != .gone else { return nil }
        return s
    }

    var stale: Bool {
        guard let s = lead else { return true }
        return Freshness(stamp: s.stamp, now: entry.date) != .live
    }

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryCorner: corner
        case .accessoryRectangular: rectangular
        default: inline
        }
    }

    // Number in the middle, ring in the class color, notch where it blows from.
    var circular: some View {
        ZStack {
            Circle().stroke(classColor(lead?.windClass), lineWidth: 4)
            if let d = lead?.dir {
                // Pinned to the top of a full-size frame, so it turns about the center.
                Triangle().fill(.primary)
                    .frame(width: 8, height: 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .rotationEffect(.degrees(Double(d)))
            }
            VStack(spacing: -2) {
                // In the picker, the spot on top so it's clear which one this is.
                if entry.preview { Text(entry.spot.short).font(.system(size: 7, weight: .semibold)) }
                Text(kn(lead?.avg)).font(.system(size: entry.preview ? 18 : 22, weight: .semibold, design: .rounded))
                Text(lead?.dir.map { "\($0)°" } ?? "kn").font(.system(size: entry.preview ? 8 : 10))
            }
        }
        .opacity(stale ? 0.5 : 1)
        .widgetAccentable()
    }

    // Speed and a downwind arrow; the direction along the corner (and the spot, in the picker).
    var corner: some View {
        ZStack {
            if let d = lead?.dir {
                ArrowShape().fill(classColor(lead?.windClass))
                    .frame(width: 10, height: 16)
                    .rotationEffect(.degrees(Double(d + 180)))
                    .offset(x: 6, y: -8)
            }
            Text(kn(lead?.avg)).font(.system(size: 18, weight: .semibold, design: .rounded))
                .offset(x: -4, y: 6)
        }
        // The direction curves along the corner.
        .widgetLabel {
            Text("\(entry.preview ? entry.spot.short + " " : "")\(lead?.dir.map { "\($0)° \(Compass.name($0))" } ?? "kn")")
                .foregroundStyle(classColor(lead?.windClass))
        }
        .opacity(stale ? 0.5 : 1)
    }

    var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let s = lead {
                HStack(spacing: 4) {
                    Text("\(entry.spot.label) \(kn(s.avg)) kn").font(.headline)
                    if let d = s.dir { Text("\(d)°").font(.headline) }
                    Spacer(minLength: 0)
                    Text(s.windClass?.label ?? "").font(.caption2)
                        .foregroundStyle(classColor(s.windClass))
                }
                Text(detail(s)).font(.caption2).foregroundStyle(.secondary)
                age(s).font(.caption2).foregroundStyle(stale ? WindClass.hard.color : .secondary)
                Sparkline(s.trend, color: classColor(s.windClass)).frame(height: 10)
            } else {
                Text(entry.spot.label).font(.headline)
                Text("No recent reading").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .opacity(stale && lead != nil ? 0.6 : 1)
    }

    var inline: some View {
        if let s = lead {
            let arrow = s.dir.map { Compass.downwindArrow($0) + " " } ?? ""
            let dir = s.dir.map { " \($0)°" } ?? ""
            return Text("\(arrow)\(entry.spot.label) \(kn(s.avg))\(dir) \(s.windClass?.label ?? "")")
        }
        return Text("\(entry.spot.label) –")
    }

    func detail(_ s: Station) -> String {
        var parts: [String] = []
        if let g = s.gust { parts.append("gust \(kn(g))") }
        if let r = entry.feed?.rating, !r.dark { parts.append("run \(r.score)/10") }
        return parts.joined(separator: " · ")
    }

    /// The reading's time and a live-counting age ("11:38 · 4 min").
    func age(_ s: Station) -> Text {
        guard let d = FeedTime.date(s.stamp) else { return Text("") }
        return Text("\(FeedTime.clock(s.stamp)) · \(d, style: .relative)")
    }
}

// MARK: - Today's pick

struct PickEntry: TimelineEntry {
    let date: Date
    let pick: Pick?
}

struct PickProvider: TimelineProvider {
    static func pick() async -> Pick? {
        let client = FeedClient()
        if let s = try? await client.summary() { return s.pick }
        return client.cachedSummary()?.pick
    }

    func placeholder(in context: Context) -> PickEntry { PickEntry(date: Date(), pick: nil) }

    func getSnapshot(in context: Context, completion: @escaping (PickEntry) -> Void) {
        Task { completion(PickEntry(date: Date(), pick: await PickProvider.pick())) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PickEntry>) -> Void) {
        Task {
            let now = Date()
            let pick = await PickProvider.pick()
            // Hourly entries so a window that's passed, or a new day, redraws.
            let entries = (0...3).map { PickEntry(date: now.addingTimeInterval(Double($0) * 3600), pick: pick) }
            completion(Timeline(entries: entries, policy: .after(FeedTime.nextFetch(after: now, every: 30 * 60))))
        }
    }
}

struct PickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "pick", provider: PickProvider()) { entry in
            PickComplication(entry: entry).containerBackground(.clear, for: .widget)
                .widgetURL(URL(string: "downwindpro://pick"))
        }
        .configurationDisplayName("Today's pick")
        .description("Where and when the forecast looks best today.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct PickComplication: View {
    let entry: PickEntry
    @Environment(\.widgetFamily) private var family

    /// Today's pick only; yesterday's says nothing.
    var pick: Pick? { entry.pick.flatMap { $0.isToday(entry.date) ? $0 : nil } }
    var window: RideWindow? { pick?.window }
    var color: Color { window == nil ? .secondary : classColor(pick?.peakClass) }

    var hours: String {
        guard let w = window else { return "–" }
        return "\(FeedTime.clock(w.from).prefix(2))–\(FeedTime.clock(w.to).prefix(2))"
    }

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryCorner: corner
        case .accessoryRectangular: rectangular
        default: inline
        }
    }

    var circular: some View {
        ZStack {
            Circle().stroke(color, lineWidth: 4)
            VStack(spacing: -1) {
                Text("PICK").font(.system(size: 7, weight: .semibold)).foregroundStyle(color)
                Text(window != nil ? (pick?.spot?.short ?? "–") : "–").font(.system(size: 15, weight: .bold, design: .rounded))
                Text(hours).font(.system(size: 9))
            }
        }
        .widgetAccentable()
    }

    var corner: some View {
        VStack(spacing: -2) {
            Text(window != nil ? (pick?.spot?.short ?? "–") : "–").font(.system(size: 15, weight: .bold, design: .rounded))
            if let w = window { Text("\(kn(w.peak)) kn").font(.system(size: 11)) }
        }
        .widgetLabel {
            Text(cornerLabel).foregroundStyle(color)
        }
    }

    var cornerLabel: String {
        guard window != nil else { return pick?.dark == true ? "Dark" : "No pick today" }
        return "\(hours) · \(pick?.peakDir.map { "\($0)°" } ?? "")\(pick?.peakClass.map { " " + $0.label } ?? "")"
    }

    var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let p = pick, let w = window, let label = p.label {
                Text("Pick: \(label)").font(.headline).foregroundStyle(color)
                Text("\(FeedTime.clock(w.from))–\(FeedTime.clock(w.to)) ~\(kn(w.peak)) kn\(p.peakDir.map { " \($0)°" } ?? "")")
                    .font(.caption)
                ForEach(p.others) { o in
                    Text(o.window.map { "\(o.label) \(FeedTime.clock($0.from))–\(FeedTime.clock($0.to)) ~\(kn($0.peak)) kn" }
                         ?? "\(o.label): not rideable")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("Today's pick").font(.headline)
                Text(pick?.dark == true ? "Dark, see you tomorrow" : pick == nil ? "No forecast yet" : "Nothing rideable today")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    var inline: some View {
        guard let p = pick, let w = window, let label = p.label else {
            return Text(pick?.dark == true ? "Dark" : "No pick today")
        }
        return Text("Pick: \(label) \(hours) ~\(kn(w.peak)) kn")
    }
}

/// A triangle pointing down, for the circular notch.
struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
