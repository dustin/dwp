@testable import DwpFeed
import XCTest

// Same cases as shared VersusTest.kt.
final class VersusTests: XCTestCase {
    func testRidersAndTheirOptOuts() {
        let rs = SiteRider.list(csv: "rider,name,hub,versus,compare,together,runs\ndustin,Dustin,,,,,10\nwalter,Walter,,false,,true,5\nmarie,,,,false,false,0\n")
        XCTAssertEqual(rs.map(\.rider), ["dustin", "walter", "marie"])
        XCTAssertTrue(rs[0].versus && rs[0].compare && rs[0].together)
        XCTAssertFalse(rs[1].versus)
        XCTAssertTrue(rs[1].together)
        XCTAssertFalse(rs[2].compare || rs[2].together)
        XCTAssertEqual(rs[2].name, "marie", "no name: the username as it is (dwp #213)")
        XCTAssertNil(rs[2].named)
    }

    func testVersusSideFromSummary() throws {
        let json = #"""
            {"versus": {"year": 2026, "first": 100, "latest": 200, "total": {"n": 98, "km": 1490.5, "onFoil": null},
              "this_year": {"n": 22}, "recent": {}, "avg": {"hr": 131}, "spot_count": 4,
              "months": [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
              "records": [{"key": "max_speed", "label": "Top speed", "lower": false, "value": 33.9, "display": "33.9 km/h",
                           "id": "r1", "ts": 150, "route": "Maliko → Kahului Harbor"},
                          {"key": "avg_hr", "label": "Lowest avg foiling HR", "lower": true, "value": null}]}}
            """#
        let v = try XCTUnwrap(RiderSummary.from(json: Data(json.utf8)).versus)
        XCTAssertEqual(v.year, 2026)
        XCTAssertEqual(v.value("total", "km"), 1490.5)
        XCTAssertNil(v.value("total", "onFoil"))
        XCTAssertEqual(v.months.count, 12)
        XCTAssertEqual(v.records[0].runId, "r1")
        XCTAssertNil(v.records[1].value)
        XCTAssertTrue(v.records[1].lower)
        XCTAssertNil(RiderSummary.from(json: Data("{}".utf8)).versus)
    }

    func testWinners() {
        XCTAssertEqual(VersusRow.winner(5, 3, lower: false), -1)
        XCTAssertEqual(VersusRow.winner(5, 3, lower: true), 1)
        XCTAssertEqual(VersusRow.winner(5, 5, lower: false), 0)
        XCTAssertEqual(VersusRow.winner(nil, 5, lower: false), 0)
        XCTAssertEqual(VersusRow.winner(5, 3, lower: false, neutral: true), 0)
        XCTAssertEqual(VersusRow(label: "", group: "", key: "", unit: .km).text(1466), "1,466 km")
    }

    private func p(_ t: Double, _ d: Double) -> TrackPoint {
        TrackPoint(t: t, lat: 20 + d / 110540, lon: -156, speed: nil, hr: nil, distance: d, distanceToLand: nil, synthetic: false)
    }

    func testRunsOnOneClock() throws {
        // Together: on the time of day. A started 10 s earlier and goes 10 m/s; B 12 m/s.
        let a = [p(1000, 0), p(1100, 1000)], b = [p(1010, 0), p(1110, 1200)]
        let together = RunsOnOneClock([a, b], together: true)
        XCTAssertEqual(together.start, 1000)
        XCTAssertEqual(together.end, 1110)
        XCTAssertEqual(try XCTUnwrap(together.at(0, 1050)).distance, 500, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(together.at(1, 1005)).distance, 0)  // not started: its first point
        XCTAssertEqual(try XCTUnwrap(together.ahead(1050)), 500 - 480, accuracy: 1e-6)
        // Compared: from each one's start.
        let compared = RunsOnOneClock([a, b], together: false)
        XCTAssertEqual(compared.start, 0)
        XCTAssertEqual(compared.end, 100)
        XCTAssertEqual(try XCTUnwrap(compared.ahead(compared.clock(0.5))), 500 - 600, accuracy: 1e-6)
    }

    func testSideBySideRows() {
        var r1 = RunSummary(id: "a", start: Date(), durationSec: 3520, distanceKm: 17.9, startBeach: "Maliko",
                            endBeach: "Kahului Harbor", region: "North Shore", downwind: true, hasTrack: true)
        r1.paddleUps = 3
        var r2 = RunSummary(id: "b", start: Date(), durationSec: 3672, distanceKm: 18.2, startBeach: "Maliko",
                            endBeach: "Kahului Harbor", region: "North Shore", downwind: true, hasTrack: true)
        r2.paddleUps = 5
        let rows = RunsSideBySide.rows([r1, r2])
        XCTAssertEqual(rows.map(\.label), ["Time", "Distance", "Paddle ups"])
        XCTAssertEqual(rows[0].winner([r1, r2]), 0)
        XCTAssertNil(rows[1].winner([r1, r2]))
        XCTAssertEqual(rows[2].winner([r1, r2]), 0)
    }

    func testComparedGear() {
        var r1 = RunSummary(id: "a", start: Date(), durationSec: 3520, distanceKm: 17.9, startBeach: "Maliko",
                            endBeach: "Kahului Harbor", region: "North Shore", downwind: true, hasTrack: true)
        r1.gear = ["foil": "Orca 685", "board": "Gator 95"]
        var r2 = r1
        r2.gear = nil
        r2.foil = "Orca 685"
        r2.board = "Kalama 105"
        r2.tail = "S 185"
        let rows = ComparedGear.rows([r1, r2])
        XCTAssertEqual(rows[0].map(\.kind), ["board", "foil"])
        XCTAssertEqual(rows[1].map(\.kind), ["board", "foil", "tail"])
        XCTAssertEqual(rows[1].map(\.same), [false, true, false])
        XCTAssertEqual(rows[1][2].label, "Tail")
        XCTAssertEqual(ComparedGear.rows([r1])[0].map(\.same), [false, false])
    }
}
