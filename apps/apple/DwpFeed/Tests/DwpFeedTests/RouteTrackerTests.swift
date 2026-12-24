import XCTest
@testable import DwpFeed

/// RouteTracker (#163): when the watch and phone tell a rider something.
final class RouteTrackerTests: XCTestCase {
    static let m = 111195.0
    // East along 21.0 from -156.50 to -156.45, edges 200 m either side.
    static func line(_ off: Double) -> [[Double]] {
        [-156.50, -156.48, -156.46, -156.45].map { [21.0 + off / m, $0] }
    }
    let routes = Routes(routes: [Routes.Route(
        route: "t", name: "Test", start: .init(lat: 21.0, lon: -156.5, r: 300),
        finish: .init(lat: 21.0, lon: -156.45, r: 200, name: "End"),
        center: line(0), left: line(200), right: line(-200))])

    func take(_ t: inout RouteTracker, _ s: Double, north: Double, lon: Double = -156.47,
              course: Double = 90) -> RouteTracker.Cue? {
        t.take(t: s, lat: 21.0 + north / Self.m, lon: lon, accuracy: 5, speed: 5, course: course, routes: routes)
    }

    func testPicksUpThenWarnsOffBack() {
        var t = RouteTracker()
        t.quiet = 0
        XCTAssertNil(t.take(t: 0, lat: 21, lon: -156.5, accuracy: 5, speed: 5, course: 270, routes: routes))
        XCTAssertEqual(take(&t, 1, north: 0, lon: -156.5), .picked("Test"))
        XCTAssertNil(take(&t, 2, north: 0))
        XCTAssertEqual(take(&t, 3, north: 150), .warn(.left))
        XCTAssertNil(take(&t, 4, north: 160))
        XCTAssertEqual(take(&t, 5, north: 260), .off(.left))
        XCTAssertNil(take(&t, 8, north: 260))
        XCTAssertEqual(take(&t, 15, north: 260), .off(.left))  // again after 10 s
        XCTAssertNil(take(&t, 16, north: 150))                 // back inside, still near: headed right, no warning
        // Just clear of the warning isn't enough to say back: 20 m more.
        XCTAssertNil(take(&t, 17, north: 95))
        XCTAssertEqual(take(&t, 18, north: 50), .back)
        XCTAssertEqual(t.backAt, 18)
        XCTAssertEqual(take(&t, 19, north: 0, lon: -156.4501), .finished("Test"))
        XCTAssertNil(t.route)
        // Done with it: not picked up again this run.
        XCTAssertNil(take(&t, 20, north: 0, lon: -156.5))
    }

    /// Off course but closing on it well: keep going, not turn (Dustin
    /// 2026-12-23); moving away again: turn.
    func testKeepGoingWhileClosing() {
        var t = RouteTracker()
        t.quiet = 0
        XCTAssertEqual(take(&t, 1, north: 0, lon: -156.5), .picked("Test"))
        XCTAssertEqual(take(&t, 5, north: 400), .off(.left))
        XCTAssertNil(take(&t, 7, north: 396))                       // closing, but not 4 s of it yet
        guard case .returning(let eta)? = take(&t, 9, north: 392) else { return XCTFail("not returning") }
        XCTAssertEqual(eta, 96, accuracy: 2)                         // 192 m out at 2 m/s
        XCTAssertNil(take(&t, 10, north: 392))                       // a wobble: still keep going
        XCTAssertNotNil(t.backIn)
        XCTAssertEqual(take(&t, 16, north: 404), .off(.left))       // heading away: turn
        XCTAssertNil(t.backIn)
        XCTAssertEqual(RouteNow.spoken(.returning(99), nil), "Keep going, back on course in 2 minutes")
    }

    /// No two cues within 10 s (Dustin 2026-12-23); what was held back is
    /// said after, as fits then.
    func testTenSecondsBetweenCues() {
        var t = RouteTracker()
        XCTAssertEqual(take(&t, 1, north: 0, lon: -156.5), .picked("Test"))
        XCTAssertNil(take(&t, 3, north: 150))
        XCTAssertNil(take(&t, 5, north: 260))
        XCTAssertEqual(take(&t, 11, north: 260), .off(.left))
        XCTAssertNil(take(&t, 12, north: 150))
        XCTAssertNil(take(&t, 13, north: 50))
        XCTAssertEqual(take(&t, 21, north: 50), .back)
        XCTAssertNil(take(&t, 40, north: 50))
    }

    func testRoughFixesSayNothing() {
        var t = RouteTracker()
        XCTAssertNil(t.take(t: 0, lat: 21, lon: -156.5, accuracy: 40, speed: 5, course: 90, routes: routes))
        XCTAssertNil(t.route)
    }

    /// Fixes with no speed or course (a simulator's GPX) still pick up:
    /// both come from the last fix.
    func testPicksUpWithoutSpeedOrCourse() {
        var t = RouteTracker()
        XCTAssertNil(t.take(t: 0, lat: 21, lon: -156.5, accuracy: 5, speed: nil, course: nil, routes: routes))
        XCTAssertEqual(t.take(t: 1, lat: 21, lon: -156.4999, accuracy: 5, speed: nil, course: nil, routes: routes),
                       .picked("Test"))
    }

    func testScreen() {
        let g = Guidance(state: .on, side: .left, edgeMeters: 150, pos: 0, along: 0.5, back: 90)
        XCTAssertNil(RouteNow(name: "T", guidance: g).screen(at: 10))
        XCTAssertEqual(RouteNow(name: "T", guidance: g, backAt: 9).screen(at: 10), .on)
        var off = g
        off.state = .off
        XCTAssertEqual(RouteNow(name: "T", guidance: off).screen(at: 10), .off)
        XCTAssertEqual(RouteNow.spoken(.off(.left), off), "Off course, turn right")
        XCTAssertEqual(RouteNow.forVoice("Guiding on Pailolo Channel"), "Guiding on Pie-lo-lo Channel")
        // Near the left edge: veer right, and with no course the arrow leans right too.
        var near = g
        near.state = .near
        XCTAssertEqual(RouteNow(name: "T", guidance: near).headline, "Veer right")
        XCTAssertEqual(RouteNow(name: "T", guidance: near).turn(heading: nil), 45)
        XCTAssertEqual(RouteNow(name: "T", guidance: off).headline, "Turn right")
        XCTAssertEqual(RouteNow(name: "T", guidance: off, course: 270).turn(heading: nil), 180)  // back is 90
    }
}
