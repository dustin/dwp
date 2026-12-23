import Foundation

// The downwind replay (dwp #110): every hub rider's runs in a region,
// all started at the same moment and played sped up on one clock, as
// web/lib/components/downwind-replay.js plays publish's
// replay/region=<slug>/data.csv. Mirrors the Android DownwindReplay.kt.

public struct ReplayRun: Sendable, Identifiable {
    public var id: Int
    public var rider: String
    /// Epoch seconds.
    public var start: Double
    /// Seconds from the run's start, and where it was then.
    public var t: [Double]
    public var lon: [Double]
    public var lat: [Double]
    /// m/s to the next point.
    public var v: [Double]

    public var duration: Double { t.last ?? 0 }

    /// Where the run was at t (s from its start) and its speed; nil once it has finished.
    public func at(_ s: Double) -> (lon: Double, lat: Double, v: Double, i: Int)? {
        guard t.count > 1, s < t[t.count - 1] else { return nil }
        if s <= t[0] { return (lon[0], lat[0], v[0], 0) }
        var lo = 0, hi = t.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if t[mid] <= s { lo = mid } else { hi = mid }
        }
        let f = (s - t[lo]) / max(t[lo + 1] - t[lo], 1)
        return (lon[lo] + (lon[lo + 1] - lon[lo]) * f, lat[lo] + (lat[lo + 1] - lat[lo]) * f, v[lo], lo)
    }
}

public enum DownwindReplay {
    /// The spot's view, [[west, south], [east, north]], as trail-heatmap.js HEATMAP_SPOTS.
    public static func view(_ spot: Spot) -> (west: Double, south: Double, east: Double, north: Double) {
        switch spot {
        case .kihei: return (-156.495, 20.64, -156.405, 20.8)
        case .maliko: return (-156.5, 20.88, -156.325, 20.96)
        }
    }

    /// The file under the CDN's root (region_slug in publish).
    public static func path(_ spot: Spot) -> String {
        "replay/region=\(spot == .kihei ? "kihei" : "maui-north-shore")/data.csv"
    }

    /// run, rider, start (first row of a run only), t (s from its start), dx, dy (1e-5 degrees
    /// from the point before; the first point absolute). Runs of one point are left out.
    public static func runs(csv: String) -> [ReplayRun] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [] }
        let col = Columns(head)
        var out: [ReplayRun] = []
        var cur: ReplayRun?
        var x = 0.0, y = 0.0
        func finish() {
            guard var r = cur, r.t.count > 1 else { return }
            r.v = (0..<r.t.count).map { i in
                guard i < r.t.count - 1 else { return 0 }
                let dx = (r.lon[i + 1] - r.lon[i]) * 111320 * cos(r.lat[i] * .pi / 180), dy = (r.lat[i + 1] - r.lat[i]) * 110540
                return (dx * dx + dy * dy).squareRoot() / max(r.t[i + 1] - r.t[i], 1)
            }
            out.append(r)
        }
        for row in rows.dropFirst() {
            guard let id = col.num(row, "run").map({ Int($0) }), let t = col.num(row, "t"),
                  let dx = col.num(row, "dx"), let dy = col.num(row, "dy") else { continue }
            if cur?.id != id {
                finish()
                x = 0
                y = 0
                cur = ReplayRun(id: id, rider: col.text(row, "rider") ?? "", start: col.num(row, "start") ?? 0, t: [], lon: [], lat: [], v: [])
            }
            x += dx
            y += dy
            cur?.t.append(t)
            cur?.lon.append(x / 1e5)
            cur?.lat.append(y / 1e5)
        }
        finish()
        return out
    }

    /// The median run's length (s): it plays in the chosen seconds.
    public static func median(_ runs: [ReplayRun]) -> Double {
        let d = runs.map(\.duration).sorted()
        guard !d.isEmpty else { return 1 }
        return d.count % 2 == 1 ? d[d.count / 2] : (d[d.count / 2 - 1] + d[d.count / 2]) / 2
    }

    /// Speed in 8 steps from 6 kn (0, blue) to 18 kn (7, red), as the site colors it.
    public static func speedStep(_ ms: Double) -> Int {
        Int((7 * max(0, min(1, (ms * 1.944 - 6) / 12))).rounded())
    }

    /// The riders in the file, most runs first.
    public static func riders(_ runs: [ReplayRun]) -> [String] {
        Dictionary(grouping: runs, by: \.rider).sorted { $0.value.count > $1.value.count || ($0.value.count == $1.value.count && $0.key < $1.key) }.map(\.key)
    }
}
