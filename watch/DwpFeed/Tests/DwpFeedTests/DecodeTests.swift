import XCTest
@testable import DwpFeed

// Fixtures are live-wind's output (live/watch_feed.py) from real forecast
// files and made-up station readings, 2026-11-30.
final class DecodeTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json",
                                                  subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testKihei() throws {
        let f = try JSONDecoder().decode(SpotFeed.self, from: fixture("kihei"))
        XCTAssertEqual(f.spot, .kihei)
        XCTAssertEqual(f.lead?.site, "kihei")
        XCTAssertEqual(f.lead?.windClass, .magic)
        XCTAssertEqual(f.stations.count, 2)
        XCTAssertNil(f.stations[1].gust) // Wailea sends no gust at times
        XCTAssertNotNil(f.forecast?.hours.first)
        XCTAssertEqual(f.tides?.count, 2)
        XCTAssertEqual(f.rating?.score, 7)
    }

    func testMaliko() throws {
        let f = try JSONDecoder().decode(SpotFeed.self, from: fixture("maliko"))
        XCTAssertEqual(f.lead?.site, "hookipa")
        XCTAssertEqual(f.buoy?.count, 2)
    }

    func testSummary() throws {
        let s = try JSONDecoder().decode(Summary.self, from: fixture("summary"))
        XCTAssertEqual(s.best, "kihei")
        XCTAssertNotNil(s.spots["maliko"]?.now)
    }

    func testTimesAndCompass() {
        XCTAssertEqual(FeedTime.clock("2026-11-30T14:05:00-10:00"), "14:05")
        XCTAssertEqual(Compass.name(352), "N")
        XCTAssertEqual(Compass.name(78), "ENE")
        XCTAssertEqual(Compass.downwindArrow(0), "↓")
        XCTAssertEqual(Compass.downwindArrow(90), "←")
        let now = FeedTime.date("2026-11-30T10:00:00-10:00")!
        XCTAssertEqual(Freshness(stamp: "2026-11-30T09:50:00-10:00", now: now), .live)
        XCTAssertEqual(Freshness(stamp: "2026-11-30T09:30:00-10:00", now: now), .stale)
        XCTAssertEqual(Freshness(stamp: "2026-11-30T08:30:00-10:00", now: now), .gone)
    }
}
