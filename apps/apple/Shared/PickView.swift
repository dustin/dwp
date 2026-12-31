import DwpFeed
import DwpUI
import SwiftUI

/// Today's pick, as the hub's card shows it: the spot, its rideable window,
/// the peak, a strip of the hours left today, and the other spot's window.
/// The watch opens on it; the phone shows it above the spot pages.
struct PickView: View {
    let pick: Pick?
    /// The pick's spot's hours left today, for the strip.
    let hours: [ForecastHour]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("TODAY'S PICK").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let p = pick { Text("as of \(FeedTime.clock(p.stamp))").font(.caption2).foregroundStyle(.secondary) }
            }
            if let p = pick, let label = p.label, let w = p.window {
                Text(label).font(.system(size: 28, weight: .semibold, design: .rounded))
                Text("\(FeedTime.clock(w.from))–\(FeedTime.clock(w.to))").font(.headline)
                if let s = p.surf, !s.isEmpty {
                    Text("⚠ " + s.joined(separator: ", ") + " here too").font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 4) {
                    Text("~\(kn(w.peak)) \(windUnit())\(p.peakDir.map { " \($0)°" } ?? "")")
                    ClassBadge(p.peakClass)
                }
                .font(.footnote)
                if !hours.isEmpty { ClassStrip(hours: hours) }
                ForEach(p.others) { o in OtherLine(option: o) }
            } else if let p = pick {
                Text(p.dark ? "Dark, see you tomorrow" : "Nothing looks rideable today").font(.headline)
                ForEach(p.others) { o in OtherLine(option: o) }
            } else {
                Text("No forecast for today yet").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct OtherLine: View {
    let option: PickOption

    var body: some View {
        line
        if let s = option.surf, !s.isEmpty {
            Text("⚠ \(option.label) has a " + s.joined(separator: ", ")).font(.footnote.weight(.semibold))
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var line: some View {
        if let w = option.window {
            Text("\(option.label) \(FeedTime.clock(w.from))–\(FeedTime.clock(w.to)), ~\(kn(w.peak)) \(windUnit())")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("\(option.label): not rideable").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
