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
            Cell(slot: s[0], now: now, size: 64)
        case .two:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 40)
                Cell(slot: s[1], now: now, size: 40)
            }
        case .three:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 48).layoutPriority(1)
                HStack(spacing: 4) {
                    Cell(slot: s[1], now: now, size: 24)
                    Cell(slot: s[2], now: now, size: 24)
                }
            }
        case .four:
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Cell(slot: s[0], now: now, size: 28)
                    Cell(slot: s[1], now: now, size: 28)
                }
                GridRow {
                    Cell(slot: s[2], now: now, size: 28)
                    Cell(slot: s[3], now: now, size: 28)
                }
            }
        }
    }
}

private struct Cell: View {
    let slot: Slot
    let now: RunNow
    let size: CGFloat

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .yellow
            : slot.field.isSpeed ? .green : slot.field == .heartRate ? .red : .white
        VStack(alignment: .leading, spacing: 0) {
            Text(slot.field.short).font(.system(size: 10, weight: .semibold)).foregroundStyle(color.opacity(0.8))
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(f.value).font(.system(size: size, weight: .bold).monospacedDigit())
                    .minimumScaleFactor(0.5).lineLimit(1)
                Text(f.unit).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .foregroundStyle(color)
        }
        .opacity(f.dim ? 0.45 : 1)
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
