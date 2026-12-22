import XCTest
@testable import DwpFeed

// Mirrors apps/android/shared/src/test/java/pro/downwind/wear/feed/RunFilterTest.kt.
final class RunFilterTests: XCTestCase {
    func run(_ id: String, _ start: Double, _ sec: Double, _ km: Double, _ from: String, _ to: String, _ region: String,
             foil: String? = nil, board: String? = nil, activity: String? = nil) -> RunSummary {
        RunSummary(id: id, start: Date(timeIntervalSince1970: start), durationSec: sec, distanceKm: km,
                   startBeach: from, endBeach: to, region: region, activity: activity, downwind: true,
                   foil: foil, board: board, hasTrack: true)
    }

    // 2026-12-19 and 2025-03-01, Hawaii time.
    lazy var runs = [
        run("a", 1797714000, 2880, 9.6, "Kalama", "Wailea", "Kīhei", foil: "Code 1050R"),
        run("b", 1797636000, 3720, 11.8, "Maliko", "Hoʻokipa", "North Shore", foil: "Armstrong HA 1125", board: "Kalama Gator"),
        run("c", 1740852000, 1800, 5.0, "Kalama", "Kalama", "Kīhei", foil: "Code 1050R", activity: "wing"),
    ]

    func ids(_ f: RunFilter) -> [String] { f.apply(runs).map(\.id) }

    func testEmptyKeepsAll() {
        XCTAssertTrue(RunFilter().isEmpty)
        XCTAssertEqual(ids(RunFilter()), ["a", "b", "c"])
    }

    func testSearchFoldsAccentsAndOkina() {
        XCTAssertEqual(ids(RunFilter(query: "kihei")), ["a", "c"])
        XCTAssertEqual(ids(RunFilter(query: "HOOKIPA")), ["b"])
        XCTAssertEqual(ids(RunFilter(query: "code wailea")), ["a"])
        XCTAssertEqual(ids(RunFilter(query: "march")), ["c"])
        XCTAssertEqual(ids(RunFilter(query: "wing")), ["c"])
        XCTAssertEqual(ids(RunFilter(query: "2026-12-19")), ["a"])
    }

    func testPicks() {
        XCTAssertEqual(ids(RunFilter(picks: [.beach: "Kalama", .year: "2026"])), ["a"])
        XCTAssertEqual(ids(RunFilter(picks: [.foil: "Armstrong HA 1125"])), ["b"])
        XCTAssertEqual(ids(RunFilter(picks: [.board: RunFilter.none])), ["a", "c"])
    }

    func testOptionsCountUnderOtherFilters() {
        let f = RunFilter(picks: [.year: "2026"])
        XCTAssertEqual(f.options(.year, in: runs), [.init(value: "2026", count: 2), .init(value: "2025", count: 1)])
        XCTAssertEqual(f.options(.foil, in: runs), [.init(value: "Armstrong HA 1125", count: 1), .init(value: "Code 1050R", count: 1)])
        let picked = RunFilter(picks: [.year: "2025", .region: "North Shore"])
        XCTAssertEqual(picked.options(.region, in: runs), [.init(value: "Kīhei", count: 1), .init(value: "North Shore", count: 0)])
    }

    func testTotals() {
        let t = RunTotals(Array(runs.prefix(2)))
        XCTAssertEqual(t.runs, 2)
        XCTAssertEqual(t.km, 21.4, accuracy: 1e-9)
        XCTAssertEqual(t.seconds, 6600, accuracy: 1e-9)
    }
}
