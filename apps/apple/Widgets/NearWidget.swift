import DwpFeed
import SwiftUI
import WidgetKit

// Who's near (mockup "Nearby riders during a run", Dustin 2026-12-05): the
// nearest rider out, by distance and compass point, with how old that is.
// It never fetches. The app writes NearSnapshot to the shared group file
// while a run hears about riders nearby (Nearby) and reloads this; with no
// run going it shows a dash, so a face with it costs nothing off the water.

struct NearEntry: TimelineEntry {
    let date: Date
    let near: NearSnapshot?
}

struct NearProvider: TimelineProvider {
    func placeholder(in context: Context) -> NearEntry {
        NearEntry(date: Date(), near: NearSnapshot(rider: "walter", meters: 420, bearing: 28, t: Date().timeIntervalSince1970 - 12,
                                                   more: 2, at: Date().timeIntervalSince1970, running: true))
    }

    func getSnapshot(in context: Context, completion: @escaping (NearEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : NearEntry(date: Date(), near: NearSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NearEntry>) -> Void) {
        let now = Date(), near = NearSnapshot.load()
        // Entries so the age keeps counting, then the dash once it's too old;
        // the app reloads this whenever it hears more.
        let mins: [Double] = [0, 1, 2, 3, 5, 10, 15, 16]
        completion(Timeline(entries: mins.map { NearEntry(date: now.addingTimeInterval($0 * 60), near: near) }, policy: .never))
    }
}

struct NearWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "near", provider: NearProvider()) { entry in
            NearComplication(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Who's near")
        .description("The nearest rider out during your run. Shows a dash when you're not running.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct NearComplication: View {
    let entry: NearEntry
    @Environment(\.widgetFamily) private var family

    private var now: Double { entry.date.timeIntervalSince1970 }
    private var near: NearSnapshot? { entry.near.flatMap { $0.shown(now: now) ? $0 : nil } }
    private var age: Double { now - (near?.t ?? now) }
    private var distance: (String, String) { Geo.distance(near?.meters ?? .nan) }
    private var ageText: String {
        let t = Int(max(0, age))
        return t < 60 ? "\(t)s" : "\(t / 60) min"
    }

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryCorner: corner
        default: inline
        }
    }

    private var arrow: some View {
        Arrowhead().rotation(.degrees(near?.bearing ?? 0)).fill(.tint)
    }

    var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let n = near, let m = n.meters {
                VStack(spacing: 0) {
                    arrow.frame(width: 14, height: 14)
                    Text(m < 1000 ? "\(Int((m / 10).rounded()) * 10)" : String(format: "%.1f", m / 1000))
                        .font(.system(size: 13, weight: .semibold)).minimumScaleFactor(0.6)
                }
                .opacity(age > Radar.dimAfter ? 0.6 : 1)
            } else {
                VStack(spacing: 0) {
                    Text("NEAR").font(.system(size: 8, weight: .semibold))
                    Text("–").font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.secondary)
            }
        }
        .widgetAccentable()
    }

    var rectangular: some View {
        HStack(spacing: 6) {
            if let n = near, let b = n.bearing {
                arrow.frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\((n.rider ?? "").capitalized) \(distance.0) \(distance.1) \(Geo.compass(b))")
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    Text((n.more > 0 ? "+\(n.more) more out · " : "") + "\(ageText) ago")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Who's near").font(.headline)
                    Text(entry.near?.running == true ? "Nobody near" : "During your runs")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .opacity(age > Radar.dimAfter ? 0.6 : 1)
    }

    var corner: some View {
        Group {
            if near != nil { arrow.frame(width: 16, height: 16) } else { Text("–") }
        }
        .widgetLabel {
            Text(near.map { "\(($0.rider ?? "").capitalized) \(distance.0) \(distance.1)" } ?? "Nobody near")
        }
    }

    var inline: some View {
        guard let n = near, let b = n.bearing else { return Text("Nobody near") }
        return Text("\((n.rider ?? "").capitalized) \(distance.0) \(distance.1) \(Geo.compass(b))")
    }
}

/// An arrow pointing up, turned to the rider's compass bearing.
struct Arrowhead: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.72))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
