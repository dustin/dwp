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

    func testMinutesWithDirection() {
        let ms = RunCurrent.minutes(csv: """
            ts,along_kn,cross_kn,hind,u_kn,v_kn
            2026-12-24 23:38:00.999+00,0.05,0.5,true,-0.5,0.0
            2026-12-24 23:37:11.999+00,-0.6,0.1,false,0.1,0.6
            """)
        XCTAssertEqual(ms.count, 2)
        XCTAssertEqual(ms[0].t, 1798155431.999, accuracy: 1e-6)
        XCTAssertEqual(ms[0].text, "Current against 0.6 kn")
        XCTAssertEqual(ms[0].towardDeg, 9.46, accuracy: 0.01)
        XCTAssertEqual(ms[1].text, "Current across 0.5 kn")
        XCTAssertEqual(ms[1].towardDeg, 270, accuracy: 1e-9)
        XCTAssertEqual(RunCurrent.at(1798155510, in: ms), ms[1])
        XCTAssertNil(RunCurrent.at(1798155600, in: ms))
    }

    func testNoDirectionNoMinutes() {
        XCTAssertEqual(RunCurrent.minutes(csv: "ts,along_kn,cross_kn,hind\nx,0.1,0.4,false\n").count, 0)
    }
}
