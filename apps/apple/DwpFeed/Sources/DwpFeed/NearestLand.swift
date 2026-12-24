import Foundation

/// db/nearest_land.py on the phone (dwp #176): each trackpoint's nearest
/// point on land, for the automatic trim and the furthest from land. The
/// coastline is runs/run-rules.json's (RunRules.coast), which is what the
/// server finds it on; the grid search is nearest_land.py's Coast, step for
/// step (and NearestLand.kt's), so the answers are the server's
/// (RunCorpusTests checks them against the corpus's stored points).
public final class NearestLand: @unchecked Sendable {
    static let cellSize = 0.01
    static let maxRings = 150
    static let farCell = 0.1
    static let block = maxRings + 1
    static let mPerDegMin = 6371000.0 * Double.pi / 180.0 * 0.86

    /// Python's float // (floatobject.c float_floor_div).
    static func floorDiv(_ vx: Double, _ wx: Double) -> Double {
        var mod = vx.truncatingRemainder(dividingBy: wx)
        var div = (vx - mod) / wx
        if mod != 0 && ((wx < 0) != (mod < 0)) { mod += wx; div -= 1 }
        if div != 0 {
            var f = div.rounded(.down)
            if div - f > 0.5 { f += 1 }
            return f
        }
        return Double(sign: (vx / wx).sign, exponent: 0, significand: 0)
    }

    static func cell(_ v: Double) -> Int { Int(floorDiv(v, cellSize)) }
    static func ifloor(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    /// nearest_land.haversine: ST_Distance_Sphere's formula.
    static func haversine(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let la1 = lat1 * Double.pi / 180.0, lo1 = lon1 * Double.pi / 180.0
        let la2 = lat2 * Double.pi / 180.0, lo2 = lon2 * Double.pi / 180.0
        let s1 = sin((la2 - la1) / 2.0), s2 = sin((lo2 - lo1) / 2.0)
        let a = s1 * s1 + cos(la1) * cos(la2) * s2 * s2
        return 6371000.0 * (2.0 * atan2(a.squareRoot(), (1.0 - a).squareRoot()))
    }

    struct Key: Hashable { var i: Int, j: Int }

    let n: Int
    var isl: [Int] = [], ax: [Double] = [], ay: [Double] = [], bx: [Double] = [], by: [Double] = []
    var grid: [Key: [Int]] = [:]
    var rows: [Int: [Int]] = [:]
    var blocks = Set<Key>()
    private var far: [Key: (Double, Double)] = [:]
    private let lock = NSLock()

    /// islands: per island, its rings as flat [lat, lon, lat, lon, ...].
    public init(_ islands: [[[Double]]]) {
        n = islands.count
        for (k, rings) in islands.enumerated() {
            for ring in rings {
                let m = ring.count / 2
                for p in 0..<m {
                    let q = (p + 1) % m
                    isl.append(k)
                    ax.append(ring[2 * p]); ay.append(ring[2 * p + 1])
                    bx.append(ring[2 * q]); by.append(ring[2 * q + 1])
                }
            }
        }
        for k in isl.indices {
            let ci = (Self.cell(ax[k]), Self.cell(bx[k])), cj = (Self.cell(ay[k]), Self.cell(by[k]))
            for j in min(cj.0, cj.1)...max(cj.0, cj.1) {
                rows[j, default: []].append(k)
                for i in min(ci.0, ci.1)...max(ci.0, ci.1) { grid[Key(i: i, j: j), default: []].append(k) }
            }
        }
        for g in grid.keys { blocks.insert(Key(i: Self.ifloor(g.i, Self.block), j: Self.ifloor(g.j, Self.block))) }
    }

    struct C { var d2: Double, px: Double, py: Double }

    func closest(_ x: Double, _ y: Double, _ k: Int) -> C {
        let dx = bx[k] - ax[k], dy = by[k] - ay[k]
        let l = dx * dx + dy * dy
        var t = l == 0 ? 0.0 : ((x - ax[k]) * dx + (y - ay[k]) * dy) / l
        t = t < 0 ? 0 : (t > 1 ? 1 : t)
        let px = ax[k] + t * dx, py = ay[k] + t * dy
        return C(d2: (px - x) * (px - x) + (py - y) * (py - y), px: px, py: py)
    }

    func crosses(_ x: Double, _ y: Double, _ k: Int) -> Bool {
        (ay[k] > y) != (by[k] > y) && x < ax[k] + (y - ay[k]) * (bx[k] - ax[k]) / (by[k] - ay[k])
    }

    public func inside(_ x: Double, _ y: Double) -> Bool {
        var c = [Int](repeating: 0, count: n)
        for k in rows[Self.cell(y)] ?? [] where crosses(x, y, k) { c[isl[k]] += 1 }
        return c.contains { $0 % 2 == 1 }
    }

    /// (lat, lon) of the nearest land, the point itself on land.
    public func nearest(_ lat: Double, _ lon: Double) -> (lat: Double, lon: Double) {
        let x = lat, y = lon
        if inside(x, y) { return (lat, lon) }
        let ci = Self.cell(x), cj = Self.cell(y)
        let bi = Self.ifloor(ci, Self.block), bj = Self.ifloor(cj, Self.block)
        var near = false
        for di in -1...1 { for dj in -1...1 where blocks.contains(Key(i: bi + di, j: bj + dj)) { near = true } }
        if !near {
            let fk = Key(i: Int((x / Self.farCell).rounded(.toNearestOrEven)), j: Int((y / Self.farCell).rounded(.toNearestOrEven)))
            lock.lock(); defer { lock.unlock() }
            if let f = far[fk] { return f }
            var b: [Int: C] = [:]
            let f = scan(x, y, &b)
            far[fk] = f
            return f
        }
        var best: [Int: C] = [:]
        var seen = Set<Int>()
        var win: (Double, Double, Double)?
        for r in 0...(Self.maxRings + 1) {
            if let w = win, w.0 < Double(r - 1) * Self.cellSize * Self.mPerDegMin { return (w.1, w.2) }
            if r > Self.maxRings { break }
            for i in (ci - r)...(ci + r) {
                let js: [Int] = (i == ci - r || i == ci + r) ? Array((cj - r)...(cj + r)) : [cj - r, cj + r]
                for j in js {
                    for k in grid[Key(i: i, j: j)] ?? [] {
                        if !seen.insert(k).inserted { continue }
                        let c = closest(x, y, k)
                        if let b = best[isl[k]], !(c.d2 < b.d2) { continue }
                        best[isl[k]] = c
                    }
                }
            }
            if !best.isEmpty { win = pick(x, y, best) }
        }
        return scan(x, y, &best)
    }

    /// min((haversine, px, py)) over the islands' planar nearest points.
    func pick(_ x: Double, _ y: Double, _ best: [Int: C]) -> (Double, Double, Double) {
        var w: (Double, Double, Double)?
        for c in best.values {
            let t = (Self.haversine(x, y, c.px, c.py), c.px, c.py)
            if w == nil || t < w! { w = t }
        }
        return w!
    }

    func scan(_ x: Double, _ y: Double, _ best: inout [Int: C]) -> (lat: Double, lon: Double) {
        for k in isl.indices {
            let c = closest(x, y, k)
            if let b = best[isl[k]], !(c.d2 < b.d2) { continue }
            best[isl[k]] = c
        }
        let w = pick(x, y, best)
        return (w.1, w.2)
    }
}
