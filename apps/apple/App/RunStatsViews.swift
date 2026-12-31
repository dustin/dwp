import DwpFeed
import SwiftUI

// A run's numbers on the watch (dwp #244): after Stop, and for each recent
// run on the You page. Worked out from the run's GPX on this watch with the
// same rules the phone uses for a run the server hasn't imported yet
// (LocalRun), but without the beaches and coastline (RunRules.empty): those
// are 2.6 MB, and only name the beaches and say how far from land it went.
// Worked out only while it's on screen, off the main thread.

/// The stats of the run recorded as `upload`, while its GPX is still on
/// this watch (settled runs keep it 7 days).
struct RunStatsCard: View {
    let upload: Upload
    @State private var run: RunSummary?
    @State private var missing = false

    var body: some View {
        Group {
            if let run {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Self.rows(run), id: \.0) { r in
                        HStack {
                            Text(r.0).foregroundStyle(.secondary)
                            Spacer()
                            Text(r.1).monospacedDigit()
                        }
                    }
                }
                .font(.footnote)
            } else if missing {
                Text("Its track is no longer on this watch.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Working out its numbers…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: upload.id) {
            let u = upload
            let url = RunUploads.shared.gpxURL(u.id)
            let s = await Task.detached(priority: .utility) { () -> RunSummary? in
                guard let gpx = try? Data(contentsOf: url) else { return nil }
                return LocalRun.summary(u, LocalRun.process(gpx, rules: .empty), rules: .empty)
            }.value
            guard !Task.isCancelled else { return }
            run = s
            missing = s == nil
        }
    }

    /// Label and value, the foiling ones only when it foiled.
    static func rows(_ r: RunSummary) -> [(String, String)] {
        var out: [(String, String)] = [("Time", RunStatsText.duration(r.durationSec)),
                                       ("Distance", String(format: "%.2f km", r.distanceKm))]
        if let m = r.distanceOnFoil, m > 0 {
            out.append(("On foil", String(format: "%.2f km", m / 1000)))
            if let s = r.durationOnFoil, s > 0 {
                let kmh = m / s * 3.6
                out.append(("Foiling avg", String(format: "%.1f km/h", kmh)))
                out.append(("Foiling pace", RunStatsText.pace(kmh: kmh) + " /km"))
            }
        }
        if let b = r.bestKmKmh { out.append(("Best km", RunStatsText.pace(kmh: b))) }
        if let x = r.maxSpeedKmh { out.append(("Max", String(format: "%.1f km/h", x))) }
        if let n = r.paddleUps, r.distanceOnFoil ?? 0 > 0 { out.append(("Paddle ups", "\(n)")) }
        if let s = r.longestSegment { out.append(("Longest up", String(format: "%.2f km", s / 1000))) }
        if let hr = r.avgFoilingHr { out.append(("Foiling HR", "\(Int(hr.rounded()))")) }
        if let hr = r.minFoilingHr { out.append(("Min foiling HR", "\(Int(hr.rounded()))")) }
        return out
    }
}

/// One recent run, from the You page's list.
struct RecentRunView: View {
    @EnvironmentObject var uploads: RunUploads
    let upload: Upload

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(upload.fileName.replacingOccurrences(of: ".gpx", with: "")).font(.headline)
                RunStatsCard(upload: upload)
                Text(RecentRuns.state(uploads.log[upload.id] ?? upload, uploads)).font(.footnote)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// Durations and paces as the phone's run pages say them (RunText): 54:47 or
/// 1:02:05, m:ss per km.
enum RunStatsText {
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func pace(kmh: Double?) -> String {
        guard let kmh, kmh > 0, (60 / kmh).isFinite else { return "—" }
        let s = Int((3600 / kmh).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
