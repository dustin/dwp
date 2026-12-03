import DwpFeed
import SwiftUI

// One run page as the watch draws it. Shared so the phone's screen editor
// can show the same thing with sample values (RunNow.sample).

/// One page: its layout's slots.
struct PageView: View {
    let page: RunPage
    let now: RunNow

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
        }
    }
}

/// The label small in the corner, the value as big as the cell allows,
/// centered.
private struct Cell: View {
    let slot: Slot
    let now: RunNow
    /// The largest the value gets; smaller when the cell is.
    let size: CGFloat

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .yellow
            : slot.field.isSpeed ? .green : slot.field == .heartRate ? .red : .white
        GeometryReader { g in
            let fs = max(14, min(size, (g.size.height - 24) * 0.95))
            VStack(spacing: 0) {
                Text(slot.field.short).font(.system(size: 10, weight: .semibold)).foregroundStyle(color.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(f.value).font(.system(size: fs, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.25).lineLimit(1)
                    if !f.unit.isEmpty {
                        Text(f.unit).font(.system(size: max(10, fs * 0.2))).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .padding(6)
        }
        .opacity(f.dim ? 0.45 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
    }
}

extension RunNow {
    /// Made-up values for the editor's preview: a fast run 42 minutes in.
    static func sample(_ date: Date = Date()) -> RunNow {
        RunNow(now: date, started: date.addingTimeInterval(-(42 * 60 + 17)), heartRate: 148, heartRateAt: date,
               speed: 7.6, max5: 8.67, best: 9.67, meters: 12_400, windAvg: 18, windDir: 75, windAge: 120,
               sharing: true, liveSentAt: date.addingTimeInterval(-4), lastFixAt: date, accuracy: 3)
    }
}
