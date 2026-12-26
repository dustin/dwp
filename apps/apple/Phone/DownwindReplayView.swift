import DwpFeed
import SwiftUI

// Where people ride: the spot's trail heat map (the site's trail-heatmap.js),
// then the downwind replay (dwp #110): every hub rider's runs in a region, all
// started at once and played on one clock over the islands, as the site's
// downwind-replay.js. A median run plays in 5, 10 or 20 s; each run is a
// head with a short fading tail; it loops; drag the bar to scrub. Android:
// DownwindReplayScreen in ConditionsPages.kt.

private let replayFiles = SiteFiles(base: ConditionsFiles.root,
                                    cacheDir: SiteFiles.defaultCacheDir?.appendingPathComponent("root", isDirectory: true))

/// Riders' colors as on the live map, by place in the riders list.
private let riderColors = ["#3b82f6", "#e8743b", "#22c55e", "#a855f7", "#eab308", "#ec4899", "#14b8a6", "#f43f5e"]
    .map { Color(hex: $0) }
private let ice = Color(hex: "#9fd8ff")
/// hsl(200 − 190·i/7, 95%, 60%) as the site, in HSB.
private let speedColors = (0..<8).map { i in Color(hue: (200 - 190 * Double(i) / 7) / 360, saturation: 0.776, brightness: 0.98) }

struct DownwindReplayView: View {
    enum Mode: String, CaseIterable { case one = "One color", rider = "Rider", speed = "Speed" }

    let spot: Spot
    @State private var runs: [ReplayRun] = []
    @State private var heat: [HeatCell] = []
    @State private var loading = true
    @State private var land: Land?
    /// Paused until the map is mostly on screen (started), then it plays on its own.
    @State private var playing = false
    @State private var started = false
    /// The part of the screen the scroll view shows, between the bars (global y):
    /// the replay and its controls fit in it.
    @State private var visible: ClosedRange<CGFloat> = 0...600
    @State private var secsPerRun = 10.0
    @State private var mode = Mode.one
    @State private var hidden: Set<String> = []
    /// The clock: simT was anchorT at anchorDate.
    @State private var anchorDate = Date()
    @State private var anchorT = 0.0

    var body: some View { screenBody.screenName("replay:\(spot.rawValue)") }

    @ViewBuilder private var screenBody: some View {
        let median = DownwindReplay.median(runs)
        let longest = runs.map(\.duration).max() ?? 1
        let riders = DownwindReplay.riders(runs)
        let counts = Dictionary(grouping: runs, by: \.rider).mapValues(\.count)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Heat map").font(.headline)
                if heat.isEmpty {
                    Text(loading ? "Loading…" : "No heat map yet.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Text("Every rider's runs: the brighter a spot, the more runs passed through it.")
                        .font(.caption).foregroundStyle(.secondary)
                    heatMap
                        .aspectRatio(aspect, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        // All of it on screen at once.
                        .frame(maxHeight: max(200, visibleHeight - 16))
                        .frame(maxWidth: .infinity)
                }
                Text("Every run at once").font(.headline).padding(.top, 8)
                if runs.isEmpty {
                    Text(loading ? "Loading the runs…" : "No runs to replay yet.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    Text("\(runs.count) runs, all started at once. A median run (\(Int((median / 60).rounded())) min) plays in \(Int(secsPerRun)) s; the longest takes \(String(format: "%.1f", longest / median))× as long.")
                        .font(.caption).foregroundStyle(.secondary)
                    TimelineView(.animation(paused: !playing)) { ctx in
                        let t = simT(ctx.date, median: median, longest: longest)
                        VStack(alignment: .leading, spacing: 8) {
                            map(t, median: median, riders: riders)
                                .aspectRatio(aspect, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                // Room under it for the time bar (about 90 pt), so the two fit on screen together.
                                .frame(maxHeight: max(200, visibleHeight - 90))
                                .frame(maxWidth: .infinity)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
                                    autoStart(f, median: median, longest: longest)
                                }
                            HStack {
                                Text(clock(t)).font(.title3.monospacedDigit().bold())
                                Text("\(out(t)) of \(runs.filter { !hidden.contains($0.rider) }.count) still out")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Spacer()
                                Button { setPlaying(!playing, median: median, longest: longest) } label: {
                                    Image(systemName: playing ? "pause.fill" : "play.fill")
                                }
                                .accessibilityLabel(playing ? "Pause" : "Play")
                            }
                            Slider(value: Binding(get: { t }, set: { v in
                                started = true
                                playing = false
                                anchorT = v
                            }), in: 0...longest)
                        }
                    }
                    Picker("Speed", selection: Binding(get: { secsPerRun }, set: { v in
                        reanchor(median: median, longest: longest)
                        secsPerRun = v
                    })) {
                        ForEach([5.0, 10.0, 20.0], id: \.self) { Text("\(Int($0)) s").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Color", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    FlowChips(riders: riders, counts: counts, hidden: $hidden, color: { riderColor($0, riders) })
                }
            }
            .padding()
        }
        // The scroll view's frame is already between the nav and tab bars.
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { g in
            let f = g.frame(in: .global)
            return f.minY...f.maxY
        } action: { visible = $0 }
        .navigationTitle("Where people ride")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let parse: @Sendable (Data) -> [ReplayRun] = { DownwindReplay.runs(csv: String(decoding: $0, as: UTF8.self)) }
            await cachedThenFresh(replayFiles, DownwindReplay.path(spot), parse) { runs = $0 }
            loading = false
        }
        .task {
            let parse: @Sendable (Data) -> [HeatCell] = { TrailHeatmap.cells(csv: String(decoding: $0, as: UTF8.self)) }
            await cachedThenFresh(replayFiles, TrailHeatmap.path(spot), parse) { heat = $0 }
        }
        .task {
            while land == nil && !Task.isCancelled {
                land = Land.bundled()
                if land == nil { try? await Task.sleep(for: .milliseconds(200)) }
            }
        }
    }

    private var visibleHeight: CGFloat { visible.upperBound - visible.lowerBound }

    // MARK: The clock

    private func rate(_ median: Double) -> Double { median / secsPerRun }

    /// Playback time (s from every run's start); it loops 2.5 s after the longest run ends.
    private func simT(_ date: Date, median: Double, longest: Double) -> Double {
        guard playing else { return anchorT }
        let loop = longest + 2.5 * rate(median)
        return (anchorT + date.timeIntervalSince(anchorDate) * rate(median)).truncatingRemainder(dividingBy: loop)
    }

    private func reanchor(median: Double, longest: Double) {
        anchorT = min(simT(Date(), median: median, longest: longest), longest)
        anchorDate = Date()
    }

    /// Starts the replay from the beginning 2 s after three quarters of the map
    /// comes into view, unless it was played or scrubbed meanwhile.
    private func autoStart(_ f: CGRect, median: Double, longest: Double) {
        guard !started, f.height > 0 else { return }
        let shown = max(0, min(f.maxY, visible.upperBound) - max(f.minY, visible.lowerBound))
        guard shown >= 0.75 * f.height else { return }
        started = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !playing, anchorT == 0 else { return }
            anchorDate = Date()
            playing = true
        }
    }

    private func setPlaying(_ on: Bool, median: Double, longest: Double) {
        started = true
        reanchor(median: median, longest: longest)
        if on && anchorT >= longest { anchorT = 0 }
        playing = on
    }

    private func out(_ t: Double) -> Int {
        runs.filter { !hidden.contains($0.rider) && t < $0.duration }.count
    }

    private func clock(_ s: Double) -> String {
        let m = Int(s / 60)
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    // MARK: The map

    private var aspect: CGFloat {
        let v = DownwindReplay.view(spot)
        return (v.east - v.west) * cos((v.south + v.north) / 2 * .pi / 180) / (v.north - v.south)
    }

    private func riderColor(_ rider: String, _ riders: [String]) -> Color {
        riderColors[(riders.firstIndex(of: rider) ?? 0) % riderColors.count]
    }

    /// The ocean, then the islands in view.
    private func drawBase(_ ctx: GraphicsContext, _ size: CGSize, _ pt: (Double, Double) -> CGPoint) {
        let v = DownwindReplay.view(spot)
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.05, green: 0.11, blue: 0.18)))
        guard let land else { return }
        var p = Path()
        for r in land.rings {
            var lo = 180.0, hi = -180.0, s = 90.0, n = -90.0
            for i in stride(from: 0, to: r.count - 1, by: 2) {
                lo = min(lo, r[i]); hi = max(hi, r[i]); s = min(s, r[i + 1]); n = max(n, r[i + 1])
            }
            guard hi >= v.west, lo <= v.east, n >= v.south, s <= v.north else { continue }
            p.move(to: pt(r[0], r[1]))
            for i in stride(from: 2, to: r.count - 1, by: 2) { p.addLine(to: pt(r[i], r[i + 1])) }
            p.closeSubpath()
        }
        ctx.fill(p, with: .color(Color(white: 0.22)))
    }

    /// The heat map: each cell a square in its level's color, one path per level.
    private var heatMap: some View {
        let v = DownwindReplay.view(spot)
        return Canvas { ctx, size in
            let kx = size.width / (v.east - v.west), ky = size.height / (v.north - v.south)
            func pt(_ lon: Double, _ lat: Double) -> CGPoint { CGPoint(x: (lon - v.west) * kx, y: (v.north - lat) * ky) }
            drawBase(ctx, size, pt)
            // At least a point across, so the thinnest trails still show.
            let w = max(CGFloat(TrailHeatmap.cell) * kx, 1), h = max(CGFloat(TrailHeatmap.cell) * ky, 1)
            var paths = Array(repeating: Path(), count: TrailHeatmap.levels)
            for c in heat where c.lon >= v.west && c.lon <= v.east && c.lat >= v.south && c.lat <= v.north {
                let o = pt(c.lon, c.lat + TrailHeatmap.cell)
                paths[c.level].addRect(CGRect(x: o.x, y: o.y, width: w, height: h))
            }
            for (level, p) in paths.enumerated() {
                let c = TrailHeatmap.rgb(level)
                ctx.fill(p, with: .color(Color(red: c.r, green: c.g, blue: c.b).opacity(TrailHeatmap.alpha(level))))
            }
        }
    }

    private func map(_ t: Double, median: Double, riders: [String]) -> some View {
        let v = DownwindReplay.view(spot)
        let span = 1.5 * rate(median)
        return Canvas { ctx, size in
            let kx = size.width / (v.east - v.west), ky = size.height / (v.north - v.south)
            func pt(_ lon: Double, _ lat: Double) -> CGPoint { CGPoint(x: (lon - v.west) * kx, y: (v.north - lat) * ky) }
            drawBase(ctx, size, pt)
            // One path per color and band, so a frame is a few strokes.
            let bands = 5
            var tails: [Int: [Path]] = [:]
            var heads: [Int: Path] = [:]
            var colors: [Int: Color] = [:]
            var cores = Path()
            for r in runs where !hidden.contains(r.rider) {
                guard let h = r.at(t) else { continue }
                let key: Int, color: Color
                switch mode {
                case .one: key = 0; color = ice
                case .rider: key = 1 + (riders.firstIndex(of: r.rider) ?? 0) % riderColors.count; color = riderColor(r.rider, riders)
                case .speed: let s = DownwindReplay.speedStep(h.v); key = 100 + s; color = speedColors[s]
                }
                colors[key] = color
                var prev = pt(h.lon, h.lat)
                var j = h.i
                var paths = tails[key] ?? Array(repeating: Path(), count: bands)
                for b in 0..<bands {
                    let t0 = t - span * Double(b + 1) / Double(bands)
                    paths[b].move(to: prev)
                    while j >= 0 && r.t[j] > t0 {
                        let q = pt(r.lon[j], r.lat[j])
                        if abs(q.x - prev.x) + abs(q.y - prev.y) >= 3 { paths[b].addLine(to: q); prev = q }
                        j -= 1
                    }
                }
                tails[key] = paths
                let c = pt(h.lon, h.lat)
                heads[key, default: Path()].addEllipse(in: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                cores.addEllipse(in: CGRect(x: c.x - 1.4, y: c.y - 1.4, width: 2.8, height: 2.8))
            }
            for (key, paths) in tails {
                for (b, p) in paths.enumerated() {
                    let a = 0.45 * pow(1 - Double(b) / Double(bands), 2) + 0.04
                    ctx.stroke(p, with: .color(colors[key]!.opacity(a)), lineWidth: 1.6)
                }
            }
            for (key, p) in heads { ctx.fill(p, with: .color(colors[key]!.opacity(0.3))) }
            ctx.fill(cores, with: .color(.white))
        }
    }
}

/// The riders, each a chip with their color and run count; tap to hide or show.
private struct FlowChips: View {
    let riders: [String]
    let counts: [String: Int]
    @Binding var hidden: Set<String>
    let color: (String) -> Color

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(riders, id: \.self) { r in
                    let on = !hidden.contains(r)
                    Button {
                        if on { hidden.insert(r) } else { hidden.remove(r) }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(color(r)).frame(width: 8, height: 8)
                            Text("\(OtherRiders.shared.rider(r)?.name ?? r) \(counts[r] ?? 0)").font(.caption)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color(.secondarySystemBackground).opacity(on ? 1 : 0.4)))
                        .opacity(on ? 1 : 0.5)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
