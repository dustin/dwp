import XCTest
@testable import DwpFeed

final class WindEndsTests: XCTestCase {
    private func ends(_ spot: Spot, _ start: (Double, Double)?, _ dest: (Double, Double)? = nil) -> [String] {
        let e = WindEnds.of(spot, start: start, dest: dest)!
        return [e.top.site, e.end.site]
    }

    let ohukai = (20.744, -156.455), kalama = (20.722, -156.449), wailea = (20.682, -156.443)
    let sugarBeach = (20.786, -156.468), maliko = (20.94, -156.34), kanaha = (20.90, -156.44)

    func testKiheiNormalAndReverse() {
        XCTAssertEqual(ends(.kihei, ohukai), ["kihei", "wailea"])
        XCTAssertEqual(ends(.kihei, nil), ["kihei", "wailea"])
        XCTAssertEqual(ends(.kihei, wailea), ["wailea", "kihei"])
        // From Kalama (nearer Wailea) to Wailea is still a normal run, by the destination.
        XCTAssertEqual(ends(.kihei, kalama, wailea), ["kihei", "wailea"])
        XCTAssertEqual(ends(.kihei, kalama, sugarBeach), ["wailea", "kihei"])
    }

    func testMaliko() {
        XCTAssertEqual(ends(.maliko, maliko, kanaha), ["hookipa", "kanaha"])
        XCTAssertEqual(ends(.maliko, kanaha), ["kanaha", "hookipa"])
    }

    func testFieldShowsTheSite() {
        let now = Date()
        let n = RunNow(now: now, started: now, windTop: WindAt("Kīhei", avg: 18.4, dir: 345, age: 300),
                       windEnd: WindAt("Wailea", avg: nil, dir: nil, age: nil))
        XCTAssertEqual(Slot(.windTop).shown(n), FieldShown("18", "kn", arrow: 165, label: "KĪHEI"))
        XCTAssertEqual(Slot(.windEnd).shown(n), FieldShown("--", "kn", dim: true, label: "WAILEA"))
    }
}
