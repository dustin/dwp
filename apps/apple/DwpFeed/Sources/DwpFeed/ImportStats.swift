import Foundation

/// db/run-stats.sql (and auto-trim.sql) on the phone (dwp #176): a run's
/// stats from its trackpoints, as the server computes them into dwlist.
/// testcases/runs/runs.json is what it must match (RunCorpusTests), for
/// every run in the corpus. Each block here is the SQL statement of the
/// same name there (and ImportStats.kt); the reasons for each rule are
/// documented in the SQL.
///
/// Times are whole microseconds where the SQL uses timestamps (ts) and
/// epoch seconds where it uses tsi, so each comparison and difference is
/// the one the database makes.
/// Not to be confused with RunStats (Recording.swift), the live numbers while recording.
public enum ImportStats {
    /// A dws row: what gpx_filter makes of a fix, with its nearest land.
    public struct Point: Sendable {
        public var tsi: Double, lat: Double?, lon: Double?, speed: Double?, hr: Int?, distance: Double?
        public var nearLat: Double?, nearLon: Double?
        public init(tsi: Double, lat: Double?, lon: Double?, speed: Double?, hr: Int?, distance: Double?,
                    nearLat: Double? = nil, nearLon: Double? = nil) {
            self.tsi = tsi; self.lat = lat; self.lon = lon; self.speed = speed; self.hr = hr
            self.distance = distance; self.nearLat = nearLat; self.nearLon = nearLon
        }
        var us: Int64 { ImportStats.micros(tsi) }
    }

    /// run_trims: either end may be open (nil).
    public struct Trim: Sendable, Equatable {
        public var start: Double?, end: Double?
        public init(start: Double?, end: Double?) { self.start = start; self.end = end }
    }

    /// synth_points: a made-up end of a run, no speed or heart rate.
    public struct Synth: Sendable {
        public var tsi: Double, lat: Double, lon: Double, distance: Double
        public init(tsi: Double, lat: Double, lon: Double, distance: Double) {
            self.tsi = tsi; self.lat = lat; self.lon = lon; self.distance = distance
        }
    }

    /// beach_edges (dwp_publish.beach_edges_sql): x is lat, y is lon.
    public struct BeachEdge: Sendable {
        public var beach: String, part: Int, poly: Bool, ax: Double, ay: Double, bx: Double, by: Double
        public init(beach: String, part: Int, poly: Bool, ax: Double, ay: Double, bx: Double, by: Double) {
            self.beach = beach; self.part = part; self.poly = poly
            self.ax = ax; self.ay = ay; self.bx = bx; self.by = by
        }
    }

    /// course_edges: a beach's start or finish line, x lat, y lon.
    public struct CourseEdge: Sendable {
        public var beach: String, kind: String, ax: Double, ay: Double, bx: Double, by: Double
        public init(beach: String, kind: String, ax: Double, ay: Double, bx: Double, by: Double) {
            self.beach = beach; self.kind = kind; self.ax = ax; self.ay = ay; self.bx = bx; self.by = by
        }
    }

    public struct Beaches: Sendable {
        public var edges: [BeachEdge], lines: [CourseEdge]
        public init(edges: [BeachEdge], lines: [CourseEdge]) { self.edges = edges; self.lines = lines }
    }

    /// dwlist's computed columns; times are epoch seconds.
    public struct Stats: Sendable, Equatable {
        public var ts: Double?, distanceKm: Double?, durationSec: Double?, avgSpeedKmh: Double?
        public var maxSpeedKmh: Double?, maxSpeed1k: Double?, maxDistance: Double?
        public var minFoilingHr: Double?, avgFoilingHr: Double?
        public var longestSegmentDistance: Double?, longestSegmentStart: Double?, longestSegmentEnd: Double?
        public var paddleUpCount: Int?, distanceToFirstPaddleUp: Double?
        public var distanceOnFoil: Double?, durationOnFoil: Double?
        public var courseStart: Double?, courseEnd: Double?, courseSec: Double?, courseDistance: Double?
        public var startBeach: String?, endBeach: String?
        public init() {}
    }

    /// to_timestamp(): seconds to the nearest microsecond.
    public static func micros(_ s: Double) -> Int64 { Int64((s * 1e6).rounded()) }
    static func secs(_ us: Int64) -> Double { Double(us) / 1e6 }

    // MARK: auto-trim.sql

    /// The trim auto-trim.sql gives a run with none: from its first to its
    /// last point more than 25 m off land, when that leaves out either end
    /// and keeps at least a minute; nil otherwise.
    public static func autoTrim(_ points: [Point]) -> Trim? {
        var t0 = Int64.max, t1 = Int64.min
        var w0: Int64?, w1: Int64?
        var any = false
        for p in points {
            guard let lat = p.lat, let lon = p.lon, let nlat = p.nearLat, let nlon = p.nearLon else { continue }
            any = true
            let us = p.us
            t0 = min(t0, us); t1 = max(t1, us)
            let dLat = lat - nlat
            let dLon = (lon - nlon) * cos(lat * (Double.pi / 180.0))
            if 111195.0 * (dLat * dLat + dLon * dLon).squareRoot() > 25 {
                w0 = min(w0 ?? us, us); w1 = max(w1 ?? us, us)
            }
        }
        guard any, let w0, let w1, w0 > t0 || w1 < t1, secs(w1) - secs(w0) >= 60 else { return nil }
        return Trim(start: w0 > t0 ? secs(w0) : nil, end: w1 < t1 ? secs(w1) : nil)
    }

    // MARK: run_points

    struct RP {
        var us: Int64, tsi: Double, lat: Double?, lon: Double?, speed: Double?, hr: Int?, distance: Double?
        var nearLat: Double?, nearLon: Double?, synthetic: Bool
    }

    /// run_points (schema.sql): dws within the trim, then the synthesized
    /// points, distance counted from the first point.
    static func runPoints(_ points: [Point], _ trim: Trim?, _ synth: [Synth]) -> [RP] {
        let s = trim?.start.map(micros), e = trim?.end.map(micros)
        var kept = points.filter { (s == nil || $0.us >= s!) && (e == nil || $0.us <= e!) }.map {
            RP(us: $0.us, tsi: $0.tsi, lat: $0.lat, lon: $0.lon, speed: $0.speed, hr: $0.hr, distance: $0.distance,
               nearLat: $0.nearLat, nearLon: $0.nearLon, synthetic: false)
        }
        kept += synth.map {
            RP(us: micros($0.tsi), tsi: $0.tsi, lat: $0.lat, lon: $0.lon, speed: nil, hr: nil, distance: $0.distance,
               nearLat: nil, nearLon: nil, synthetic: true)
        }
        let sorted = kept.enumerated().sorted { ($0.element.us, $0.offset) < ($1.element.us, $1.offset) }.map(\.element)
        let first = sorted.first?.distance
        return sorted.map { p in
            var q = p
            q.distance = (p.distance != nil && first != nil) ? p.distance! - first! : nil
            return q
        }
    }

    // MARK: dwp_haversine

    /// run-stats.sql's dwp_haversine: ST_Distance_Sphere's formula.
    public static func haversine(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let la1 = lat1 * Double.pi / 180.0, lo1 = lon1 * Double.pi / 180.0
        let la2 = lat2 * Double.pi / 180.0, lo2 = lon2 * Double.pi / 180.0
        let s1 = sin((la2 - la1) / 2.0), s2 = sin((lo2 - lo1) / 2.0)
        let a = s1 * s1 + cos(la1) * cos(la2) * s2 * s2
        return 6371000.0 * (2.0 * atan2(a.squareRoot(), (1.0 - a).squareRoot()))
    }

    // MARK: the stats

    public static func stats(_ points: [Point], trim: Trim?, dropped: [Double], synth: [Synth],
                             beaches: Beaches) -> Stats {
        let rp = runPoints(points, trim, synth)
        var st = Stats()
        guard !rp.isEmpty else { return st }
        let real = rp.filter { !$0.synthetic }

        // first UPDATE: ts, duration, distance, average speed, max speed
        let ts = rp.map(\.tsi).min()!
        st.ts = ts
        st.durationSec = rp.map(\.tsi).max()! - ts
        st.distanceKm = rp.compactMap(\.distance).max().map { $0 / 1000 }
        let rd = real.compactMap(\.distance), rt = real.map(\.tsi)
        if let dmax = rd.max(), let dmin = rd.min(), let tmax = rt.max(), let tmin = rt.min(), tmax - tmin != 0 {
            st.avgSpeedKmh = 3.6 * (dmax - dmin) / (tmax - tmin)
        }
        // run_top_speed, or none when no reading counts (all dropped, dwp #248)
        st.maxSpeedKmh = topSpeed(rp, Set(dropped.map(micros)))?.value

        st.startBeach = nearestBeach(rp.first!, beaches.edges)
        st.endBeach = rp.count > 1 ? nearestBeach(rp.last!, beaches.edges) : nil
        if let c = course(rp, st.startBeach, st.endBeach, beaches.lines) {
            st.courseStart = secs(micros(c.startT)); st.courseEnd = secs(micros(c.finishT))
            st.courseSec = c.finishT - c.startT; st.courseDistance = c.finishD - c.startD
        }
        if let hr = foilingHr(rp) { st.minFoilingHr = hr.min; st.avgFoilingHr = hr.avg }
        st.maxDistance = rp.compactMap { p -> Double? in
            guard let lat = p.lat, let lon = p.lon, let nl = p.nearLat, let nn = p.nearLon else { return nil }
            return haversine(lat, lon, nl, nn)
        }.max().flatMap { $0 <= 60000 ? $0 : nil }
        st.maxSpeed1k = bestKm(real)
        let isl = islands(real)
        st.longestSegmentDistance = isl.longest?.distance
        st.longestSegmentStart = isl.longest.map { secs($0.startUs) }
        st.longestSegmentEnd = isl.longest.map { secs($0.endUs) }
        st.paddleUpCount = isl.paddleUps
        st.distanceToFirstPaddleUp = isl.firstPaddleUp
        st.distanceOnFoil = isl.foilDistance
        st.durationOnFoil = isl.foilDuration
        return st
    }

    struct Box<T> { var value: T }

    /// run_top_speed (schema.sql): the fastest point no more than 6 km/h
    /// over the fastest other point within 2 s, dropped readings left out.
    /// nil when no point counts: the run has no top speed (dwp #248).
    static func topSpeed(_ rp: [RP], _ dropped: Set<Int64>) -> Box<Double?>? {
        let p = rp.filter { !dropped.contains($0.us) }
        guard !p.isEmpty else { return nil }
        var any = false
        var best: Double?
        var lo = 0, hi = 0
        for i in p.indices {
            while p[lo].us < p[i].us - 2_000_000 { lo += 1 }
            while hi < p.count && p[hi].us <= p[i].us + 2_000_000 { hi += 1 }
            var near: Double?
            for k in lo..<hi where k != i { if let s = p[k].speed { near = max(near ?? s, s) } }
            let s = p[i].speed
            if near == nil || (s != nil && s! <= near! + 6) {
                any = true
                if let s { best = max(best ?? s, s) }
            }
        }
        return any ? Box(value: best) : nil
    }

    /// The nearest beach shape to a point (planar in degrees, 0 inside a
    /// polygon), if within 10 km.
    static func nearestBeach(_ p: RP, _ edges: [BeachEdge]) -> String? {
        guard let lat = p.lat, let lon = p.lon else { return nil }
        struct Near { var d2: Double, px: Double, py: Double }
        struct Part { var crossings = 0; var near: Near? }
        var order: [String] = []
        var parts: [String: [Int: Part]] = [:]
        for b in edges {
            let dx = b.bx - b.ax, dy = b.by - b.ay
            let crosses = b.poly && ((b.ay > lon) != (b.by > lon)) && lat < b.ax + (lon - b.ay) * (b.bx - b.ax) / (b.by - b.ay)
            let den = dx * dx + dy * dy
            let raw = den == 0 ? 0.0 : ((lat - b.ax) * dx + (lon - b.ay) * dy) / den
            let t = max(0.0, min(1.0, raw))
            let px = b.ax + t * dx, py = b.ay + t * dy
            let d2 = (px - lat) * (px - lat) + (py - lon) * (py - lon)
            if parts[b.beach] == nil { order.append(b.beach); parts[b.beach] = [:] }
            var part = parts[b.beach]![b.part] ?? Part()
            if crosses { part.crossings += 1 }
            if part.near == nil || d2 < part.near!.d2 { part.near = Near(d2: d2, px: px, py: py) }
            parts[b.beach]![b.part] = part
        }
        var best: (String, Near)?
        for beach in order {
            let ps = parts[beach]!.sorted { $0.key < $1.key }.map(\.value)
            let c: Near
            if ps.contains(where: { $0.crossings % 2 == 1 }) { c = Near(d2: 0, px: lat, py: lon) }
            else if let n = ps.compactMap(\.near).min(by: { $0.d2 < $1.d2 }) { c = n }
            else { continue }
            if best == nil || c.d2 < best!.1.d2 { best = (beach, c) }
        }
        guard let b = best else { return nil }
        return haversine(lat, lon, b.1.px, b.1.py) <= 10000 ? b.0 : nil
    }

    struct Course { var startT: Double, startD: Double, finishT: Double, finishD: Double }

    /// Course time (#138): the first finish-line crossing at least 1 km of
    /// track after a start-line crossing, from the last such start crossing.
    static func course(_ rp: [RP], _ start: String?, _ end: String?, _ lines: [CourseEdge]) -> Course? {
        guard let start, let end else { return nil }
        let starts = lines.filter { $0.kind == "start" && $0.beach == start }
        let finishes = lines.filter { $0.kind == "finish" && $0.beach == end }
        guard !starts.isEmpty, !finishes.isEmpty else { return nil }
        let steps = rp.filter { !$0.synthetic && $0.lat != nil && $0.lon != nil }
        struct Hit { var start: Bool, t: Double, d: Double? }
        var hits: [Hit] = []
        if steps.count > 1 {
            for i in 1..<steps.count {
                let p = steps[i - 1], q = steps[i]
                let px = p.lat!, py = p.lon!, qx = q.lat!, qy = q.lon!
                for (isStart, es) in [(true, starts), (false, finishes)] {
                    for e in es {
                        guard max(px, qx) >= min(e.ax, e.bx), min(px, qx) <= max(e.ax, e.bx),
                              max(py, qy) >= min(e.ay, e.by), min(py, qy) <= max(e.ay, e.by) else { continue }
                        let rx = qx - px, ry = qy - py
                        let sx = e.bx - e.ax, sy = e.by - e.ay
                        let wx = e.ax - px, wy = e.ay - py
                        let den = rx * sy - ry * sx
                        if den == 0 { continue }
                        let t = (wx * sy - wy * sx) / den
                        let u = (wx * ry - wy * rx) / den
                        if t > 0 && t <= 1 && u >= 0 && u <= 1 {
                            var d: Double?
                            if let d0 = p.distance, let d1 = q.distance { d = d0 + t * (d1 - d0) }
                            hits.append(Hit(start: isStart, t: p.tsi + t * (q.tsi - p.tsi), d: d))
                        }
                    }
                }
            }
        }
        var best: Course?
        for f in hits where !f.start {
            guard let fd = f.d else { continue }
            let s = hits.filter { $0.start && $0.t < f.t && $0.d != nil && fd - $0.d! >= 1000 }.max { $0.t < $1.t }
            guard let s else { continue }
            if best == nil || f.t < best!.finishT { best = Course(startT: s.t, startD: s.d!, finishT: f.t, finishD: fd) }
        }
        return best
    }

    /// run_foiling_hr (schema.sql): heart rate over 15 km/h, without
    /// readings held stale (a stretch followed by one 25 or more higher).
    static func foilingHr(_ rp: [RP]) -> (min: Double, avg: Double)? {
        let h = rp.filter { $0.hr != nil }.sorted {
            ($0.us, $0.hr!, $0.speed ?? .greatestFiniteMagnitude) < ($1.us, $1.hr!, $1.speed ?? .greatestFiniteMagnitude)
        }
        guard !h.isEmpty else { return nil }
        var next = [Int?](repeating: nil, count: h.count)
        var i = 0
        while i < h.count {
            var j = i
            while j + 1 < h.count && h[j + 1].hr == h[i].hr { j += 1 }
            let after = j + 1 < h.count ? h[j + 1].hr : nil
            for k in i...j { next[k] = after }
            i = j + 1
        }
        var n = 0, sum: Int64 = 0, lo = Int.max
        for (k, p) in h.enumerated() {
            guard let s = p.speed, let hr = p.hr else { continue }
            if s > 15 && (next[k] == nil || next[k]! < hr + 25) {
                n += 1; sum += Int64(hr); lo = min(lo, hr)
            }
        }
        return n == 0 ? nil : (Double(lo), Double(sum) / Double(n))
    }

    /// Best km: the fastest span back to the last point at least 1000 m
    /// before each point, with no GPS jump in it (a step over 50 m + 30 m/s
    /// of its time, dwp #246); nil when the run never covers a kilometer.
    static func bestKm(_ real: [RP]) -> Double? {
        let pts = real.filter { $0.distance != nil }
        guard pts.contains(where: { $0.distance! >= 1000 }) else { return nil }
        // jumps[k]: how many jumps came before point k
        var jumps = [0]
        for k in pts.indices.dropFirst() {
            let step: Double = pts[k].distance! - pts[k - 1].distance!
            let most: Double = 50 + 30 * (pts[k].tsi - pts[k - 1].tsi)
            jumps.append(jumps[k - 1] + (step > most ? 1 : 0))
        }
        // each distance once, with its latest time and the jumps before it
        var latest: [Double: (tsi: Double, jumps: Int)] = [:]
        for (k, p) in pts.enumerated() where latest[p.distance!].map({ p.tsi >= $0.tsi }) ?? true {
            latest[p.distance!] = (p.tsi, jumps[k])
        }
        let starts = latest.sorted { $0.key < $1.key }
        let ds = starts.map(\.key)
        var best: Double?
        for (k, e) in pts.enumerated() {
            let target = e.distance! - 1000
            var lo = 0, hi = ds.count
            while lo < hi { let m = (lo + hi) / 2; if ds[m] <= target { lo = m + 1 } else { hi = m } }
            if lo == 0 { continue }
            let (sd, s) = (starts[lo - 1].key, starts[lo - 1].value)
            if e.tsi > s.tsi && jumps[k] == s.jumps {
                let v = 3.6 * (e.distance! - sd) / (e.tsi - s.tsi)
                best = max(best ?? v, v)
            }
        }
        return best
    }

    struct Island { var fast: Bool, startUs: Int64, endUs: Int64, startD: Double?, endD: Double?
                    var distance: Double?, duration: Double, fastSec: Double }

    struct Islands { var longest: Island?, paddleUps: Int?, firstPaddleUp: Double?
                     var foilDistance: Double?, foilDuration: Double? }

    /// Debounced on/off-foil islands (raw_islands, fast_islands_merged) and
    /// what run-stats.sql takes from them.
    static func islands(_ real: [RP]) -> Islands {
        guard !real.isEmpty else { return Islands() }
        struct Raw { var fast: Bool?, startUs: Int64, endUs: Int64, startD: Double?, endD: Double?
                     var sec: Double { ImportStats.secs(endUs - startUs) } }
        func fastOf(_ p: RP) -> Bool? { p.speed.map { $0 > 11 } }
        var raw: [Raw] = []
        var i = 0
        while i < real.count {
            let f = fastOf(real[i])
            var j = i
            while j + 1 < real.count && fastOf(real[j + 1]) == f { j += 1 }
            let ds = (i...j).compactMap { real[$0].distance }
            raw.append(Raw(fast: f, startUs: real[i].us, endUs: real[j].us, startD: ds.min(), endD: ds.max()))
            i = j + 1
        }
        let eff = raw.enumerated().map { k, r in r.fast == true || (r.sec < 15 && k > 0 && k < raw.count - 1) }
        var merged: [Island] = []
        i = 0
        while i < raw.count {
            var j = i
            while j + 1 < raw.count && eff[j + 1] == eff[i] { j += 1 }
            let group = raw[i...j]
            let sd = group.compactMap(\.startD).min(), ed = group.compactMap(\.endD).max()
            let s = group.map(\.startUs).min()!, e = group.map(\.endUs).max()!
            merged.append(Island(fast: eff[i], startUs: s, endUs: e, startD: sd, endD: ed,
                                 distance: (sd != nil && ed != nil) ? ed! - sd! : nil, duration: secs(e - s),
                                 fastSec: group.reduce(0) { $0 + ($1.fast == true ? $1.sec : 0) }))
            i = j + 1
        }
        let fast = merged.filter(\.fast)
        let longest = fast.filter { $0.distance != nil }.max { $0.distance! < $1.distance! }
            ?? (fast.allSatisfy { $0.distance == nil } ? fast.first : nil)
        let ups = fast.filter { $0.fastSec >= 30 }
        let dists = fast.compactMap(\.distance)
        return Islands(longest: longest, paddleUps: ups.isEmpty ? nil : ups.count,
                       firstPaddleUp: ups.min { $0.startUs < $1.startUs }?.startD,
                       foilDistance: dists.isEmpty ? nil : dists.reduce(0, +),
                       foilDuration: fast.isEmpty ? nil : fast.reduce(0) { $0 + $1.duration })
    }
}
