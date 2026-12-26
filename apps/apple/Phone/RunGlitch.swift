import DwpFeed
import SwiftUI

// A run's top speed as a GPS glitch from the phone (dwp #130), as the
// site's Edit ▸ Top speed does (#112): drop the reading the top speed is,
// so the next fastest counts, or put every dropped reading back. The bot
// does it and republishes; the run page sees it when run.json changes.
// Queued (dwp #175): it goes when there is signal.

/// Tapping Max on the run page.
struct GlitchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunSummary
    /// The run's own readings (not synthesized).
    let recorded: [TrackPoint]
    /// [epoch seconds, km/h] already left out.
    let dropped: [[Double]]
    var onSent: () -> Void = {}
    @State private var sending: RunGlitchAPI.Action?
    @State private var result: String?

    var body: some View { screenBody.screenName("glitch") }

    @ViewBuilder private var screenBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let r = Self.topReading(recorded, top: run.maxSpeedKmh), let speed = r.speed {
                Text("Top speed \(RunText.speed(speed))").font(.title3.bold())
                Text("At \(RunText.clockSeconds(Date(timeIntervalSince1970: r.t))). If that's a GPS glitch, drop it and the next fastest reading counts.")
                    .font(.subheadline).foregroundStyle(.secondary)
                action(.drop(at: Int(r.t.rounded())), "Drop the \(RunText.speed(speed)) reading")
            } else {
                Text("Top speed").font(.title3.bold())
                Text("This run has no speeds to fix.").font(.subheadline).foregroundStyle(.secondary)
            }
            if !dropped.isEmpty {
                Text("Already dropped: " + dropped.compactMap { d in
                    d.count >= 2 ? "\(RunText.speed(d[1])) at \(RunText.clockSeconds(Date(timeIntervalSince1970: d[0])))" : nil
                }.joined(separator: ", "))
                    .font(.subheadline).foregroundStyle(.secondary)
                action(.restore, dropped.count == 1 ? "Put it back" : "Put them back")
            }
            Text(result ?? "Takes a minute or two to show.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The reading the top speed is, as the site finds it (callouts.js):
    /// the fastest at or under the run's max, so a reading already left
    /// out isn't offered again.
    static func topReading(_ points: [TrackPoint], top: Double?) -> TrackPoint? {
        guard let top else { return nil }
        return points.filter { ($0.speed ?? .infinity) <= top + 1e-6 }.max { ($0.speed ?? 0) < ($1.speed ?? 0) }
    }

    private func action(_ a: RunGlitchAPI.Action, _ title: String) -> some View {
        Button {
            sending = a
            RunGlitchAPI.send(run: run.id, a, dropped: dropped)
            sending = nil
            onSent()
            dismiss()
        } label: {
            HStack {
                Spacer()
                if sending == a { ProgressView() } else { Text(title).bold() }
                Spacer()
            }
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .disabled(sending != nil)
    }
}

/// Drop a reading, or put the dropped ones back: queued edits, one per
/// reading (dwp #175), so a late drop from another device can't undo a
/// put-back.
enum RunGlitchAPI {
    enum Action: Equatable {
        case drop(at: Int)
        case restore
    }

    /// dropped: [epoch seconds, km/h] already left out, as run.json has them.
    @MainActor static func send(run: String, _ action: Action, dropped: [[Double]]) {
        switch action {
        case .drop(let at):
            EditQueue.shared.add([.glitch(run: run, at: Double(at), dropped: true)])
        case .restore:
            EditQueue.shared.add(dropped.compactMap { $0.first.map { Edit.glitch(run: run, at: $0, dropped: false) } })
        }
    }
}
