import XCTest
@testable import DwpFeed

// RunCurrent mirrors web/lib/components/current.js (currentSummary) and RunCurrentTest.kt.
final class RunCurrentTests: XCTestCase {
    func testAveragesTheMinutes() throws {
        let c = try XCTUnwrap(RunCurrent.from(csv: """
            ts,along_kn,cross_kn,hind
            2026-12-24 23:37:11.999+00,-0.3,0.2,true
            2026-12-24 23:38:00.999+00,-0.5,0.4,true
            """))
        XCTAssertEqual(c.alongKn, -0.4, accuracy: 1e-9)
        XCTAssertEqual(c.minutes, 2)
        XCTAssertEqual(c.label, "against")
        XCTAssertEqual(c.text, "Against 0.4 kn · 0.3 kn across")
    }

    func testSlackAndForecast() throws {
        let c = try XCTUnwrap(RunCurrent.from(csv: "ts,along_kn,cross_kn,hind\nx,0.1,0.4,false\n"))
        XCTAssertEqual(c.label, "slack")
        XCTAssertEqual(c.text, "Slack (+0.1 kn) · 0.4 kn across · forecast")
    }

    func testNoRowsIsNil() {
        XCTAssertNil(RunCurrent.from(csv: "ts,along_kn,cross_kn,hind\n"))
        XCTAssertNil(RunCurrent.from(csv: ""))
    }
}
