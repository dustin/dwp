import XCTest
@testable import DwpFeed

// summary.json as publish makes it (Fixtures/rider-summary.json, from
// Fixtures/rider-runs.csv by db/app-json.mjs; web/tests/app-json-test.mjs
// keeps it up to date). Same numbers as apps/android/shared/.../RiderHomeTest.kt.
final class RiderHomeTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    private func summary() throws -> RiderSummary { RiderSummary.from(json: try fixture("rider-summary", "json")) }
    private func runs() throws -> [RunSummary] {
        RunList.from(csv: String(decoding: try fixture("rider-runs", "csv"), as: UTF8.self))
    }

    func testTotals() throws {
        let s = try summary()
        let y = RiderHome.totals(s, year: 2025)
        XCTAssertEqual(y.runs, 1)
        XCTAssertEqual(y.km, 10, accuracy: 1e-9)
        XCTAssertEqual(y.days, 1)
        let all = RiderHome.totals(s)
        XCTAssertEqual(all.runs, 18)
        XCTAssertEqual(all.km, 124, accuracy: 1e-9)
        XCTAssertEqual(all.hours, 7.6, accuracy: 1e-9)
        XCTAssertEqual(all.foilKm, 99, accuracy: 1e-9)
        XCTAssertEqual(all.foilHours, 5.5, accuracy: 1e-9)
        XCTAssertEqual(all.days, 17)
        XCTAssertEqual(RiderHome.totals(s, year: 1999), HomeTotals())
        XCTAssertEqual(RiderHome.years(s), [2026, 2025])
        XCTAssertEqual(RiderHome.monthKm(s, year: 2026)[11], 64, accuracy: 1e-9)
        XCTAssertEqual(RiderHome.monthKm(s, year: 2025)[11], 10, accuracy: 1e-9)
        XCTAssertEqual(RiderHome.yearKm(s).map(\.year), [2025, 2026])
        XCTAssertEqual(RiderHome.yearKm(s).map(\.km), [10, 114])
        let rs = try runs()
        let a = try XCTUnwrap(rs.first(where: { $0.id == "a" }))
        XCTAssertEqual(RiderHome.runs(rs, on: RiderHome.day(a.start)).map(\.id), ["a", "b"])
        XCTAssertTrue(RiderSummary.from(json: Data("nope".utf8)).isEmpty)
        XCTAssertFalse(s.isEmpty)
    }

    func testCalendar() throws {
        let days = try summary().days
        XCTAssertEqual(days["2026-12-15"], HomeDay(runs: 2, km: 24))
        XCTAssertNil(days["2026-12-14"])
        // Tuesday 12-15 through Monday 12-21: two weeks, Sunday first.
        let w = RiderHome.weeks(from: "2026-12-15", through: "2026-12-21", days: days)
        XCTAssertEqual(w.count, 2)
        XCTAssertNil(w[0][0])
        XCTAssertEqual(w[0][2]?.day, "2026-12-15")
        XCTAssertEqual(w[0][2]?.level, 3)
        XCTAssertEqual(w[0][3]?.level, 0)
        XCTAssertEqual(w[1][1]?.day, "2026-12-21")
        XCTAssertNil(w[1][2])
        XCTAssertEqual(RiderHome.halves(2026, days: days).map(\.count), [27, 27])
    }

    func testAchievements() {
        let json = """
            {"v":1,"rider":"r","achievements":[
             {"run_id":"a","ts":"2026-12-15T23:00:00.000Z","records":[
              {"category":"run_dist","label":"Longest run","group":null,"value":24.1,"display":"24.10 km","matched":false,"event":false,"note":null,
               "prev":{"value":22.8,"display":"22.80 km","run_id":"x","ts":"2026-11-01T23:00:00.000Z"},"beaten_by":null},
              {"category":"course","label":"Fastest course","group":"Maliko → Kahului Harbor","value":2292,"display":"38:12","matched":true,"event":false,"note":null,
               "prev":{"value":2292,"display":"38:12","run_id":"y","ts":"2026-11-02T23:00:00.000Z"},"beaten_by":{"run_id":"z","ts":"2026-12-16T23:00:00.000Z"}}]},
             {"run_id":"c","ts":"2026-01-01T09:30:00.000Z","records":[
              {"category":"odo","label":"Odometer","group":null,"value":1000,"display":"","matched":false,"event":true,"note":"1,000 km","prev":null,"beaten_by":null}]}]}
            """
        let a = Achievements.from(json: Data(json.utf8))
        XCTAssertEqual(a.map(\.runId), ["a", "c"])
        XCTAssertEqual(RiderSummary.from(json: Data(json.utf8)).achievements, a)
        XCTAssertEqual(a[0].records[0].was, "was 22.80 km")
        XCTAssertTrue(a[0].records[0].holds)
        XCTAssertEqual(a[0].records[1].title, "Fastest course (Maliko → Kahului Harbor)")
        XCTAssertEqual(a[0].records[1].was, "matched")
        XCTAssertFalse(a[0].records[1].holds)
        XCTAssertNil(a[1].records[0].was)
        XCTAssertEqual(a[1].records[0].value, "1,000 km")
        XCTAssertEqual(Achievements.from(json: Data("nope".utf8)), [])
    }
}
