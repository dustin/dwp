import XCTest
@testable import DwpFeed

final class UploadTests: XCTestCase {
    func testStatesOnlyMoveForward() {
        var log = UploadLog()
        let u = Upload(id: "a", fileName: "run.gpx", foil: "F4 Hammerhead 585", board: nil, summary: nil)
        log.accept(u)
        XCTAssertEqual(log.unsent.map(\.id), ["a"])
        log.heard(UploadStatus(id: "a", state: .importing))
        log.heard(UploadStatus(id: "a", state: .queued)) // a late reply to an earlier ask
        XCTAssertEqual(log["a"]?.state, .importing)
        XCTAssertEqual(log.waiting.map(\.id), ["a"])
        XCTAssertTrue(log.untold.isEmpty)
        log.heard(UploadStatus(id: "a", state: .done, report: UploadReport(text: "Maliko → Kanaha", url: "https://x")))
        XCTAssertEqual(log["a"]?.report?.text, "Maliko → Kanaha")
        XCTAssertEqual(log.untold.map(\.id), ["a"])
        log.told("a")
        XCTAssertTrue(log.untold.isEmpty)
    }

    func testGearChangesInAnyState() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "a.gpx", foil: GearName.unspecified, board: GearName.unspecified,
                          summary: nil))
        // Changed while it's being sent with the old gear: it goes again once it's in.
        log.setGear("a", foil: "new Axis 1180", board: "Gator")
        XCTAssertEqual(log.gearUnsent.map(\.id), [])  // not on the server yet
        log.sentWith("a", foil: GearName.unspecified, board: GearName.unspecified)
        log.heard(UploadStatus(id: "a", state: .queued, foil: GearName.unspecified, board: GearName.unspecified,
                               gearPending: false))
        XCTAssertEqual(log["a"]?.foil, "new Axis 1180")  // ours stands until the server has it
        XCTAssertEqual(log.gearUnsent.map(\.id), ["a"])
        log.gearSent(UploadStatus(id: "a", state: .queued, foil: "new Axis 1180", board: "Gator", gearPending: false),
                     foil: "new Axis 1180", board: "Gator")
        XCTAssertTrue(log.gearUnsent.isEmpty)
        // Imported, then changed: waiting until the run has it.
        log.heard(UploadStatus(id: "a", state: .done))
        log.setGear("a", foil: "585", board: nil)
        log.gearSent(UploadStatus(id: "a", state: .done, foil: "585", gearPending: true), foil: "585", board: nil)
        XCTAssertEqual(log.waiting.map(\.id), ["a"])
        XCTAssertTrue(log["a"]!.gearBusy)
        log.heard(UploadStatus(id: "a", state: .done, foil: "585", gearPending: false, gearError: "no foil matches '585'"))
        XCTAssertTrue(log.waiting.isEmpty)
        XCTAssertEqual(log["a"]?.gearError, "no foil matches '585'")
        // Held and backup runs never went to the server: nothing to send.
        var h = Upload(id: "h", fileName: "h.gpx", foil: "585", board: nil, summary: nil)
        h.state = .held
        log.accept(h)
        log.setGear("h", foil: GearName.unspecified, board: nil)
        XCTAssertNil(log["h"]?.gearChanged)
    }

    func testGearNames() {
        XCTAssertEqual(GearName.shown("new Axis 1180"), "Axis 1180")
        XCTAssertEqual(GearName.shown("Unspecified"), "Unspecified")
        XCTAssertEqual(GearName.shown(nil), "Unspecified")
        XCTAssertEqual(GearName.shown("F4 585"), "F4 585")
    }

    func testRefusedFails() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "585", board: nil, summary: nil))
        log.refused("a", why: "this device isn't linked to a rider yet")
        XCTAssertEqual(log["a"]?.state, .failed)
        XCTAssertEqual(log["a"]?.report?.why, "this device isn't linked to a rider yet")
    }

    func testLinkedSendsWhatWaitedForTheName() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "a.gpx", foil: "585", board: nil, summary: nil))
        log.accept(Upload(id: "b", fileName: "b.gpx", foil: "585", board: nil, summary: nil))
        log.refused("a", why: "This device isn't linked to a rider yet.")
        log.refused("b", why: "That isn't a GPX file.")
        XCTAssertEqual(log.linked(), ["a"])
        XCTAssertEqual(log["a"]?.state, .accepted)
        XCTAssertNil(log["a"]?.report)
        XCTAssertEqual(log.unsent.map(\.id), ["a"])
        XCTAssertEqual(log["b"]?.state, .failed)
        XCTAssertEqual(log.linked(), [])
    }

    func testATryComesOfAFailedOne() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "585", board: nil, summary: nil))
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "duckdb failed")))
        XCTAssertTrue(log.untold.map(\.id).contains("a"))
        // The server is trying it again: not settled, still asked about, and
        // told again how it ends (dwp #84).
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "duckdb failed"),
                               retryAt: "2026-12-01T10:15:00-10:00"))
        XCTAssertEqual(log["a"]?.retryAt, "2026-12-01T10:15:00-10:00")
        XCTAssertEqual(log.waiting.map(\.id), ["a"])
        XCTAssertFalse(log["a"]!.settled)
        XCTAssertEqual(log.prune(), [])  // kept, whatever the count
        log.heard(UploadStatus(id: "a", state: .queued))
        XCTAssertEqual(log["a"]?.state, .queued)
        XCTAssertNil(log["a"]?.retryAt)
        XCTAssertFalse(log["a"]!.told)
        log.heard(UploadStatus(id: "a", state: .done))
        XCTAssertEqual(log["a"]?.state, .done)
        XCTAssertTrue(log.untold.map(\.id).contains("a"))
    }

    func testAChangedGearTriesAFailureAgain() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "nobody", board: nil, summary: nil))
        // The import named a foil to nobody: final, so no try is coming.
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "no such foil"), stuck: false))
        XCTAssertTrue(log.waiting.isEmpty)
        XCTAssertTrue(log["a"]!.settled)
        // The rider changed the foil and the server is trying it again, so
        // the upload takes it and is told how this one ends (dwp #84).
        log.heard(UploadStatus(id: "a", state: .queued))
        XCTAssertEqual(log["a"]?.state, .queued)
        XCTAssertEqual(log.waiting.map(\.id), ["a"])
        XCTAssertFalse(log["a"]!.told)
        XCTAssertFalse(log["a"]!.settled)
        log.heard(UploadStatus(id: "a", state: .done))
        XCTAssertEqual(log["a"]?.state, .done)
    }

    func testALateWordAboutAnOlderTryChangesNothing() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "585", board: nil, summary: nil))
        log.heard(UploadStatus(id: "a", state: .importing, tries: 1))
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "it broke"), stuck: false, tries: 1))
        log.told("a")
        // A reply from before the failure arrives late: still failed, nobody told.
        log.heard(UploadStatus(id: "a", state: .importing, tries: 1))
        XCTAssertEqual(log["a"]?.state, .failed)
        XCTAssertTrue(log.untold.isEmpty)
        // The second try, then a late word about the first: the second stands.
        log.heard(UploadStatus(id: "a", state: .queued, tries: 2))
        XCTAssertEqual(log["a"]?.state, .queued)
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "it broke"), stuck: false, tries: 1))
        XCTAssertEqual(log["a"]?.state, .queued)
        XCTAssertEqual(log["a"]?.tries, 2)
    }

    func testTryAgainIsTheSameUpload() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "585", board: nil, summary: nil))
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "no such foil"), stuck: false, tries: 1))
        log.told("a")
        log.askRetry("a")
        XCTAssertEqual(log.retryUnsent.map(\.id), ["a"])
        XCTAssertFalse(log["a"]!.settled)
        log.retrySent(UploadStatus(id: "a", state: .queued, tries: 2))
        XCTAssertTrue(log.retryUnsent.isEmpty)
        XCTAssertEqual(log["a"]?.state, .queued)
        XCTAssertFalse(log["a"]!.told)
        // A server that never took it: sent again, the same upload.
        log.accept(Upload(id: "b", fileName: "b.gpx", foil: "585", board: nil, summary: nil))
        log.refused("b", why: "Too big.")
        log.askRetry("b")
        log.retryUnknown("b")
        XCTAssertEqual(log.unsent.map(\.id), ["b"])
    }

    func testANewVersionSendsAgainWhatTheServerNeverTook() {
        var log = UploadLog()
        log.accept(Upload(id: "never", fileName: "x.gpx", foil: "585", board: nil, summary: nil))
        log.refused("never", why: "Too big.")
        log.accept(Upload(id: "server", fileName: "y.gpx", foil: "585", board: nil, summary: nil))
        log.heard(UploadStatus(id: "server", state: .failed, report: UploadReport(why: "it broke"), stuck: true, tries: 7))
        log.accept(Upload(id: "gone", fileName: "z.gpx", foil: "585", board: nil, summary: nil))
        log.refused("gone", why: "The file is gone from the phone.")
        XCTAssertEqual(log["never"]?.tries, 0)
        // Failures the server has are still asked about; one it never took isn't.
        XCTAssertEqual(log.failedOnServer.map(\.id), ["server"])
        log.revive(version: "2") { $0 != "gone" }
        XCTAssertEqual(log.unsent.map(\.id), ["never"])
        XCTAssertEqual(log["server"]?.state, .failed)
        XCTAssertEqual(log["gone"]?.state, .failed)
        // Once a version.
        log.refused("never", why: "Too big.")
        log.revive(version: "2") { _ in true }
        XCTAssertEqual(log["never"]?.state, .failed)
        // Never pruned: the file waits for a version that can send it.
        for i in 0..<12 {
            log.accept(Upload(id: "d\(i)", fileName: "d.gpx", foil: "585", board: nil, summary: nil))
            log.heard(UploadStatus(id: "d\(i)", state: .done))
        }
        XCTAssertFalse(log.prune().contains("never"))
    }

    func testAFailureNothingWillChange() {
        var log = UploadLog()
        log.accept(Upload(id: "a", fileName: "run.gpx", foil: "585", board: nil, summary: nil))
        // The file is at fault: no try is coming, and it stays failed.
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "no trackpoints"), stuck: false))
        XCTAssertTrue(log.waiting.isEmpty)
        XCTAssertTrue(log["a"]!.settled)
        // Out of tries: the same, but it needs a look.
        log.accept(Upload(id: "b", fileName: "b.gpx", foil: "585", board: nil, summary: nil))
        log.heard(UploadStatus(id: "b", state: .failed, report: UploadReport(why: "it broke"), stuck: true))
        XCTAssertTrue(log["b"]!.settled)
        XCTAssertEqual(log["b"]?.stuck, true)
        // Hearing the same failure again (a gear change's reply) tells no one twice.
        log.told("a")
        log.told("b")
        log.heard(UploadStatus(id: "a", state: .failed, report: UploadReport(why: "no trackpoints"), stuck: false))
        log.heard(UploadStatus(id: "b", state: .failed, report: UploadReport(why: "it broke"), stuck: true))
        log.heard(UploadStatus(id: "b", state: .failed, report: UploadReport(why: "it broke"), stuck: false))
        XCTAssertTrue(log.untold.isEmpty)
    }

    func testKeepsTheLastFewSettled() {
        var log = UploadLog()
        for i in 0..<12 {
            log.accept(Upload(id: "\(i)", fileName: "f", foil: "x", board: nil, summary: nil))
            if i != 0 { log.heard(UploadStatus(id: "\(i)", state: .done)) }
        }
        XCTAssertEqual(log.prune(), ["1"])  // newest first: 11...2 kept, 0 still unsent
        XCTAssertEqual(log.uploads.count, 11)
        XCTAssertNotNil(log["0"])
    }

    func testGearMostRecentFirst() {
        // Raw (#"""): the quoted board's "" would end a plain """ literal.
        let csv = #"""
        ts,name,board,foil,id,distance_km,distance_on_foil
        100,"Maliko, again",Gator,F4 Orca 685,a,10.5,9000
        1796174308,x,"Kalama Gator LP 8'8""",F4 Hammerhead 585,b,12,11500
        200,y,Gator,unknown,c,1.5,
        """#
        let g = Gear.from(csv: csv, now: Date(timeIntervalSince1970: 1_796_148_000))
        XCTAssertEqual(g.foils, ["F4 Hammerhead 585", "F4 Orca 685"])
        XCTAssertEqual(g.boards, ["Kalama Gator LP 8'8\"", "Gator"])
        XCTAssertEqual(g.latest, Date(timeIntervalSince1970: 1_796_174_308))
        XCTAssertEqual(g.stats?.all.runs, 3)
        XCTAssertEqual(g.stats?.all.km ?? 0, 24, accuracy: 0.001)
        XCTAssertEqual(g.stats?.all.foilKm ?? 0, 20.5, accuracy: 0.001)
        XCTAssertEqual(g.stats?.year, 2026)
        XCTAssertEqual(g.stats?.thisYear.runs, 1)
    }

    func testGPXSummary() {
        let gpx = """
        <?xml version="1.0"?>
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>
        <trkpt lat="20.9" lon="-156.3"><time>2026-12-01T17:41:00Z</time></trkpt>
        <trkpt lat="20.91" lon="-156.3"><time>2026-12-01T18:33:00.500Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let s = GPXSummary.read(Data(gpx.utf8))
        XCTAssertEqual(s?.points, 2)
        XCTAssertEqual(s?.meters ?? 0, 1112, accuracy: 5)
        XCTAssertEqual(s?.duration ?? 0, 52 * 60 + 0.5, accuracy: 0.01)
        XCTAssertNil(GPXSummary.read(Data("<kml/>".utf8)))
    }

    func testPhoneRunGivesWayToTheWatchRun() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func run(_ id: String, _ source: String, from: Double, to: Double) -> Upload {
            Upload(watchRun: id, fileName: "\(id).gpx", foil: "x", board: nil,
                   summary: GPXSummary(start: t0 + from, end: t0 + to, meters: 1000, points: 10),
                   source: source, trial: true, created: t0 + from)
        }
        var log = UploadLog()
        var held = run("p1", "phone/1.0", from: 0, to: 3600)
        held.state = .held
        log.accept(held)
        log.accept(run("p2", "phone/1.0", from: 7200, to: 9000))  // a later run: not the same one
        XCTAssertTrue(log.unsent.map(\.id) == ["p2"])
        let watch = run("w1", "watch/1.0", from: 60, to: 3500)
        log.accept(watch)
        XCTAssertEqual(log.supersede(by: watch, now: t0 + 4000), ["p1"])
        XCTAssertEqual(log["p1"]?.state, .backup)
        XCTAssertEqual(log["p2"]?.state, .accepted)
        XCTAssertTrue(log.untold.isEmpty)  // a backup tells nobody

        var late = run("p3", "phone/1.0", from: 20000, to: 23600)
        late.state = .held
        log.accept(late)
        log.release(now: t0 + 23600 + 600)
        XCTAssertEqual(log["p3"]?.state, .held)
        log.release(now: t0 + 23600 + UploadLog.holdFor + 1)
        XCTAssertEqual(log["p3"]?.state, .accepted)  // no watch copy came: it goes
    }

    func testRunWindows() {
        let csv = "id,ts,duration_sec,start_beach,end_beach,health_source\na,1000,3600,Green Church,Maluaka,Workout\n"
            + "b,\"x\",10,,,\nc,20000,600,,,\n"
        let w = RunWindows.from(csv: csv)
        XCTAssertEqual(w.runs, [RunSpan(start: 1000, end: 4600, label: "Green Church → Maluaka", health: true),
                                RunSpan(start: 20000, end: 20600)])
        let d = { (t: Double) in Date(timeIntervalSince1970: t) }
        XCTAssertTrue(w.covers(start: d(1200), end: d(4000)))
        XCTAssertTrue(w.covers(start: d(4600 + 500), end: d(9000)))  // within the slack
        XCTAssertFalse(w.covers(start: d(4600 + 700), end: d(9000)))
        XCTAssertEqual(w.run(start: d(19900), end: d(20500))?.start, 20000)
        XCTAssertEqual(RunWindows.from(csv: "id,foil\n").runs, [])
    }
}
