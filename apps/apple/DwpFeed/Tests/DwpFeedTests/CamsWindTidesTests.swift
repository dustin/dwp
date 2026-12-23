@testable import DwpFeed
import XCTest

// Same cases as shared CamsWindTidesTest.kt.
final class CamsWindTidesTests: XCTestCase {
    func testCamDayJoinsReadingsAndPictures() {
        let motion = "ts,dx,dy,left,right,pairs,seconds,whitecaps,skipped\n2026-12-22 08:00:00-10,-2.5,0,0.7,0.3,90,12,3,\n2026-12-22 18:50:18-10,,,,,,,,dark\n"
        let images = "ts,kind,key,bytes\n2026-12-22 08:00:00-10,flow,cams/site=wailea/day=2026-12-22/a-flow.jpg,1\n2026-12-22 08:00:00-10,frame,cams/site=wailea/day=2026-12-22/a-frame.jpg,1\n2026-12-22 09:00:00-10,kihei,cams/site=wailea_pano/day=2026-12-22/b-kihei.jpg,1\n"
        let shots = CamShot.day(motion: motion, images: images)
        XCTAssertEqual(shots.count, 3)
        XCTAssertEqual(shots[0].dx, -2.5)
        XCTAssertEqual(shots[0].share, 0.7)
        XCTAssertEqual(shots[0].whitecaps, 3)
        XCTAssertEqual(shots[0].images["flow"]?.absoluteString, "https://d2qwe1xndvncw9.cloudfront.net/cams/site=wailea/day=2026-12-22/a-flow.jpg")
        XCTAssertEqual(shots[1].images.keys.sorted(), ["kihei"])
        XCTAssertEqual(shots[2].skipped, "dark")
        XCTAssertNil(shots[2].dx)
        XCTAssertEqual(CamShot.day(motion: "", images: images).count, 2)
    }

    func testWindQualityClasses() throws {
        let json = #"{"classes": {"good": {"color": "#3ca951"}}, "stations": {"kihei": {"floor": 12, "ranges": [{"from": 328, "to": 347, "class": "magic"}, {"from": 348, "to": 12, "class": "good"}]}}}"#
        let q = try XCTUnwrap(WindQuality.from(json: Data(json.utf8)))
        XCTAssertEqual(q.stations["kihei"]?.floor, 12)
        XCTAssertEqual(q.cls("kihei", dir: 340), "magic")
        XCTAssertEqual(q.cls("kihei", dir: 5), "good")
        XCTAssertEqual(q.cls("kihei", dir: 360), "good")
        XCTAssertEqual(q.cls("kihei", dir: 90), "nogo")
        XCTAssertNil(q.cls("wailea", dir: 90))
        XCTAssertEqual(q.colors["good"], "#3ca951")
    }

    func testWindWindows() {
        let now = 1_797_000_000.0
        let w6 = WindHistory.window(.sixHours, now: now)
        XCTAssertEqual(w6.to - w6.from, 6 * 3600)
        let w3 = WindHistory.window(.threeDays, now: now)
        XCTAssertEqual(w3.days.count, 3)
        XCTAssertEqual(w3.days.last, StationWind.day(now))
        XCTAssertEqual(WindHistory.window(.today, now: now).days, [StationWind.day(now)])
    }

    func testNoaaTurns() {
        let json = #"{"predictions": [{"t": "2026-12-22 03:12", "v": "1.234", "type": "H"}, {"t": "2026-12-22 09:40", "v": "-0.1", "type": "L"}]}"#
        let turns = TideTurn.noaa(Data(json.utf8))
        XCTAssertEqual(turns.count, 2)
        XCTAssertTrue(turns[0].high)
        XCTAssertEqual(turns[1].ft, -0.1)
        XCTAssertEqual(turns[1].t - turns[0].t, 6 * 3600 + 28 * 60)
        XCTAssertTrue(TideTurn.noaa(Data("{}".utf8)).isEmpty)
    }
}
