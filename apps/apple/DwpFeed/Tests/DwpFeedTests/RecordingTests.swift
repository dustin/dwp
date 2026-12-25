@testable import DwpFeed
import XCTest

final class RecordingTests: XCTestCase {
    let t0 = 1_764_700_000.0  // 2025-12-02T18:26:40Z

    /// Heading east at `v` m/s near Kīhei, one fix a second.
    func fixes(_ n: Int, v: Double = 5, from start: Double? = nil, acc: Double = 5) -> [Fix] {
        let s = start ?? t0
        let mPerDegLon = 111_320 * cos(20.75 * .pi / 180)
        return (0..<n).map { i in
            Fix(t: s + Double(i), lat: 20.75, lon: -156.46 + Double(i) * v / mPerDegLon, acc: acc, spd: v)
        }
    }

    func header() -> RunHeader {
        RunHeader(session: "8F2C6C3E-5B1E-4C55-9E57-3F1E7A0D9C11", started: t0, spot: .kihei,
                  foil: "Axis Spitfire 1180", board: "Kalama 105", live: true, app: "watch/1.0")
    }

    func testJournalRoundTripSurvivesATornLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let j = try Journal.create(at: url, header: header())
        for f in fixes(3) { try j.append(f) }
        try j.append(Beat(t: t0 + 1, bpm: 140))
        j.close()
        // A crash mid-write leaves half a line.
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data("{\"k\":\"f\",\"f\":{\"t\":17".utf8))
        try h.close()

        let again = try Journal.reopen(at: url)
        try again.append(fixes(1, from: t0 + 3)[0])
        try again.end(at: t0 + 4)
        again.close()

        let rec = try XCTUnwrap(RunRecord.read(Data(contentsOf: url)))
        XCTAssertEqual(rec.header, header())
        XCTAssertEqual(rec.fixes.count, 4)
        XCTAssertEqual(rec.beats, [Beat(t: t0 + 1, bpm: 140)])
        XCTAssertEqual(rec.ended, t0 + 4)
    }

    func testStatsSpeedDistanceAndGlitches() {
        var s = RunStats(started: t0)
        for f in fixes(60, v: 6) { s.add(f) }
        XCTAssertEqual(s.speed(now: t0 + 59)!, 6, accuracy: 0.01)
        XCTAssertEqual(s.meters, 354, accuracy: 3)
        // A wild fix 5 km away is a glitch: no distance, no top speed.
        var wild = fixes(1, from: t0 + 60)[0]
        wild.lat += 0.05
        wild.spd = 40
        s.add(wild)
        XCTAssertEqual(s.meters, 354, accuracy: 3)
        XCTAssertEqual(s.max5(now: t0 + 60)!, 6, accuracy: 0.01)
        // Poor accuracy doesn't count either.
        s.add(Fix(t: t0 + 61, lat: 20.75, lon: -156.45, acc: 80, spd: 20))
        XCTAssertEqual(s.best!, 6, accuracy: 0.01)
        XCTAssertEqual(s.lastMoved, t0 + 59)
    }

    func testMax5ForgetsOldSpeeds() {
        var s = RunStats(started: t0)
        for f in fixes(10, v: 9) { s.add(f) }
        let later = fixes(10, v: 4, from: t0 + 400)
        for f in later { s.add(f) }
        XCTAssertEqual(s.max5(now: t0 + 409)!, 4, accuracy: 0.01)
        XCTAssertEqual(s.best!, 9, accuracy: 0.01)
    }

    func testTrimCutsAfterTheLastMovement() {
        var rec = RunRecord(header: header())
        rec.fixes = fixes(100, v: 5) + fixes(600, v: 0, from: t0 + 100)
        rec.beats = [Beat(t: t0 + 50, bpm: 150), Beat(t: t0 + 500, bpm: 90)]
        rec.ended = t0 + 700
        let cut = rec.trimmed()
        XCTAssertEqual(cut.fixes.last!.t, t0 + 129)
        XCTAssertEqual(cut.beats.count, 1)
        XCTAssertEqual(cut.ended, t0 + 129)
    }

    func testGPXHasHeartRateAndReadsBack() throws {
        var rec = RunRecord(header: header())
        rec.fixes = fixes(30)
        rec.beats = [Beat(t: t0 + 2, bpm: 141.4), Beat(t: t0 + 25, bpm: 150)]
        let data = rec.gpx()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("<gpxtpx:hr>141</gpxtpx:hr>"))
        XCTAssertTrue(text.contains("<time>2025-12-02T18:26:40.000Z</time>"))
        let sum = try XCTUnwrap(GPXSummary.read(data))
        XCTAssertEqual(sum.points, 30)
        XCTAssertEqual(sum.meters, 145, accuracy: 2)
        XCTAssertEqual(rec.name, "2025-12-02 08:26 Kīhei")
        XCTAssertEqual(rec.fileName, "2025-12-02 0826 Kihei.gpx")
    }

    func testEventsAndGapsReachTheJournalAndGPX() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let j = try Journal.create(at: url, header: header())
        for f in fixes(3) { try j.append(f) }
        try j.append(Beat(t: t0 + 30, bpm: 150))
        try j.event(RecorderEvent(t: t0 + 50, e: "suspended", d: "app didn't run for 40 s & <more>"))
        for f in fixes(3, from: t0 + 60) { try j.append(f) }
        j.close()

        let rec = try XCTUnwrap(RunRecord.read(Data(contentsOf: url)))
        XCTAssertEqual(rec.events, [RecorderEvent(t: t0 + 50, e: "suspended", d: "app didn't run for 40 s & <more>")])
        XCTAssertEqual(rec.gaps().count, 1)
        XCTAssertEqual(rec.gaps().first?.from, t0 + 2)
        XCTAssertEqual(rec.gaps().first?.to, t0 + 60)
        XCTAssertEqual(rec.lastAlive, t0 + 62)
        let data = rec.gpx()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("kind=\"suspended\">app didn't run for 40 s"))
        XCTAssertTrue(text.contains("&amp; &lt;more&gt;</dwp:event>"))
        XCTAssertTrue(text.contains("<dwp:gap from=\"2025-12-02T18:26:42.000Z\" to=\"2025-12-02T18:27:40.000Z\" seconds=\"58\" beats=\"1\"/>"))
        XCTAssertEqual(try XCTUnwrap(GPXSummary.read(data)).points, 6)
        // No events, no gaps: no extensions at all.
        var quiet = RunRecord(header: header())
        quiet.fixes = fixes(5)
        XCTAssertFalse(String(decoding: quiet.gpx(), as: UTF8.self).contains("dwp:recorder"))
    }

    func testPinsGoToTheJournalAndTheGPX() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let j = try Journal.create(at: url, header: header())
        for f in fixes(5) { try j.append(f) }
        try j.pin(Pin(t: t0 + 3.4))
        try j.pin(Pin(t: t0 + 60, name: "✋ Support: STOP")) // after the last fix: the last fix; an escort's message
        j.close()

        let rec = try XCTUnwrap(RunRecord.read(Data(contentsOf: url)))
        XCTAssertEqual(rec.pins, [Pin(t: t0 + 3.4), Pin(t: t0 + 60, name: "✋ Support: STOP")])
        XCTAssertEqual(rec.trimmed().pins.count, 2)
        let data = rec.gpx()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        let f3 = fixes(5)[3], f4 = fixes(5)[4]
        XCTAssertTrue(text.contains("<wpt lat=\"\(RunRecord.coord(f3.lat))\" lon=\"\(RunRecord.coord(f3.lon))\">"
            + "<time>2025-12-02T18:26:43.400Z</time>"))
        XCTAssertTrue(text.contains("<wpt lat=\"\(RunRecord.coord(f4.lat))\" lon=\"\(RunRecord.coord(f4.lon))\">"))
        XCTAssertEqual(text.components(separatedBy: "<type>pin</type></wpt>").count, 3)
        XCTAssertTrue(text.contains("<name>✋ Support: STOP</name>"))
        // Waypoints come before the track (GPX 1.1 order), and aren't points.
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "<wpt"))?.lowerBound ?? text.endIndex,
                          try XCTUnwrap(text.range(of: "<trk>")).lowerBound)
        XCTAssertEqual(try XCTUnwrap(GPXSummary.read(data)).points, 5)
        // No fixes: nowhere to put a pin.
        var empty = RunRecord(header: header())
        empty.pins = [Pin(t: t0)]
        XCTAssertFalse(String(decoding: empty.gpx(), as: UTF8.self).contains("<wpt"))
    }

    func testAliveOnlyWhenTheFixesStop() throws {
        var rec = RunRecord(header: header())
        rec.fixes = fixes(10)
        rec.beats = [Beat(t: t0 + 9, bpm: 150)]
        XCTAssertNil(Live.alive(rec, now: t0 + 20))
        XCTAssertEqual(Live.alive(rec, now: t0 + 50), LiveAlive(t: Int(t0 + 50), hr: 150))
        XCTAssertEqual(Live.alive(rec, now: t0 + 200), LiveAlive(t: Int(t0 + 200), hr: nil))
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            LiveBody(key: "k", session: "s", spot: nil, started: t0, points: [], ended: false,
                     alive: LiveAlive(t: 5, hr: nil)))) as! [String: Any]
        XCTAssertEqual((body["alive"] as? [String: Any])?["t"] as? Int, 5)
    }

    func testLivePointsAfterTheServersLast() {
        var rec = RunRecord(header: header())
        rec.fixes = fixes(20)
        rec.fixes.append(Fix(t: t0 + 19.5, lat: .nan, lon: 0)) // never sent
        rec.beats = [Beat(t: t0, bpm: 300), Beat(t: t0 + 8, bpm: 130)]
        let pts = Live.points(rec, after: Int(t0) + 4, limit: 900)
        XCTAssertEqual(pts.count, 15)
        XCTAssertEqual(pts.first!.t, Int(t0) + 5)
        XCTAssertEqual(pts.first!.hr, 130)
        XCTAssertEqual(Live.points(rec, after: 0, limit: 7).count, 7)
        XCTAssertNil(Live.points(rec, after: 0).first!.hr) // 300 bpm is out of range
        XCTAssertEqual(Live.iso(t0), "2025-12-02T08:26:40-10:00")
    }

    func testNearestSpot() {
        XCTAssertEqual(Spot.near(lat: 20.78, lon: -156.46), .kihei)
        XCTAssertEqual(Spot.near(lat: 20.94, lon: -156.34), .maliko)
        XCTAssertNil(Spot.near(lat: 21.3, lon: -157.8))
    }

    func testFieldsFormat() {
        let start = Date(timeIntervalSince1970: t0)
        let now = start.addingTimeInterval(3725)
        let n = RunNow(now: now, started: start, heartRate: 148, heartRateAt: now.addingTimeInterval(-20),
                       speed: 6, meters: 6420, sharing: true, liveSentAt: now.addingTimeInterval(-6))
        XCTAssertEqual(Slot(.duration).shown(n).value, "1:02:05")
        XCTAssertEqual(Slot(.speed).shown(n), FieldShown("21.6", "km/h"))
        XCTAssertEqual(Slot(.speed, speed: .knots).shown(n).value, "11.7")
        XCTAssertTrue(Slot(.heartRate).shown(n).dim)
        XCTAssertEqual(Slot(.distance).shown(n).value, "6.42")
        XCTAssertEqual(Slot(.live).shown(n), FieldShown("6s", "ago"))
        XCTAssertTrue(Slot(.gps).shown(n).warn)
        var p = RunPage(.two, [.speed])
        XCTAssertEqual(p.slots.count, 2)
        p.layout = .one
        p.fit()
        XCTAssertEqual(p.slots.map(\.field), [.speed])
    }

    func testHeartRateZone() {
        let lowers: [Double] = [108, 126, 144, 162]
        XCTAssertEqual(HRZone.of(100, lowers: lowers), 0)
        XCTAssertEqual(HRZone.of(126, lowers: lowers), 2)
        XCTAssertEqual(HRZone.of(190, lowers: lowers), 4)
        var n = RunNow(now: Date(), started: Date(), heartRate: 150, heartRateAt: Date())
        XCTAssertNil(Slot(.heartRate).shown(n).zone)
        n.hrZones = lowers
        XCTAssertEqual(Slot(.heartRate).shown(n).zone, 3)
    }

    func testRunScreenCodable() throws {
        let data = try JSONEncoder().encode(RunScreen.standard)
        XCTAssertEqual(try JSONDecoder().decode(RunScreen.self, from: data), RunScreen.standard)
        // A setup saved before showUnits existed decodes with units on.
        let old = #"{"pages": [], "clockOnTop": true, "maxHaptic": false}"#
        XCTAssertTrue(try JSONDecoder().decode(RunScreen.self, from: Data(old.utf8)).showUnits)
        XCTAssertFalse(try JSONDecoder().decode(RunScreen.self, from: Data(old.utf8)).hrZoneColors)
        XCTAssertEqual(RunScreen.standard.pages[0].slots.count, 5)
        // A page saved with too few slots for its layout comes back filled.
        let short = #"{"layout": "three", "slots": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "field": "heartRate"}]}"#
        let p = try JSONDecoder().decode(RunPage.self, from: Data(short.utf8))
        XCTAssertEqual(p.slots.map(\.field), [.heartRate, .duration, .duration])
    }

    func testFoilIslandsCountLikeRunStats() {
        var f = FoilIslands()
        var m = 0.0, t = 0.0
        func go(_ secs: Int, _ v: Double) {
            for _ in 0..<secs { t += 1; m += v; f.add(t: t, v: v, meters: m) }
        }
        go(20, 2)           // paddling
        go(40, 5)           // up: 40 s over 11 km/h
        XCTAssertEqual(f.paddleUps, 1)
        go(10, 2)           // a short touch, bridged
        go(10, 5)
        XCTAssertEqual(f.paddleUps, 1)
        go(30, 1)           // down for good
        go(5, 5)            // a failed try: not a paddle up
        go(30, 1)
        XCTAssertEqual(f.paddleUps, 1)
        // 39 s + 10 s bridged + 10 s at 5 m/s, then the 4 s try.
        // (in steps: the Linux compiler gives up type-checking it as one sum)
        let up: Double = 39 * 5 + 10 * 2
        let expected: Double = up + 10 * 5 + 4 * 5
        XCTAssertEqual(f.meters, expected, accuracy: 0.01)
    }

    func testNewFields() {
        let start = Date(timeIntervalSince1970: t0)
        var n = RunNow(now: start.addingTimeInterval(552), started: start, meters: 1000)
        XCTAssertEqual(Slot(.pace).shown(n), FieldShown("9:12", "/km"))
        XCTAssertEqual(Slot(.avgSpeed).shown(n).value, "6.5")
        XCTAssertTrue(Slot(.onFoil).shown(n).dim)
        n.onFoilMeters = 860
        n.paddleUps = 2
        XCTAssertEqual(Slot(.onFoil).shown(n), FieldShown("86", "%"))
        XCTAssertEqual(Slot(.paddleUps).shown(n), FieldShown("2"))
        XCTAssertTrue(Slot(.pace).shown(RunNow(now: start, started: start)).dim)
    }

    func testPagesPerActivity() throws {
        let sup = Activity.find("sup", in: Activity.builtIn), wing = Activity.find("wing", in: Activity.builtIn)
        var screen = RunScreen(pages: [RunPage(.four, [.onFoil, .paddleUps, .pace, .speed])])
        // Default everywhere, with stand-ins where a field doesn't fit.
        XCTAssertEqual(screen.pages(for: sup, downwind: true)[0].slots.map(\.field), [.avgSpeed, .distance, .pace, .speed])
        XCTAssertEqual(screen.pages(for: wing, downwind: false)[0].slots.map(\.field), [.onFoil, .distance, .pace, .speed])
        XCTAssertEqual(screen.pages(activity: nil, downwind: nil, in: [])[0].slots.map(\.field),
                       [.onFoil, .paddleUps, .pace, .speed])
        XCTAssertEqual(screen.pages(for: sup, downwind: true)[0].id, screen.pages[0].id)
        screen.byActivity["wing"] = [RunPage(.one, [.bestSpeed])]
        XCTAssertEqual(screen.pages(for: wing, downwind: false).map(\.layout), [.one])
        XCTAssertEqual(screen.pages(for: sup, downwind: true).map(\.layout), [.four])
        XCTAssertFalse(RunScreen.fields(for: sup).contains(.onFoil))
        XCTAssertTrue(RunScreen.fields(for: wing).contains(.paddleUps))
        XCTAssertEqual(RunScreen.fields(for: nil), Field.allCases)
        // Round trip, and a field from a newer phone doesn't lose the setup.
        let data = try JSONEncoder().encode(screen)
        XCTAssertEqual(try JSONDecoder().decode(RunScreen.self, from: data), screen)
        let newer = #"{"layout": "one", "slots": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "field": "jumps"}]}"#
        XCTAssertEqual(try JSONDecoder().decode(RunPage.self, from: Data(newer.utf8)).slots.map(\.field), [.duration])
    }

    func testWatchUploadsDedupeAndTrialSettles() {
        var log = UploadLog()
        let u = Upload(watchRun: "A", fileName: "x.gpx", foil: "f", board: nil, summary: nil,
                       source: "watch/1.0", trial: true)
        log.accept(u)
        log.accept(u)
        XCTAssertEqual(log.uploads.count, 1)
        XCTAssertTrue(log.uploads[0].fromWatch)
        log.heard(UploadStatus(id: "A", state: .trial))
        XCTAssertTrue(log.uploads[0].state.settled)
        XCTAssertEqual(log.trials.map(\.id), ["A"])
        log.told("A")
        // Imported later on the server: it moves on, and gets told again.
        log.heard(UploadStatus(id: "A", state: .queued))
        XCTAssertEqual(log.uploads[0].state, .queued)
        log.heard(UploadStatus(id: "A", state: .done, report: UploadReport(text: "ok")))
        XCTAssertEqual(log.uploads[0].state, .done)
        XCTAssertEqual(log.untold.map(\.id), ["A"])
        XCTAssertTrue(log.trials.isEmpty)
    }
}
