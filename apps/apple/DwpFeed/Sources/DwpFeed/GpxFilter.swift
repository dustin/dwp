import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// db/gpxconvert/gpx_filter.py on the phone (dwp #176): a GPX track's
/// positions held through bad fixes, its speeds despiked, its distance
/// summed, as the server's importer makes them. Only what import.sql takes
/// is kept per point: time, filtered position, heart rate, final speed and
/// cumulative distance. testcases/runs/filtered/ is what it must match; the
/// stages and their reasons are documented in gpx_filter.py, and each
/// function here is the one of the same name there (and in GpxFilter.kt).
///
/// Times are microseconds since the epoch, as Python's datetime holds them,
/// so every time difference is the same double the reference computes.
public enum GpxFilter {
    /// gpx_filter.py's defaults (build_arg_parser).
    public struct Rules: Sendable {
        public var speedWindowS = 2.0
        public var outlierRatio = 2.5
        public var outlierMinM = 5.0
        public var hdopMax = 5.0
        public var hampelWindowS = 12.0
        public var hampelZThresh = 4.0
        public var hampelMinAbsKmh = 8.0
        public var hampelMadFloorKmh = 3.0
        public var hampelGapZThresh = 2.5
        public var hampelGapRatio = 1.5
        public var legHampelWindowS = 6.0
        public var legHampelZThresh = 3.0
        public var legHampelMinAbsKmh = 6.0
        public var legHampelMadFloorKmh = 4.0
        public var legHampelExclS = 2.0
        public var maxAccelKmhS = 20.0
        public var accelPeakSwingMult = 2.0
        public var plateauFlankLoS = 3.0
        public var plateauFlankHiS = 10.0
        public var plateauSpikeKmh = 8.0
        public var plateauMatchKmh = 8.0
        public var absoluteMaxSpeedKmh = 65.0
        public var glitchBuffer = 3
        public var glitchContextS = 10.0
        public var spikeLegs = 3
        public var spikeRatio = 1.6
        public var spikeMinAbsKmh = 15.0
        public init() {}
    }

    public struct Point: Sendable {
        public var us: Int64, lat: Double, lon: Double
        public var ele: Double?, hr: Int?, hdop: Double?
        public init(us: Int64, lat: Double, lon: Double, ele: Double? = nil, hr: Int? = nil, hdop: Double? = nil) {
            self.us = us; self.lat = lat; self.lon = lon; self.ele = ele; self.hr = hr; self.hdop = hdop
        }
    }

    /// One filtered point: import.sql's columns (IMPORT_CSV_COLS).
    public struct Filtered: Sendable, Equatable {
        public var us: Int64, lat: Double, lon: Double, hr: Int?, speedKmh: Double, distanceM: Double
        public var tsi: Double { Double(us) / 1e6 }
    }

    public static func filter(_ gpx: Data, rules: Rules = Rules()) -> [Filtered] {
        run(parse(gpx), rules: rules)
    }

    // MARK: GPX

    /// The track's points with a time, sorted by time (stable), as parse_gpx.
    public static func parse(_ data: Data) -> [Point] {
        let parser = XMLParser(data: data)
        let r = Reader()
        parser.delegate = r
        parser.parse()
        // a stable sort, as Python's
        return r.out.enumerated().sorted { ($0.element.us, $0.offset) < ($1.element.us, $1.offset) }.map(\.element)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var out: [Point] = []
        private var depth = 0, ptDepth = -1, extDepth = -1
        private var lat = 0.0, lon = 0.0
        private var us: Int64?, ele: Double?, hr: Int?, hdop: Double?
        private var field: String?
        private var text = ""

        private func local(_ q: String) -> String { q.split(separator: ":").last.map(String.init) ?? q }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            depth += 1
            let n = local(name)
            if n == "trkpt" && ptDepth < 0 {
                ptDepth = depth
                lat = Double(attributes["lat"]?.trimmingCharacters(in: .whitespaces) ?? "") ?? .nan
                lon = Double(attributes["lon"]?.trimmingCharacters(in: .whitespaces) ?? "") ?? .nan
                us = nil; ele = nil; hr = nil; hdop = nil
            } else if ptDepth > 0 {
                if depth == ptDepth + 1 && n == "extensions" { extDepth = depth }
                if depth == ptDepth + 1 && ["ele", "time", "hdop"].contains(n) { field = n }
                else if extDepth > 0 && n == "hr" { field = n }
                else { field = nil }
                text = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if field != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let n = local(name)
            if let f = field, f == n {
                let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty {
                    switch f {
                    case "ele": ele = Double(s)
                    case "time": us = GpxFilter.parseTime(s)
                    case "hdop": hdop = Double(s)
                    default: hr = Int(s)
                    }
                }
                field = nil
            }
            if depth == extDepth { extDepth = -1 }
            if depth == ptDepth {
                if let us, !lat.isNaN, !lon.isNaN { out.append(Point(us: us, lat: lat, lon: lon, ele: ele, hr: hr, hdop: hdop)) }
                ptDepth = -1
            }
            depth -= 1
        }
    }

    /// ISO 8601 (YYYY-MM-DDTHH:MM:SS[.ffffff][Z|±HH:MM]) to microseconds,
    /// as datetime.fromisoformat: fractions past microseconds are dropped,
    /// no offset is taken as UTC.
    public static func parseTime(_ s: String) -> Int64? {
        let c = Array(s.trimmingCharacters(in: .whitespaces).utf8)
        func num(_ a: Int, _ n: Int) -> Int? {
            guard a + n <= c.count else { return nil }
            var v = 0
            for i in a..<(a + n) {
                guard c[i] >= 48 && c[i] <= 57 else { return nil }
                v = v * 10 + Int(c[i] - 48)
            }
            return v
        }
        guard c.count >= 19, let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
              let h = num(11, 2), let mi = num(14, 2), let se = num(17, 2) else { return nil }
        var i = 19
        var frac = 0
        if i < c.count && (c[i] == 46 || c[i] == 44) {  // . or ,
            i += 1
            var digits = 0
            while i < c.count, c[i] >= 48, c[i] <= 57 {
                if digits < 6 { frac = frac * 10 + Int(c[i] - 48); digits += 1 }
                i += 1
            }
            while digits < 6 { frac *= 10; digits += 1 }
        }
        var offset = 0
        if i < c.count {
            if c[i] == 90 || c[i] == 122 { // Z
                offset = 0
            } else if c[i] == 43 || c[i] == 45, let oh = num(i + 1, 2) {
                let om = (i + 3 < c.count && c[i + 3] == 58 ? num(i + 4, 2) : num(i + 3, 2)) ?? 0
                offset = (oh * 3600 + om * 60) * (c[i] == 45 ? -1 : 1)
            }
        }
        // days from civil (Howard Hinnant)
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let secs = Int64(days) * 86400 + Int64(h * 3600 + mi * 60 + se - offset)
        return secs * 1_000_000 + Int64(frac)
    }

    // MARK: geometry

    static let earthRadiusM = 6371000.0
    static let deg = Double.pi / 180.0

    public static func haversineM(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let phi1 = lat1 * deg, phi2 = lat2 * deg
        let s1 = sin((lat2 - lat1) * deg / 2), s2 = sin((lon2 - lon1) * deg / 2)
        let a = s1 * s1 + cos(phi1) * cos(phi2) * s2 * s2
        return 2 * earthRadiusM * asin(a.squareRoot())
    }

    @inline(__always) static func secs(_ a: Int64, _ b: Int64) -> Double { Double(a - b) / 1e6 }

    /// statistics.median
    public static func median<C: Collection>(_ xs: C) -> Double where C.Element == Double {
        let s = xs.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    static func bisectLeft(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if a[m] < x { lo = m + 1 } else { hi = m } }
        return lo
    }

    static func bisectRight(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if x < a[m] { hi = m } else { lo = m + 1 } }
        return lo
    }

    /// round(x, places) as Python does it: the double's exact value times
    /// 10^places, to the nearest integer (half to even), over 10^places.
    /// x * p is rounded once; the FMA gives the exact error, which only
    /// matters when the rounded product sits on a half.
    public static func round(_ x: Double, _ places: Int) -> Double {
        let p = pow(10.0, Double(places))
        let y = x * p
        let e = (-y).addingProduct(x, p)
        var r = y.rounded(.toNearestOrEven)
        let d = y - r
        if d == 0.5 && e > 0 { r += 1 } else if d == -0.5 && e < 0 { r -= 1 }
        return r / p
    }

    // MARK: stage 1+2

    struct Cleaned { var us: [Int64], lat: [Double], lon: [Double], outlier: [Bool] }

    static func cleanPositions(_ points: [Point], _ r: Rules, maxPasses: Int = 3) -> Cleaned {
        let n = points.count
        let rawLat = points.map(\.lat), rawLon = points.map(\.lon)
        let hdopOut = points.map { ($0.hdop ?? -Double.infinity) > r.hdopMax }
        var heldLat = rawLat, heldLon = rawLon
        var combined = [Bool](repeating: false, count: n)
        var prev: [Bool]?
        for _ in 0..<max(1, maxPasses) {
            var geo = [Bool](repeating: false, count: n)
            if n > 2 {
                for i in 1..<(n - 1) {
                    let direct = haversineM(heldLat[i - 1], heldLon[i - 1], heldLat[i + 1], heldLon[i + 1])
                    let via = haversineM(heldLat[i - 1], heldLon[i - 1], rawLat[i], rawLon[i])
                        + haversineM(rawLat[i], rawLon[i], heldLat[i + 1], heldLon[i + 1])
                    if via > r.outlierMinM && (direct == 0 || via > direct * r.outlierRatio) { geo[i] = true }
                }
            }
            combined = (0..<n).map { geo[$0] || hdopOut[$0] }
            var good: (Double, Double)?
            for i in 0..<n {
                if combined[i], let g = good {
                    heldLat[i] = g.0; heldLon[i] = g.1
                } else {
                    heldLat[i] = rawLat[i]; heldLon[i] = rawLon[i]
                    good = (rawLat[i], rawLon[i])
                }
            }
            if combined == prev { break }
            prev = combined
        }
        return Cleaned(us: points.map(\.us), lat: heldLat, lon: heldLon, outlier: combined)
    }

    // MARK: stage 3

    static func instantSpeed(_ c: Cleaned, _ windowS: Double, distrust: [Bool]?, maxReachS: Double? = nil) -> [Double] {
        let n = c.us.count, t = c.us
        let reach = maxReachS ?? windowS * 5
        var speeds = [Double](repeating: 0, count: n)
        var j = 0
        for i in 0..<n {
            while secs(t[i], t[j]) > windowS { j += 1 }
            var k = j
            if let distrust {
                while k < i && distrust[k] { k += 1 }
                if k == i {
                    k = j - 1
                    while k >= 0 && distrust[k] { k -= 1 }
                    if k < 0 || secs(t[i], t[k]) > reach { speeds[i] = 0; continue }
                }
            }
            let dt = secs(t[i], t[k])
            speeds[i] = dt > 0 ? haversineM(c.lat[k], c.lon[k], c.lat[i], c.lon[i]) / dt * 3.6 : 0
        }
        return speeds
    }

    static func legSpeed(_ c: Cleaned) -> [Double] {
        let n = c.us.count
        var speeds = [Double](repeating: 0, count: n)
        if n > 1 {
            for i in 1..<n {
                let dt = secs(c.us[i], c.us[i - 1])
                if dt > 0 { speeds[i] = haversineM(c.lat[i - 1], c.lon[i - 1], c.lat[i], c.lon[i]) / dt * 3.6 }
            }
        }
        return speeds
    }

    // MARK: stage 4a/4b

    static func hampel(_ us: [Int64], _ speeds: [Double], windowS: Double, zThresh: Double, minAbsKmh: Double,
                       madFloorKmh: Double, gapZThresh: Double? = nil, gapRatio: Double = 1.5,
                       force: [Bool]? = nil, exclS: Double = 0) -> ([Double], [Bool]) {
        let n = speeds.count
        let epochs = us.map { Double($0) / 1e6 }
        var out = speeds
        var flagged = [Bool](repeating: false, count: n)
        let medianDt = n > 1 ? median((1..<n).map { epochs[$0] - epochs[$0 - 1] }) : 1.0
        for i in 0..<n {
            let lo = bisectLeft(epochs, epochs[i] - windowS)
            let hi = bisectRight(epochs, epochs[i] + windowS)
            var local: [Double]
            if exclS > 0 {
                let elo = bisectLeft(epochs, epochs[i] - exclS)
                let ehi = bisectRight(epochs, epochs[i] + exclS)
                local = (elo > lo ? Array(speeds[lo..<elo]) : []) + (hi > ehi ? Array(speeds[ehi..<hi]) : [])
            } else {
                local = Array(speeds[lo..<hi])
            }
            if local.count < 3 { continue }
            let med = median(local)
            let mad = median(local.map { abs($0 - med) })
            let madFloored = max(mad, madFloorKmh / 1.4826)
            let z = abs(speeds[i] - med) / (1.4826 * madFloored)
            var thresh = zThresh
            if let g = gapZThresh, i > 0, medianDt > 0, epochs[i] - epochs[i - 1] > medianDt * gapRatio {
                thresh = min(thresh, g)
            }
            if (force?[i] ?? false) || (z > thresh && abs(speeds[i] - med) > minAbsKmh) {
                out[i] = med
                flagged[i] = true
            }
        }
        return (out, flagged)
    }

    // MARK: stage 5

    static func accelDespike(_ us: [Int64], _ speeds: [Double], maxAccel: Double, maxDtS: Double = 3,
                             peakSwingMult: Double = 2) -> [Double] {
        let n = speeds.count
        var out = speeds
        guard n > 2 else { return out }
        for i in 1..<(n - 1) {
            let dtIn = secs(us[i], us[i - 1]), dtOut = secs(us[i + 1], us[i])
            if dtIn <= 0 || dtOut <= 0 || dtIn > maxDtS || dtOut > maxDtS { continue }
            let aIn = (speeds[i] - speeds[i - 1]) / dtIn
            let aOut = (speeds[i + 1] - speeds[i]) / dtOut
            var triggered = false
            if aIn > 0 && aOut < 0 {
                triggered = (abs(aIn) > maxAccel || abs(aOut) > maxAccel) && aIn - aOut > peakSwingMult * maxAccel
            } else if aIn < 0 && aOut > 0 {
                triggered = abs(aIn) > maxAccel && abs(aOut) > maxAccel
            }
            if triggered {
                let frac = dtIn / (dtIn + dtOut)
                out[i] = speeds[i - 1] + (speeds[i + 1] - speeds[i - 1]) * frac
            }
        }
        return out
    }

    // MARK: stage 6

    static func plateauDespike(_ us: [Int64], _ speeds: [Double], flankLoS: Double, flankHiS: Double,
                               spikeKmh: Double, matchKmh: Double) -> ([Double], [Double?], [Double?]) {
        let n = speeds.count
        let epochs = us.map { Double($0) / 1e6 }
        var out = speeds
        var pres = [Double?](repeating: nil, count: n), posts = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let preLo = bisectLeft(epochs, epochs[i] - flankHiS), preHi = bisectRight(epochs, epochs[i] - flankLoS)
            let postLo = bisectLeft(epochs, epochs[i] + flankLoS), postHi = bisectRight(epochs, epochs[i] + flankHiS)
            if preHi <= preLo || postHi <= postLo { continue }
            let pre = median(speeds[preLo..<preHi]), post = median(speeds[postLo..<postHi])
            pres[i] = pre; posts[i] = post
            if abs(pre - post) < matchKmh && abs(speeds[i] - pre) > spikeKmh && abs(speeds[i] - post) > spikeKmh {
                out[i] = (pre + post) / 2
            }
        }
        return (out, pres, posts)
    }

    // MARK: stage 7, 7b

    static func sanityCeiling(_ speeds: [Double], _ pre: [Double?], _ post: [Double?], _ ceiling: Double) -> [Double] {
        var out = speeds
        for i in speeds.indices where speeds[i] > ceiling {
            switch (pre[i], post[i]) {
            case let (a?, b?): out[i] = (a + b) / 2
            case let (a?, nil): out[i] = a
            case let (nil, b?): out[i] = b
            default: out[i] = ceiling
            }
        }
        return out
    }

    static func legSpikes(_ speeds: [Double], legs: Int, ratio: Double, minAbsKmh: Double) -> [Bool] {
        let n = speeds.count
        var out = [Bool](repeating: false, count: n)
        guard n > 2 * legs else { return out }
        for i in legs..<(n - legs) {
            let ref = max(median(speeds[(i - legs)..<i]), median(speeds[(i + 1)..<(i + 1 + legs)]))
            out[i] = speeds[i] > ratio * ref && speeds[i] - ref >= minAbsKmh
        }
        return out
    }

    static func glitchClamp(_ us: [Int64], _ speeds: [Double], _ flagged: [Bool], buffer: Int, contextS: Double) -> [Double] {
        let n = speeds.count
        var near = [Bool](repeating: false, count: n)
        for i in 0..<n where flagged[i] {
            for k in max(0, i - buffer)..<min(n, i + buffer + 1) { near[k] = true }
        }
        var out = speeds
        for i in 0..<n where near[i] {
            var lo = i, hi = i
            while lo > 0 && secs(us[i], us[lo - 1]) <= contextS { lo -= 1 }
            while hi < n - 1 && secs(us[hi + 1], us[i]) <= contextS { hi += 1 }
            var cap: Double?
            for k in lo...hi where !near[k] { if cap == nil || speeds[k] > cap! { cap = speeds[k] } }
            if let cap, speeds[i] > cap { out[i] = cap }
        }
        return out
    }

    static func cumulativeDistance(_ c: Cleaned) -> [Double] {
        let n = c.us.count
        var dist = [Double](repeating: 0, count: n)
        var running = 0.0
        if n > 1 {
            for i in 1..<n {
                running += haversineM(c.lat[i - 1], c.lon[i - 1], c.lat[i], c.lon[i])
                dist[i] = running
            }
        }
        return dist
    }

    // MARK: pipeline

    /// run_pipeline, the columns import.sql takes, rounded as the CSV is.
    public static func run(_ points: [Point], rules r: Rules = Rules()) -> [Filtered] {
        if points.isEmpty { return [] }
        let c = cleanPositions(points, r)
        let us = c.us
        let leg = legSpeed(c)
        let (_, legFlag) = hampel(us, leg, windowS: r.legHampelWindowS, zThresh: r.legHampelZThresh,
                                  minAbsKmh: r.legHampelMinAbsKmh, madFloorKmh: r.legHampelMadFloorKmh,
                                  exclS: r.legHampelExclS)
        let distrust = us.indices.map { c.outlier[$0] || legFlag[$0] }
        let speed2s = instantSpeed(c, r.speedWindowS, distrust: distrust)
        let (sHampel, hampelFlag) = hampel(us, speed2s, windowS: r.hampelWindowS, zThresh: r.hampelZThresh,
                                           minAbsKmh: r.hampelMinAbsKmh, madFloorKmh: r.hampelMadFloorKmh,
                                           gapZThresh: r.hampelGapZThresh, gapRatio: r.hampelGapRatio, force: legFlag)
        let sAccel = accelDespike(us, sHampel, maxAccel: r.maxAccelKmhS, peakSwingMult: r.accelPeakSwingMult)
        let (sPlateau, pre, post) = plateauDespike(us, sAccel, flankLoS: r.plateauFlankLoS, flankHiS: r.plateauFlankHiS,
                                                   spikeKmh: r.plateauSpikeKmh, matchKmh: r.plateauMatchKmh)
        let sSane = sanityCeiling(sPlateau, pre, post, r.absoluteMaxSpeedKmh)
        let spike = legSpikes(leg, legs: r.spikeLegs, ratio: r.spikeRatio, minAbsKmh: r.spikeMinAbsKmh)
        let glitch = us.indices.map { c.outlier[$0] || legFlag[$0] || hampelFlag[$0] || spike[$0] }
        let final = glitchClamp(us, sSane, glitch, buffer: r.glitchBuffer, contextS: r.glitchContextS)
        let dist = cumulativeDistance(c)
        return us.indices.map {
            Filtered(us: us[$0], lat: c.lat[$0], lon: c.lon[$0], hr: points[$0].hr,
                     speedKmh: round(final[$0], 3), distanceM: round(dist[$0], 2))
        }
    }
}
