import DwpFeed
import SwiftUI

// One run page as the watch draws it. Shared so the phone's screen editor
// can show the same thing with sample values (RunNow.sample).

/// One page: its layout's slots.
struct PageView: View {
    let page: RunPage
    let now: RunNow
    /// RunScreen.showUnits.
    var units = true

    /// Always as many slots as the layout draws, even mid-edit: a short
    /// page must never index past its end (it crashed the phone's editor).
    /// (Outside body: a mutating statement there is a ViewBuilder error.)
    private var slots: [Slot] {
        var fitted = page
        fitted.fit()
        return fitted.slots
    }

    var body: some View {
        let s = slots
        switch page.layout {
        case .one:
            Cell(slot: s[0], now: now, size: 110)
        case .two:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 72)
                Cell(slot: s[1], now: now, size: 72)
            }
        case .three:
            // Cells take whatever they're offered, so the split is set: 60/40.
            GeometryReader { g in
                VStack(spacing: 4) {
                    Cell(slot: s[0], now: now, size: 80).frame(height: (g.size.height - 4) * 0.6)
                    HStack(spacing: 4) {
                        Cell(slot: s[1], now: now, size: 40)
                        Cell(slot: s[2], now: now, size: 40)
                    }
                }
            }
        case .four:
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Cell(slot: s[0], now: now, size: 48)
                    Cell(slot: s[1], now: now, size: 48)
                }
                GridRow {
                    Cell(slot: s[2], now: now, size: 48)
                    Cell(slot: s[3], now: now, size: 48)
                }
            }
        case .radar:
            RadarView(now: now)
        case .hero:
            // One big, a pair split by a rule, two small along the bottom:
            // five numbers, no boxes, so each gets more room.
            GeometryReader { g in
                let h = g.size.height
                VStack(spacing: 0) {
                    Cell(slot: s[0], now: now, size: 84, units: units, boxed: false).frame(height: h * 0.42)
                    HStack(spacing: 0) {
                        Cell(slot: s[1], now: now, size: 46, units: units, boxed: false)
                        Rule().frame(width: 1).padding(.vertical, 6)
                        Cell(slot: s[2], now: now, size: 46, units: units, boxed: false)
                    }
                    .frame(height: h * 0.32)
                    Rule().frame(height: 1)
                    HStack(spacing: 0) {
                        Cell(slot: s[3], now: now, size: 34, units: units, boxed: false)
                        Cell(slot: s[4], now: now, size: 34, units: units, boxed: false)
                    }
                }
            }
        }
    }
}

/// The label small in the corner, the value as big as the cell allows,
/// centered.
private struct Rule: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.18)) }
}

private struct Cell: View {
    let slot: Slot
    let now: RunNow
    /// The largest the value gets; smaller when the cell is.
    let size: CGFloat
    var units = true
    /// In a rounded box (the grid layouts), or bare (hero).
    var boxed = true

    /// RunScreen.hrZoneColors: the heart rate in its zone's color.
    @Environment(\.hrZoneColors) private var zoneColors

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .yellow
            : slot.field.isSpeed ? .green
            : slot.field == .heartRate ? (zoneColors ? f.zone.map(HRZone.color) ?? .red : .red)
            : slot.field.nearby ? f.rider.map(RiderColor.of) ?? .mint
            : slot.field.place ? .cyan : .white
        GeometryReader { g in
            // Without its unit a number has more width: let it grow.
            let fs = max(14, min(units ? size : size * 1.15, (g.size.height - (boxed ? 24 : 16)) * 0.95))
            VStack(spacing: 0) {
                Text(f.label ?? slot.field.short).font(.system(size: 10, weight: .semibold)).foregroundStyle(color.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    if let a = f.arrow {
                        Arrow().fill(color).frame(width: fs * 0.5, height: fs * 0.6).rotationEffect(.degrees(a))
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                    }
                    Text(f.value).font(.system(size: fs, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.25).lineLimit(1)
                    if units, !f.unit.isEmpty {
                        Text(f.unit).font(.system(size: max(10, fs * 0.2))).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                if let note = f.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
            .padding(boxed ? 6 : 3)
        }
        .opacity(f.dim ? 0.45 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(boxed ? 0.08 : 0)))
    }
}

extension RunNow {
    /// Made-up values for the editor's preview: a fast run 42 minutes in.
    static func sample(_ date: Date = Date()) -> RunNow {
        var n = RunNow(now: date, started: date.addingTimeInterval(-(42 * 60 + 17)), heartRate: 148, heartRateAt: date,
                       speed: 7.6, max5: 8.67, best: 9.67, meters: 12_400, windTop: WindAt("Kīhei", avg: 18, dir: 345, age: 120),
                       windEnd: WindAt("Wailea", avg: 14, dir: 5, age: 300),
                       sharing: true, liveSentAt: date.addingTimeInterval(-4), lastFixAt: date, accuracy: 3)
        n.heading = 312
        n.hrZones = [108, 126, 144, 162]  // 148 is zone 4
        n.eta = Eta(name: "Wailea", meters: 3_200, kmh: 19.2, minutes: 10)
        n.nearbyAt = date
        n.onFoilMeters = 10_660  // 86%
        n.paddleUps = 3
        // Off Kanaha: the editor's preview of Land and Beach.
        n.whereabouts = Whereabouts(lat: 20.912, lon: -156.43, land: Land.bundled(), beaches: Beach.all)
        n.nearby = [OutRow(rider: "walter", session: "a", meters: 420, bearing: 340, age: 12),
                    OutRow(rider: "apphia", session: "b", meters: 780, bearing: 250, age: 130),
                    OutRow(rider: "swift-honu", session: "c", meters: 2300, bearing: 300, age: 8)]
        return n
    }
}

extension HRZone {
    static func color(_ zone: Int) -> Color {
        let c = rgb[max(0, min(zone, rgb.count - 1))]
        return Color(red: c.0, green: c.1, blue: c.2)
    }
}

private struct HRZoneColorsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// RunScreen.hrZoneColors, for the run pages' cells.
    var hrZoneColors: Bool {
        get { self[HRZoneColorsKey.self] }
        set { self[HRZoneColorsKey.self] = newValue }
    }
}
