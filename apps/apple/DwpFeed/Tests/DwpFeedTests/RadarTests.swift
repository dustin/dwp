@testable import DwpFeed
import XCTest

final class RadarTests: XCTestCase {
    func row(_ rider: String, _ m: Double?, bearing: Double = 0, age: Double = 5, ended: Bool = false,
             help: Bool = false) -> OutRow {
        OutRow(rider: rider, session: rider, meters: m, bearing: bearing, place: "", toward: nil, speed: nil, hr: nil,
               age: age, ended: ended, minutesOut: nil, replayOf: nil,
               message: help ? LiveMessage(t: 0, text: "Need help", urgent: true) : nil)
    }

    func testWhoCounts() {
        let rows = [row("far", 3000), row("near", 400), row("old", 100, age: 16 * 60), row("done", 50, ended: true),
                    row("nowhere", nil), row("help", 4000, age: 3600, ended: true, help: true)]
        XCTAssertEqual(Radar.riders(rows).map(\.rider), ["help", "near", "far"])
    }

    func testRingsFitTheNearestThree() {
        XCTAssertEqual(Radar.outer([]), 500)
        XCTAssertEqual(Radar.outer([row("a", 420)]), 500)
        XCTAssertEqual(Radar.outer([row("a", 420), row("b", 780), row("c", 9000), row("d", 2300)]), 5000)
        XCTAssertEqual(Radar.outer([row("a", 42_000)]), 10_000)
        XCTAssertEqual(Radar.label(250), "250 m")
        XCTAssertEqual(Radar.label(2000), "2 km")
    }

    func testTurnedByWhereYouLook() {
        // Facing north, a rider due east is straight right.
        XCTAssertEqual(Radar.turn(90, heading: 0), 90)
        // Facing east, that rider is straight ahead; one due north is to the left.
        XCTAssertEqual(Radar.turn(90, heading: 90), 0)
        XCTAssertEqual(Radar.turn(0, heading: 90), 270)
        XCTAssertEqual(Radar.turn(10, heading: nil), 10)  // no compass: north-up
        let d = Radar.dot(meters: 250, bearing: 90, heading: 0, outer: 500)
        XCTAssertEqual(d.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(d.y, 0, accuracy: 1e-9)
        XCTAssertFalse(d.edge)
        let e = Radar.dot(meters: 2300, bearing: 0, heading: 0, outer: 1000)
        XCTAssertEqual(e.y, -1, accuracy: 1e-9)  // on the rim, at the top
        XCTAssertTrue(e.edge)
    }

    func testNearField() {
        let now = Date(timeIntervalSince1970: 1000)
        var n = RunNow(now: now, started: now)
        n.heading = 312
        n.nearby = [row("apphia", 780, bearing: 250, age: 130), row("walter", 420, bearing: 340, age: 12)]
        n.nearbyAt = now
        let f = Slot(.near).shown(n)
        XCTAssertEqual(f.value, "420")
        XCTAssertEqual(f.unit, "m")
        XCTAssertEqual(f.note, "walter · 12s")
        XCTAssertEqual(f.arrow ?? -1, 28, accuracy: 1e-9)
        XCTAssertFalse(f.dim)
        n.nearby = []
        XCTAssertEqual(Slot(.near).shown(n).note, "Nobody near")
    }

    func testRiderField() {
        let now = Date(timeIntervalSince1970: 1000)
        var n = RunNow(now: now, started: now)
        n.heading = 312
        n.nearby = [row("apphia", 780, bearing: 250, age: 130), row("walter", 420, bearing: 340, age: 12)]
        n.nearbyAt = now
        let f = Slot(.rider, rider: "Apphia").shown(n)
        XCTAssertEqual(f.value, "780")
        XCTAssertEqual(f.label, "APPHIA")
        XCTAssertEqual(f.rider, "apphia")
        XCTAssertTrue(f.dim)  // 130 s old
        let gone = Slot(.rider, rider: "jeff").shown(n)
        XCTAssertEqual(gone.value, "--")
        XCTAssertEqual(gone.note, "Not near")
        XCTAssertEqual(Slot(.rider).shown(n).note, "Pick a rider")
    }

    func testUpIsTheCourseWhileMovingElseTheCompass() {
        var u = Radar.up(speed: 0.5, course: 220, compass: 165, moving: false)
        XCTAssertEqual(u.up, 165)  // sitting in the water: the compass
        u = Radar.up(speed: 1.4, course: 220, compass: 165, moving: u.moving)
        XCTAssertEqual(u.up, 165)  // not yet
        u = Radar.up(speed: 5, course: 220, compass: 165, moving: u.moving)
        XCTAssertEqual(u.up, 220)  // foiling: the way you're going
        u = Radar.up(speed: 1.4, course: 221, compass: 165, moving: u.moving)
        XCTAssertEqual(u.up, 221)  // slowing, still moving
        u = Radar.up(speed: 0.8, course: 221, compass: 165, moving: u.moving)
        XCTAssertEqual(u.up, 165)
        XCTAssertNil(Radar.up(speed: 5, course: nil, compass: nil, moving: false).up)
    }

    func testRadarPagesHaveNoSlots() throws {
        let p = RunPage(.radar, [.speed])
        XCTAssertEqual(p.slots, [])
        let back = try JSONDecoder().decode(RunPage.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.layout, .radar)
    }

    func testBatchAsksForNearbyOnlyWhenTold() throws {
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [], ended: false))) as! [String: Any]
        XCTAssertNil(plain["near"])
        let asks = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [], ended: false, near: 990))) as! [String: Any]
        XCTAssertEqual(asks["near"] as? Double, 990)
    }
}
