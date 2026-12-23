import XCTest
@testable import DwpFeed

final class CoursesTests: XCTestCase {
    // summary.json as publish makes it (see RiderHomeTests).
    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    private func load() throws -> (RiderSummary, [RunSummary]) {
        (RiderSummary.from(json: try fixture("rider-summary", "json")),
         RunList.from(csv: String(decoding: try fixture("rider-runs", "csv"), as: UTF8.self)))
    }

    func testCoursesAndBests() throws {
        let (s, runs) = try load()
        let cs = Courses.from(s, runs: runs)
        XCTAssertEqual(cs.map(\.name), ["A → B", "Maliko → Kahului Harbor", "Ulua → Sugar Beach"])
        XCTAssertEqual(cs[1].runs.map(\.id), ["m3", "m1", "m2"])
        XCTAssertEqual(cs[1].best, 2400)
        XCTAssertEqual(cs[1].median, 2700)
        XCTAssertEqual(s.courseBests, ["t1", "m1", "m3", "u1"])
        // A course whose runs aren't in runs.csv (yet) isn't shown.
        XCTAssertEqual(Courses.from(s, runs: runs.filter { $0.id.hasPrefix("t") }).map(\.name), ["A → B"])
    }

    func testGraphAxisAndTrend() throws {
        let (s, runs) = try load()
        let cs = Courses.from(s, runs: runs)
        XCTAssertEqual([cs[1].axis.lo, cs[1].axis.hi, cs[1].axis.step], [2400, 3000, 600])
        XCTAssertTrue(cs[1].rollingMedian.isEmpty)
        let t = cs[0]
        XCTAssertEqual(t.rollingMedian.map(\.run.id), ["t8", "t9", "t10"])
        XCTAssertEqual(t.rollingMedian.map(\.sec), [450, 500, 550])
        XCTAssertEqual([t.axis.lo, t.axis.hi, t.axis.step], [60, 1080, 60])
    }

    func testCourseStartAndLines() throws {
        let r = RunList.from(csv: "id,ts,start_beach,end_beach,course_sec,course_start\nx,1,Maliko,Kahului Harbor,2400,2026-12-15 13:40:00-10\n")[0]
        XCTAssertEqual(r.courseStart, 1797378000)
        let json = """
        {"type":"FeatureCollection","features":[
          {"type":"Feature","properties":{"beach":"Maliko","kind":"start","name":"start: Maliko"},"geometry":{"type":"LineString","coordinates":[[-156.3,20.9],[-156.31,20.91]]}},
          {"type":"Feature","properties":{"beach":"Kahului Harbor","kind":"finish"},"geometry":{"type":"LineString","coordinates":[[-156.47,20.89],[-156.48,20.9]]}},
          {"type":"Feature","properties":{"beach":"Kahului Harbor","kind":"start"},"geometry":{"type":"LineString","coordinates":[[-156.47,20.89],[-156.48,20.9]]}}]}
        """
        let lines = BeachLines.from(json: Data(json.utf8))
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(BeachLines.forRun(lines, r).map(\.kind), ["start", "finish"])
    }
}
