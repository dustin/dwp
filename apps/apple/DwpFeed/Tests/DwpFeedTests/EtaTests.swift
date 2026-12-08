import XCTest
@testable import DwpFeed

final class EtaTests: XCTestCase {
    let wailea = Destination(name: "Wailea", lat: 20.682, lon: -156.443)

    /// Due south toward Wailea, one fix a second.
    func track(_ seconds: Int, mps: Double = 5) -> [Fix] {
        (0...seconds).map { s in Fix(t: 1000 + Double(s), lat: 20.744 - Double(s) * mps / 111_195, lon: -156.443) }
    }

    func testClosingGivesMinutes() throws {
        let e = try XCTUnwrap(Eta.of(track(120), dest: wailea))
        XCTAssertEqual(e.kmh ?? 0, 18, accuracy: 0.2)
        XCTAssertEqual(e.minutes, Int((e.meters / 5 / 60).rounded()))
    }

    func testTooShortOrNotClosing() {
        XCTAssertNil(Eta.of(track(10), dest: wailea)?.minutes)
        XCTAssertNil(Eta.of(track(120, mps: 0.1), dest: wailea)?.minutes)
        XCTAssertNil(Eta.of(track(120), dest: nil))
    }

    func testField() {
        let now = Date()
        var n = RunNow(now: now, started: now)
        n.eta = Eta(name: "Wailea", meters: 3_240, kmh: 18, minutes: 11)
        XCTAssertEqual(Slot(.eta).shown(n), FieldShown("11", "min", note: "3.2 km · Wailea"))
    }
}
