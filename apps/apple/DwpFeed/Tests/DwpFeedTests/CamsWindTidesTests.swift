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
        let json = ##"{"classes": {"good": {"color": "#3ca951"}}, "stations": {"kihei": {"floor": 12, "ranges": [{"from": 328, "to": 347, "class": "magic"}, {"from": 348, "to": 12, "class": "good"}]}}}"##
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

    func testWindForecastAhead() throws {
        let now = 1_797_027_000.0  // 2026-12-11 12:10 HST
        let h = { (ts: String, c: WindClass) in ForecastHour(ts: ts, avg: 20, dir: 10, windClass: c) }
        let fc = Forecast(sunrise: "2026-12-11T06:58:00-10:00", sunset: "2026-12-11T17:50:00-10:00", offset: 0, typicalError: 2.7,
                          hours: [h("2026-12-11T12:00:00-10:00", .good), h("2026-12-11T13:00:00-10:00", .hard)], window: nil, afternoons: [],
                          days: [ForecastDay(day: "2026-12-12", sunrise: "2026-12-12T06:59:00-10:00", sunset: "2026-12-12T17:51:00-10:00",
                                             hours: [h("2026-12-12T07:00:00-10:00", .good), h("2026-12-12T08:00:00-10:00", .magic)], window: nil, afternoon: nil)])
        let sunset = try XCTUnwrap(FeedTime.date(fc.sunset)).timeIntervalSince1970
        XCTAssertEqual(WindHistory.ahead(.sixHours, now: now, sunset: sunset), now + 6 * 3600)
        XCTAssertEqual(WindHistory.ahead(.today, now: now, sunset: sunset), 1_797_049_200)
        XCTAssertEqual(WindHistory.ahead(.today, now: now, sunset: now - 7200), now)
        XCTAssertEqual(WindHistory.ahead(.threeDays, now: now, sunset: sunset), 1_797_328_800)
        let all = WindHistory.forecastPoints(fc, now: now, to: 1_797_328_800)
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(WindHistory.segments(all).map(\.count), [2, 2])
        XCTAssertEqual(WindHistory.forecastPoints(fc, now: now, to: 1_797_049_200).count, 2)
        XCTAssertTrue(WindHistory.forecastPoints(nil, now: now, to: now + 3600).isEmpty)
        let arrows = WindHistory.arrows([], all, from: now - 3600, to: now + 3 * 3600, now: now, every: 1)
        XCTAssertEqual(arrows.count, 4)
        XCTAssertNil(arrows[0])
        XCTAssertEqual(arrows[1], WindHistory.Arrow(t: 1_797_030_000, dir: 10, cls: .hard, forecast: true))
        XCTAssertNil(arrows[2])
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

final class DownwindReplayTests: XCTestCase {
    func testRunsFromTheReplayFile() throws {
        let csv = "run,rider,start,t,dx,dy\n1,dustin,1719880361,0,-15646131,2077915\n1,,,6,-8,0\n1,,,9,-4,2\n2,walter,1719880400,0,-15646000,2077900\n3,walter,1719880500,0,-15646000,2077900\n3,,,20,100,0\n"
        let runs = DownwindReplay.runs(csv: csv)
        XCTAssertEqual(runs.map(\.id), [1, 3])  // run 2 has one point
        XCTAssertEqual(runs[0].rider, "dustin")
        XCTAssertEqual(runs[0].lon[1], -156.46139, accuracy: 1e-9)
        XCTAssertEqual(runs[0].lat[2], 20.77917, accuracy: 1e-9)
        XCTAssertEqual(runs[0].duration, 9)
        let p = try XCTUnwrap(runs[1].at(10))
        XCTAssertEqual(p.lon, -156.46 + 0.0005, accuracy: 1e-9)
        XCTAssertNil(runs[1].at(20))
        XCTAssertEqual(DownwindReplay.median(runs), 14.5)
        XCTAssertEqual(DownwindReplay.riders(runs), ["dustin", "walter"])
        XCTAssertEqual(DownwindReplay.speedStep(0), 0)
        XCTAssertEqual(DownwindReplay.speedStep(10), 7)
    }

    func testHeatCellsFromTheHeatmapFile() {
        let cells = TrailHeatmap.cells(csv: "i,j,runs\n117760,553200,1\n117761,553200,100\n117762,553201,10\n")
        XCTAssertEqual(cells.count, 3)
        XCTAssertEqual(cells[0].lon, 117760 * 0.0002 - 180, accuracy: 1e-9)
        XCTAssertEqual(cells[0].lat, 553200 * 0.0002 - 90, accuracy: 1e-9)
        XCTAssertEqual(cells.map(\.level), [2, 15, 8])
        XCTAssertEqual(TrailHeatmap.path(.maliko), "heatmap/region=maui-north-shore/data.csv")
        XCTAssertEqual(TrailHeatmap.alpha(15), 1)
        let c = TrailHeatmap.rgb(15)
        XCTAssertGreaterThan(c.r, c.b)
    }

    func testWindAge() {
        XCTAssertEqual(WindHistory.age(8 * 60 + 59), "8 min")
        XCTAssertEqual(WindHistory.age(81 * 60), "1 h 21 min")
        XCTAssertEqual(WindHistory.age(3 * 3600), "3 h")
        XCTAssertEqual(WindHistory.age(-5), "0 min")
        XCTAssertEqual(WindHistory.clock(1_798_572_360), "09:26")
    }
}
