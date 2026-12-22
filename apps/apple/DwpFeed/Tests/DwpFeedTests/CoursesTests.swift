import XCTest
@testable import DwpFeed

final class CoursesTests: XCTestCase {
    private func run(_ id: String, _ start: Double, _ from: String, _ to: String, _ course: Double?) -> RunSummary {
        RunList.from(csv: "id,ts,start_beach,end_beach,course_sec\n\(id),\(start),\(from),\(to),\(course.map { "\($0)" } ?? "")\n")[0]
    }

    func testCoursesAndBests() {
        let runs = [
            run("a", 100, "Maliko", "Kahului Harbor", 2700),
            run("b", 200, "Maliko", "Kahului Harbor", 2900),
            run("c", 300, "Maliko", "Kahului Harbor", 2400),
            run("d", 400, "Ulua", "Sugar Beach", 1500),
            run("e", 500, "Maliko", "Kanaha", nil),
        ]
        let cs = Courses.from(runs)
        XCTAssertEqual(cs.map(\.name), ["Maliko → Kahului Harbor", "Ulua → Sugar Beach"])
        XCTAssertEqual(cs[0].runs.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(cs[0].best, 2400)
        XCTAssertEqual(cs[0].median, 2700)
        XCTAssertEqual(Courses.bests(runs), ["a", "c", "d"])
    }

    func testGraphAxisAndTrend() {
        let c = Courses.from([2092, 2674, 9000].enumerated().map { run("r\($0)", Double($0), "Maliko", "Kahului Harbor", $1) })[0]
        XCTAssertEqual(c.axis.lo, 1800)
        XCTAssertEqual(c.axis.hi, 3600)
        XCTAssertEqual(c.axis.step, 600)
        XCTAssertEqual(c.rollingMedian.count, 0)
        let t = Courses.from((1...10).map { run("t\($0)", Double($0), "A", "B", Double($0) * 100) })[0]
        XCTAssertEqual(t.rollingMedian.map(\.run.id), ["t8", "t9", "t10"])
        XCTAssertEqual(t.rollingMedian.map(\.sec), [450, 500, 550])
        XCTAssertEqual(t.axis.step, 60)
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
