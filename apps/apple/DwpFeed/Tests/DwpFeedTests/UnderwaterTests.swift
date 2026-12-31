import XCTest
@testable import DwpFeed

final class UnderwaterTests: XCTestCase {
    func testDive() {
        var u = Underwater()
        XCTAssertNil(u.surfaced(at: 5))
        u.depth(3)  // not under: ignored
        u.submerged(at: 10)
        u.submerged(at: 11)  // still the same dive
        u.depth(0.4)
        u.depth(1.26)
        u.depth(0.9)
        u.temperature(24.83)
        let d = u.surfaced(at: 14.2)
        XCTAssertEqual(d, Underwater.Dive(start: 10, seconds: 4.2, maxDepth: 1.26, waterC: 24.83))
        XCTAssertEqual(d?.detail, "4.2 s, max 1.3 m, water 24.8 °C")
        XCTAssertFalse(u.under)
        XCTAssertEqual(u.count, 1)
    }

    func testNoDepthHeard() {
        var u = Underwater()
        u.submerged(at: 0)
        XCTAssertEqual(u.surfaced(at: 2)?.detail, "2.0 s")
    }
}
