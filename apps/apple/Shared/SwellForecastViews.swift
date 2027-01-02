#if os(iOS)
import Charts
#endif
import DwpFeed
import DwpUI
import SwiftUI

// The north shore swell forecast on the Maliko page (watch and phone):
// a heads-up line up top while a big swell is on the way, and a section
// with each day's biggest swell (and, on the phone, a 6-day chart), as on
// downwind.pro/maliko.html.

private let headsUpColor = Color.orange

/// "🌊 Big NNW swell · Mon 15 ft @ 18 s ›": tap for the whole heads-up.
struct SwellHeadsUpLine: View {
    let swell: SwellForecast?
    let now: Date
    @State private var shown: SwellHeadsUp?

    var body: some View {
        if let h = swell?.headsUp(now: now) {
            Button { shown = h } label: {
                Text("🌊 " + h.short + " ›")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(headsUpColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .sheet(item: $shown) { h in SwellHeadsUpSheet(headsUp: h) }
        }
    }
}

struct SwellHeadsUpSheet: View {
    let headsUp: SwellHeadsUp
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("🌊 Big swell").font(.title3.weight(.bold)).foregroundStyle(headsUpColor)
                    Text(headsUp.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("Open-water height off Pauwela, from the PacIOOS wave model.")
                        .font(.caption2).foregroundStyle(.secondary)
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

/// The watch buoy page's forecast: a bar per day (each day's biggest
/// daylight hour, the biggest in orange), then the first few days as rows.
struct SwellForecastBrief: View {
    let swell: SwellForecast
    let now: Date
    var rows = 3

    var body: some View {
        let days = swell.days
        let top = days.map(\.hs).max() ?? 0
        Text("Forecast").font(.headline)
        if top > 0 {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(days) { d in
                    VStack(spacing: 1) {
                        Text("\(Int(Units.current.heightOf(d.hs).rounded()))").font(.system(size: 10)).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(d.hs == top ? headsUpColor : Color(red: 0.43, green: 0.66, blue: 1))
                            .frame(height: max(2, 40 * d.hs / top))
                        Text(String(FeedTime.weekday(d.day, now: .distantPast).prefix(1))).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 70, alignment: .bottom)
        }
        if let peak = days.max(by: { $0.hs < $1.hs }) {
            Text("Biggest daylight hour each day · peak \(FeedTime.weekday(peak.day, now: now)) \(Units.current.heightWhole(peak.hs)) @ \(Int(peak.tp.rounded())) s")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(days.prefix(rows)) { d in
            HStack(spacing: 4) {
                Text(FeedTime.weekday(d.day, now: now)).frame(width: 32, alignment: .leading)
                Text(Units.current.heightWhole(d.hs)).fontWeight(.semibold)
                Text("@ \(Int(d.tp.rounded())) s").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(Compass.downwindArrow(Int(d.dp))) \(Int(d.dp))°").foregroundStyle(.secondary)
            }
            .font(.footnote.monospacedDigit())
        }
    }
}

struct SwellForecastSection: View {
    let swell: SwellForecast
    let now: Date

    /// Only the north shore's has a "big" (buoy pages elsewhere don't).
    private var big: Double? { swell.big }

    private func isBig(_ hs: Double) -> Bool { big.map { hs >= $0 } ?? false }

    private var footnote: String {
        let place = swell.where ?? "off Pauwela"
        let model = swell.model?.contains("global") == true ? "PacIOOS global wave model" : "PacIOOS wave model"
        let bigText = big.map { " \(Int($0)) ft or more is big." } ?? ""
        return "Open-water height \(place) (\(model)), each day's biggest hour 06:00–18:00.\(bigText)"
    }

    var body: some View {
        Text("Swell forecast").font(.headline)
        if let h = swell.headsUp(now: now) {
            Text(h.text).font(.footnote).foregroundStyle(headsUpColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        #if os(iOS)
        chart.frame(height: 160)
        #endif
        ForEach(swell.days) { d in
            HStack(spacing: 6) {
                Text(FeedTime.weekday(d.day, now: now)).frame(width: 44, alignment: .leading)
                Text("\(Units.current.heightWhole(d.hs))")
                    .fontWeight(isBig(d.hs) ? .bold : .regular)
                    .foregroundStyle(isBig(d.hs) ? headsUpColor : .primary)
                Text("@ \(Int(d.tp.rounded())) s").foregroundStyle(.secondary)
                Spacer()
                Text("\(Compass.downwindArrow(Int(d.dp))) \(Int(d.dp))°").foregroundStyle(.secondary)
            }
            .font(.footnote.monospacedDigit())
        }
        Text(footnote)
            .font(.caption2).foregroundStyle(.secondary)
    }

    #if os(iOS)
    private var chart: some View {
        let points = swell.hours.compactMap { h in h.date.map { (date: $0, hour: h) } }
        let peak = points.max { $0.hour.hs < $1.hour.hs }
        return Chart {
            if let big {
                RuleMark(y: .value("Big", big))
                    .foregroundStyle(headsUpColor.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            ForEach(points, id: \.hour.t) { p in
                LineMark(x: .value("Time", p.date), y: .value("ft", p.hour.hs))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            if let peak {
                PointMark(x: .value("Time", peak.date), y: .value("ft", peak.hour.hs))
                    .foregroundStyle(headsUpColor)
                    .annotation(position: .top) {
                        Text(peak.hour.line).font(.caption2.weight(.semibold)).foregroundStyle(headsUpColor)
                    }
            }
        }
        .chartYScale(domain: 0...max((big ?? 0) + 3, ((peak?.hour.hs ?? 0) / 3).rounded(.up) * 3 + 2))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
            }
        }
        .environment(\.timeZone, FeedTime.hawaii)
    }
    #endif
}
