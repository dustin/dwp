import XCTest
@testable import DwpFeed

/// The phone's own runs in the runs list (dwp #176): LocalRun.merged. Mirrors LocalRunTest.kt.
final class LocalRunTests: XCTestCase {
    private func run(_ id: String, _ start: Double, local: Bool = false) -> RunSummary {
        RunSummary(id: id, start: Date(timeIntervalSince1970: start), durationSec: 60, distanceKm: 1,
                   startBeach: RunSummary.unknownBeach, endBeach: RunSummary.unknownBeach,
                   region: RunSummary.unknownRegion, downwind: true, hasTrack: true, local: local ? true : nil)
    }

    private func upload(_ id: String, _ state: UploadState = .queued, run: String? = nil, url: String? = nil,
                        trial: Bool? = nil) -> Upload {
        var u = Upload(id: id, fileName: "\(id).gpx", foil: GearName.unspecified, board: nil, summary: nil)
        u.state = state
        if run != nil || url != nil {
            var r = UploadReport(url: url)
            r.run = run
            u.report = r
        }
        u.trial = trial
        return u
    }

    private func log(_ us: [Upload]) -> UploadLog {
        var l = UploadLog()
        l.uploads = us
        return l
    }

    func testARunOnThePhoneIsListedUntilTheServerHasIt() {
        let server = [run("a", 100), run("b", 300)]
        let computed = ["u1": run("u1", 200, local: true), "u2": run("u2", 400, local: true)]
        let l = log([upload("u1"), upload("u2", .done, url: "https://dustin.downwind.pro/run.html?id=B")])
        XCTAssertEqual(LocalRun.merged(l, server: server, computed: computed).map(\.id), ["b", "u1", "a"])
    }

    func testImportedButNotInRunsCsvYetStaysListed() {
        let got = LocalRun.merged(log([upload("u1", .done, run: "c")]), server: [run("a", 1)],
                                  computed: ["u1": run("u1", 200, local: true)])
        XCTAssertEqual(got.map(\.id), ["u1", "a"])
    }

    func testAnImportedCopyAMergeReplacedIsNot() {
        // u1 imported as c; u2 (the watch's copy) merged with it as d, which replaced c (#196)
        let l = log([upload("u1", .done, run: "c"), upload("u2", .done, run: "d")])
        let computed = ["u1": run("u1", 110, local: true), "u2": run("u2", 100, local: true)]
        XCTAssertEqual(LocalRun.merged(l, server: [run("d", 100)], computed: computed).map(\.id), ["d"])
    }

    func testANotYetImportedCopyStaysListed() {
        let got = LocalRun.merged(log([upload("u1")]), server: [run("a", 100)], computed: ["u1": run("u1", 110, local: true)])
        XCTAssertEqual(got.map(\.id), ["u1", "a"])
    }

    func testTrialsAndBackupsAndUncomputedAreNot() {
        let l = log([upload("t", trial: true), upload("k", .backup), upload("n")])
        let computed = ["t": run("t", 2, local: true), "k": run("k", 3, local: true)]
        XCTAssertEqual(LocalRun.merged(l, server: [run("a", 1)], computed: computed).map(\.id), ["a"])
    }

    func testServerRunFromReport() {
        XCTAssertEqual(LocalRun.serverRun(upload("u", run: "ABC")), "abc")
        XCTAssertEqual(LocalRun.serverRun(upload("u", url: "https://x/run.html?id=D1&y=2")), "d1")
        XCTAssertNil(LocalRun.serverRun(upload("u")))
    }

    func testWithoutRunRulesStillDistanceAndTime() {
        let pts = (0..<120).map { i in
            String(format: "<trkpt lat=\"%.5f\" lon=\"-156.4\"><time>2026-12-20T20:%02d:%02dZ</time></trkpt>", 20.95 + Double(i) * 0.00004, i / 60, i % 60)
        }.joined()
        let gpx = Data(("<?xml version=\"1.0\"?><gpx><trk><trkseg>" + pts + "</trkseg></trk></gpx>").utf8)
        let p = LocalRun.process(gpx, rules: .empty)
        let s = LocalRun.summary(id: "u", p, rules: .empty)
        XCTAssertEqual(s.durationSec, 119, accuracy: 1e-9)
        XCTAssertEqual(s.distanceKm, 0.53, accuracy: 0.01)
        XCTAssertEqual(s.startBeach, RunSummary.unknownBeach)
        XCTAssertNil(s.maxDistanceFromLand)
        XCTAssertEqual(p.rulesVersion, 0)
        XCTAssertTrue(s.isLocal)
    }
}

final class RunCheckStatsTests: XCTestCase {
    func testKeyedAsTheDatabaseHasItNullsIncluded() throws {
        var s = ImportStats.Stats()
        s.ts = 1; s.paddleUpCount = 3; s.startBeach = "b"
        let o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RunCheckStats(s))) as! [String: Any]
        XCTAssertEqual(Set(o.keys), Set(RunCheckStats.keys))
        XCTAssertEqual(o["paddle_up_count"] as? Int, 3)
        XCTAssertEqual(o["start_pos"] as? String, "b")
        XCTAssertTrue(o["end_pos"] is NSNull)
    }
}
