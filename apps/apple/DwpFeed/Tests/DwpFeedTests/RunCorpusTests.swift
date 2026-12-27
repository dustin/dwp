@testable import DwpFeed
import Foundation
import XCTest

#if os(macOS) || os(Linux)
/// testcases/runs/ (dwp #176): real runs, as db/corpus.py processes them on
/// the server. GpxFilter must make filtered/<dwid>.csv.gz of each GPX, and
/// ImportStats must make runs.json's stats of each run's stored trackpoints
/// (points/<dwid>.csv.gz), and its automatic trim; GpxFilter also each GPX
/// filter-cases.json lists (filter-cases/<name>.csv.gz). The same checks as
/// RunCorpusTest.kt. Read from the checkout, as SharedCasesTests does.
final class RunCorpusTests: XCTestCase {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("testcases/runs")

    func file(_ name: String) -> URL? {
        let u = root.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func gunzip(_ u: URL) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["gzip", "-dc", u.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return data
    }

    func csv(_ u: URL) throws -> [[String: String]] {
        let lines = String(decoding: try gunzip(u), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init).filter { !$0.isEmpty }
        let head = lines[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        return lines.dropFirst().map { l in
            Dictionary(uniqueKeysWithValues: zip(head, l.split(separator: ",", omittingEmptySubsequences: false).map(String.init)))
        }
    }

    func json(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: XCTUnwrap(file(name)))) as? [String: Any])
    }

    func runs() throws -> [[String: Any]] { try XCTUnwrap(json("runs.json")["runs"] as? [[String: Any]]) }

    func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// body of each item on every core at once (the corpus is big and each
    /// run is on its own), results in the items' order, nils left out.
    /// Asserting stays on the test's thread: body only computes.
    func parallel<A, T>(_ items: [A], _ body: (A) throws -> T?) throws -> [T] {
        var out = [Result<T?, Error>?](repeating: nil, count: items.count)
        out.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: items.count) { i in
                buf[i] = Result { try body(items[i]) }
            }
        }
        return try out.compactMap { try $0!.get() }
    }

    /// The server's filtered points and GpxFilter's, for checkFilter.
    func filtered(gpx: URL, want wantCsv: URL) throws -> (want: [[String: String]], got: [GpxFilter.Filtered]) {
        (try csv(wantCsv), GpxFilter.filter(try gunzip(gpx)))
    }

    func checkFilter(_ name: String, _ r: (want: [[String: String]], got: [GpxFilter.Filtered])) {
        let (want, got) = r
        XCTAssertEqual(want.count, got.count, "\(name) points")
        for (i, (w, g)) in zip(want, got).enumerated() {
            let at = "\(name) point \(i)"
            XCTAssertEqual(GpxFilter.parseTime(w["time_utc"]!), g.us, at)
            XCTAssertEqual(Double(w["lat_filtered"]!), g.lat, at)
            XCTAssertEqual(Double(w["lon_filtered"]!), g.lon, at)
            XCTAssertEqual(Int(w["hr"]!), g.hr, at)
            // rounded to 3 and 2 places: a last-bit difference in sin or
            // cos can only move the last place
            XCTAssertEqual(Double(w["speed_final_kmh"]!)!, g.speedKmh, accuracy: 0.0011, at)
            XCTAssertEqual(Double(w["distance_cumulative_m"]!)!, g.distanceM, accuracy: 0.011, at)
        }
    }

    func testGpxFilterMakesWhatTheServerMakes() throws {
        typealias Got = (want: [[String: String]], got: [GpxFilter.Filtered])
        let results = try parallel(runs()) { run -> (String, Got)? in
            let dwid = run["dwid"] as! String
            guard let gpx = file("gpx/\(dwid).gpx.gz") else { return nil }
            return (dwid, try filtered(gpx: gpx, want: XCTUnwrap(file("filtered/\(dwid).csv.gz"))))
        }
        for (dwid, r) in results { checkFilter(dwid, r) }
        XCTAssertGreaterThan(results.count, 0, "no run in the corpus has a GPX")
    }

    /// filter-cases.json (dwp #211): GPX files only for the filter.
    func testGpxFilterMakesWhatTheServerMakesOfTheFilterCases() throws {
        let cases = try XCTUnwrap(json("filter-cases.json")["cases"] as? [[String: Any]]).map { $0["name"] as! String }
        XCTAssertFalse(cases.isEmpty, "no filter cases")
        let results = try parallel(cases) { name -> (String, (want: [[String: String]], got: [GpxFilter.Filtered]))? in
            (name, try filtered(gpx: XCTUnwrap(file("filter-cases/\(name).gpx.gz")),
                                want: XCTUnwrap(file("filter-cases/\(name).csv.gz"))))
        }
        for (name, r) in results { checkFilter(name, r) }
    }

    lazy var rules: RunRules = try! RunRules(json: gunzip(file("rules.json.gz")!))

    func points(_ dwid: String) throws -> [ImportStats.Point]? {
        guard let u = file("points/\(dwid).csv.gz") else { return nil }
        return try csv(u).map { r in
            func d(_ k: String) -> Double? { Double(r[k] ?? "") }
            return ImportStats.Point(tsi: d("tsi")!, lat: d("lat"), lon: d("lon"), speed: d("speed"),
                                  hr: Int(r["hr"] ?? ""), distance: d("distance"),
                                  nearLat: d("nearest_land_lat"), nearLon: d("nearest_land_lon"))
        }
    }

    func testRunStatsAreWhatTheServerComputes() throws {
        let b = rules.edges
        let names = rules.beaches.mapValues(\.name)
        let results = try parallel(runs()) { run -> ([String: Any], ImportStats.Stats, ImportStats.Trim?)? in
            let dwid = run["dwid"] as! String
            guard let pts = try points(dwid) else { return nil }
            let trims = run["trims"] as! [[String: Any]]
            let trim = trims.first.map { ImportStats.Trim(start: num($0["start_ts"]), end: num($0["end_ts"])) }
            let dropped = (run["dropped"] as! [[String: Any]]).map { num($0["ts"])! }
            let synth = (run["synth"] as! [[String: Any]]).map {
                ImportStats.Synth(tsi: num($0["tsi"])!, lat: num($0["lat"])!, lon: num($0["lon"])!, distance: num($0["distance"])!)
            }
            let g = ImportStats.stats(pts, trim: trim, dropped: dropped, synth: synth, beaches: b)
            return (run, g, ImportStats.autoTrim(pts))
        }
        for (run, g, t) in results {
            let dwid = run["dwid"] as! String
            let trims = run["trims"] as! [[String: Any]]
            compare(dwid, run, g, names)
            // an automatic trim is what autoTrim makes (one by hand replaces it)
            if let auto = trims.first, (auto["reason"] as? String)?.hasPrefix("auto") == true {
                // the database keeps a trim to the microsecond
                func us(_ v: Double?) -> Double? { v.map { ($0 * 1e6).rounded() / 1e6 } }
                XCTAssertEqual(us(num(auto["start_ts"])), us(t?.start), "\(dwid) auto trim start")
                XCTAssertEqual(us(num(auto["end_ts"])), us(t?.end), "\(dwid) auto trim end")
            }
        }
        XCTAssertGreaterThan(results.count, 0, "no run in the corpus has trackpoints")
    }

    func compare(_ dwid: String, _ run: [String: Any], _ g: ImportStats.Stats, _ names: [String: String]) {
        let got: [String: Double?] = [
            "ts": g.ts, "distance_km": g.distanceKm, "duration_sec": g.durationSec,
            "avg_speed_kmh": g.avgSpeedKmh, "max_speed_kmh": g.maxSpeedKmh, "max_speed_1k": g.maxSpeed1k,
            "max_distance": g.maxDistance, "min_foiling_hr": g.minFoilingHr, "avg_foiling_hr": g.avgFoilingHr,
            "longest_segment_distance": g.longestSegmentDistance,
            "longest_segment_start": g.longestSegmentStart, "longest_segment_end": g.longestSegmentEnd,
            "paddle_up_count": g.paddleUpCount.map(Double.init),
            "distance_to_first_paddle_up": g.distanceToFirstPaddleUp,
            "distance_on_foil": g.distanceOnFoil, "duration_on_foil": g.durationOnFoil,
            "course_start": g.courseStart, "course_end": g.courseEnd,
            "course_sec": g.courseSec, "course_distance": g.courseDistance,
        ]
        for (k, gv) in got where run.keys.contains(k) {
            let w = num(run[k])
            let at = "\(dwid) \(k)"
            if let w, let gv {
                // the same doubles summed in another order differ in the last bits
                XCTAssertEqual(w, gv, accuracy: 1e-6 + abs(w) * 1e-9, at)
            } else {
                XCTAssertEqual(w, gv, at)
            }
        }
        XCTAssertEqual(run["start_beach"] as? String, g.startBeach.flatMap { names[$0] }, "\(dwid) start beach")
        XCTAssertEqual(run["end_beach"] as? String, g.endBeach.flatMap { names[$0] }, "\(dwid) end beach")
    }

    func testLocalRunFromTheGpxIsWhatTheServerComputes() throws {
        let names = rules.beaches.mapValues(\.name)
        let rules = self.rules  // lazy: made once, before the threads
        let results = try parallel(runs()) { run -> ([String: Any], LocalRun.Processed, Double)? in
            let dwid = run["dwid"] as! String
            guard let gpx = file("gpx/\(dwid).gpx.gz") else { return nil }
            // what the phone can know: dropped readings and synthesized ends come from the server
            if !(run["dropped"] as! [Any]).isEmpty || !(run["synth"] as! [Any]).isEmpty { return nil }
            let trims = run["trims"] as! [[String: Any]]
            let hand = trims.first.flatMap { t -> ImportStats.Trim? in
                (t["reason"] as? String)?.hasPrefix("auto") == true ? nil : ImportStats.Trim(start: num(t["start_ts"]), end: num(t["end_ts"]))
            }
            let p = LocalRun.process(try gunzip(gpx), rules: rules, trim: hand)
            return (run, p, LocalRun.summary(id: dwid, p, rules: rules).distanceKm)
        }
        for (run, p, km) in results {
            let dwid = run["dwid"] as! String
            compare(dwid, run, p.stats, names)
            XCTAssertEqual(km, num(run["distance_km"]) ?? 0, accuracy: 1e-9, dwid)
        }
        XCTAssertGreaterThan(results.count, 0, "no run in the corpus has a GPX")
    }

    func testNearestLandIsWhatTheServerFound() throws {
        XCTAssertEqual(rules.version, RunRules.version)
        let land = rules.land
        // Per run: how many points, and the ones that differ (as messages).
        let results = try parallel(runs()) { run -> (Int, [String])? in
            let dwid = run["dwid"] as! String
            var checked = 0
            var wrong: [String] = []
            for p in try points(dwid) ?? [] {
                guard let lat = p.lat, let lon = p.lon else { continue }
                let got = land.nearest(lat, lon)
                if got.lat != p.nearLat || got.lon != p.nearLon {
                    wrong.append("\(dwid) \(p.tsi): got \(got), server \(String(describing: p.nearLat)), \(String(describing: p.nearLon))")
                }
                checked += 1
            }
            return (checked, wrong)
        }
        for w in results.flatMap(\.1) { XCTFail(w) }
        XCTAssertGreaterThan(results.map(\.0).reduce(0, +), 0, "no stored points")
    }
}
#endif
