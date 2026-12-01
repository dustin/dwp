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
    }
}

struct WindEntry: TimelineEntry {
    let date: Date
    let spot: Spot
    let feed: SpotFeed?
}

struct Provider: TimelineProvider {
    let spot: Spot

    func placeholder(in context: Context) -> WindEntry {
        WindEntry(date: Date(), spot: spot, feed: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (WindEntry) -> Void) {
        Task {
            let feed = try? await FeedClient().spot(spot)
            completion(WindEntry(date: Date(), spot: spot, feed: feed))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WindEntry>) -> Void) {
        Task {
            let now = Date()
            let feed = try? await FeedClient().spot(spot)
            // Extra entries redraw the staleness (dimmed past 15 min, hidden
            // past an hour) even if the next reload is late.
            let entries = [0, 10, 15, 20, 30, 45, 60].map {
                WindEntry(date: now.addingTimeInterval(Double($0) * 60), spot: spot, feed: feed)
            }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
        }
    }
}

// Widget needs a plain init(), so one small type per spot.
struct KiheiWidget: Widget {
    var body: some WidgetConfiguration { spotConfiguration(.kihei) }
}

struct MalikoWidget: Widget {
    var body: some WidgetConfiguration { spotConfiguration(.maliko) }
}

func spotConfiguration(_ spot: Spot) -> some WidgetConfiguration {
    StaticConfiguration(kind: "wind-\(spot.rawValue)", provider: Provider(spot: spot)) { entry in
        WindComplication(entry: entry)
            .containerBackground(.clear, for: .widget)
    }
    .configurationDisplayName("\(spot.label) wind")
    .description("Wind speed, direction and how good it is at \(spot.label).")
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
                Text(kn(lead?.avg)).font(.system(size: 20, weight: .semibold, design: .rounded))
                Text(lead?.dir.map { "\($0)°" } ?? "kn").font(.system(size: 9))
            }
        }
        .opacity(stale ? 0.5 : 1)
        .widgetAccentable()
    }

    // Speed and a downwind arrow; the direction in degrees along the corner.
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
            Text(lead?.dir.map { "\($0)° \(Compass.name($0))" } ?? "kn")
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
