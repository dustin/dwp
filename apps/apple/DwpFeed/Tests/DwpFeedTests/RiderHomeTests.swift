import XCTest
@testable import DwpFeed

// Same runs and numbers as apps/android/shared/.../RiderHomeTest.kt.
final class RiderHomeTests: XCTestCase {
    // Hawaii times: 2026-12-15 13:00 and 16:00, 2025-12-31 23:30 (2026 in UTC), and a non-downwind on 2026-12-14.
    private let runs = RunList.from(csv: """
        id,ts,distance_km,duration_sec,distance_on_foil,duration_on_foil,downwind
        a,1797375600,18,3600,15000,3000,true
        b,1797386400,6,1800,5000,1500,true
        c,1767259800,10,3600,,,true
        d,1797278400,5,1200,,,false

        """)

    func testTotals() {
        let y = RiderHome.totals(runs, year: 2026)
        XCTAssertEqual(y.runs, 2)
        XCTAssertEqual(y.km, 24, accuracy: 1e-9)
        XCTAssertEqual(y.hours, 1.5, accuracy: 1e-9)
        XCTAssertEqual(y.foilKm, 20, accuracy: 1e-9)
        XCTAssertEqual(y.foilHours, 1.25, accuracy: 1e-9)
        XCTAssertEqual(y.days, 1)
        let all = RiderHome.totals(runs)
        XCTAssertEqual(all.runs, 3)
        XCTAssertEqual(all.km, 34, accuracy: 1e-9)
        XCTAssertEqual(all.days, 2)
        XCTAssertEqual(RiderHome.years(runs), [2026, 2025])
        XCTAssertEqual(RiderHome.monthKm(runs, year: 2026)[11], 24, accuracy: 1e-9)
        XCTAssertEqual(RiderHome.monthKm(runs, year: 2025)[11], 10, accuracy: 1e-9)
        XCTAssertEqual(RiderHome.runs(runs, on: "2026-12-15").map(\.id), ["a", "b"])
    }

    func testCalendar() {
        let days = RiderHome.days(runs)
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
