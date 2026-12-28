import XCTest
@testable import DwpFeed

// Fixtures are the site's published files (2026-12-22): two rows of
// Dustin's runs.csv, the start of one run's data.csv and that run's
// run.json from db/app-json.mjs.
final class RunListTests: XCTestCase {
    func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testRunsCSV() throws {
        let runs = RunList.from(csv: String(decoding: try fixture("site-runs", "csv"), as: UTF8.self))
        XCTAssertEqual(runs.count, 2)
        let r = runs[0] // newest first
        XCTAssertEqual(r.id, "919757cb-899e-49de-afa8-300280171ef9")
        XCTAssertEqual(r.startBeach, "Maliko")
        XCTAssertEqual(r.distanceKm, 18.1, accuracy: 0.1)
        XCTAssertTrue(r.downwind)
        XCTAssertTrue(r.hasTrack)
        XCTAssertEqual(r.bestKmKmh ?? 0, 28.25, accuracy: 0.01)
        XCTAssertEqual(runs[1].board, "Kalama Barracuda 7'10\"")
        XCTAssertNil(runs[1].paddleUps)
        XCTAssertEqual(RunList.byMonth(runs).map(\.month), ["December 2026", "July 2024"])
    }

    func testTrack() throws {
        let points = Track.from(csv: String(decoding: try fixture("site-track", "csv"), as: UTF8.self))
        XCTAssertEqual(points.count, 5)
        XCTAssertFalse(points[0].synthetic)
        XCTAssertEqual(points[0].hr, 87)
        XCTAssertEqual(Track.at(points[2].t + 0.5, in: points)?.t, points[2].t)
        XCTAssertEqual(Track.at(0, in: points)?.t, points[0].t)
        XCTAssertEqual(points[0].landLat, 20.9364916)
        XCTAssertNotNil(Track.furthestFromLand(points))
    }

    func testRunJSON() throws {
        let d = try XCTUnwrap(RunDetail.from(json: try fixture("site-run", "json")))
        XCTAssertEqual(d.v, 1)
        XCTAssertTrue(d.show.foilDownwind)
        XCTAssertEqual(d.zones?.seconds.count, 5)
        XCTAssertEqual(d.splits.count, 19)
        XCTAssertEqual(d.segments.first?.label, "Paddle out")
        XCTAssertEqual(d.segments.first?.paddle, "out")
        XCTAssertEqual(d.segments.first?.landAvg, 228)
        XCTAssertEqual(d.fastestKm?.kmh ?? 0, 28.25, accuracy: 0.01)
        XCTAssertEqual(d.callouts.first?.icon, "🚀")
        let trim = try XCTUnwrap(d.trim)
        XCTAssertTrue(trim.auto && trim.trimmed)
        XCTAssertEqual(trim.seconds, 3)
        XCTAssertEqual(trim.head.points.count, 3)
        XCTAssertTrue(trim.tail.points.isEmpty)
    }

    func testTogetherAndBuoy() {
        let t = Together.from(csv: "id,other_rider,other_id,overlap_sec\na,walter,x,10\na,jeff,y,30\n")
        XCTAssertEqual(t["a"]?.map(\.rider), ["jeff", "walter"])
        let b = RunBuoys.from(csv: "dwid,freq,primary_ts,primary_period,primary_direction,primary_height\n"
            + "a,0.03,2026-07-30 13:56:00-10,7.0,60.0,1.5\na,0.04,2026-07-30 13:56:00-10,7.0,60.0,1.5\nb,0.03,,,,\n")
        XCTAssertEqual(b["a"]?.heightFt, 1.5)
        XCTAssertNil(b["b"])
    }

    /// A straight line drops to its ends; a turn keeps its corner.
    func testSimplifyKeepsTurns() {
        let m = 1 / 111_320.0
        let line = (0..<100).map { TrackPoint(t: Double($0), lat: Double($0) * m, lon: 0, distance: 0, synthetic: false) }
        XCTAssertEqual(Track.simplify(line).count, 2)
        let corner = line + (1..<100).map { TrackPoint(t: Double(100 + $0), lat: 99 * m, lon: Double($0) * m, distance: 0, synthetic: false) }
        let s = Track.simplify(corner)
        XCTAssertEqual(s.map(\.t), [0, 99, 199])
    }
}
