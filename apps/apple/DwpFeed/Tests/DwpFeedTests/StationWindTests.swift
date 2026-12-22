import XCTest
@testable import DwpFeed

// StationWind mirrors web/lib/components/wind-at.js (tests/wind-at-test.mjs).
final class StationWindTests: XCTestCase {
    let wind = StationWind.from(csv: """
        ts,wavg,wdir,wgust,wlull
        2026-12-21 12:00:00.000-10,10,350,18,4
        2026-12-21 12:05:00-10,20,10,28,14
        2026-12-21 13:00:00.500-10,15,20,20,10
        """)

    func testParsesHstTimes() {
        XCTAssertEqual(wind.count, 3)
        XCTAssertEqual(wind.first?.t, 1797890400)
    }

    func testInterpolatesTheShortWayRound() throws {
        let t0 = try XCTUnwrap(wind.first?.t)
        let w = try XCTUnwrap(StationWind.at(t0 + 150, in: wind))
        XCTAssertEqual(w.wavg ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(w.wdir ?? -1, 0, accuracy: 1e-9)
        XCTAssertTrue(w.approx)
        XCTAssertEqual(StationWind.at(t0 + 75, in: wind)?.wdir ?? 0, 355, accuracy: 1e-9)
        XCTAssertEqual(w.short, "15g23 kn 0°")
    }

    func testReadingsGapsAndEnds() throws {
        let t0 = try XCTUnwrap(wind.first?.t)
        XCTAssertEqual(StationWind.at(t0 + 300, in: wind)?.approx, false)
        XCTAssertNil(StationWind.at(t0 + 1200, in: wind))
        XCTAssertEqual(StationWind.at(t0 - 120, in: wind)?.approx, false)
        XCTAssertEqual(StationWind.at(t0 - 600, in: wind)?.approx, true)
        XCTAssertNil(StationWind.at(t0 - 3600, in: wind))
        XCTAssertEqual(StationWind.day(t0 + 7000), "2026-12-21")
    }
}
