@testable import DwpFeed
import XCTest

final class WhosOutTests: XCTestCase {
    let kaa = Beach(name: "Ka'a", region: "Maui North Shore", lat: 20.89891, lon: -156.44946)
    let kanaha = Beach(name: "Kanaha", region: "Maui North Shore", lat: 20.90152, lon: -156.44048)
    let harbor = Beach(name: "Kahului Harbor", region: "Maui North Shore", lat: 20.89897, lon: -156.47459)
    var beaches: [Beach] { [kaa, kanaha, harbor] }

    func testBeachesShipWithThePackage() {
        XCTAssertTrue(Beach.all.contains { $0.name == "Maliko" })
    }

    func testPlaces() {
        // Just off Ka'a heading west (downwind on the north shore).
        let p = Beach.describe(lat: 20.9005, lon: -156.4500, course: 270, moving: true, beaches: beaches)
        XCTAssertEqual(p.here, "passing Ka'a")
        XCTAssertEqual(p.toward, "Kahului Harbor")
        XCTAssertEqual(Beach.describe(lat: 20.9005, lon: -156.4500, course: nil, moving: false, beaches: beaches).here,
                       "at Ka'a")
        XCTAssertEqual(Beach.describe(lat: 20.92, lon: -156.46, course: nil, moving: true, beaches: beaches).here,
                       "2.6 km NNW of Ka'a")
        XCTAssertEqual(Beach.finished(lat: 20.9005, lon: -156.4500, quiet: false, beaches: beaches), "Landed at Ka'a")
        XCTAssertEqual(Beach.finished(lat: 20.92, lon: -156.46, quiet: true, beaches: beaches), "Last seen 2.6 km NNW of Ka'a")
        XCTAssertEqual(Beach.finished(lat: 20.92, lon: -156.46, quiet: false, beaches: beaches), "Ended 2.6 km NNW of Ka'a")
    }

    func testBoardMergesPollsAndDropsRidersGone() throws {
        var b = OutBoard()
        let first = """
        {"now": 1000, "riders": [
          {"rider": "walter", "session": "S1", "spot": "maliko", "started": 400, "last": 990, "ended": null,
           "points": [[970, 20.9005, -156.4480, null, 140], [980, 20.9005, -156.4490, 7.0, 150],
                      [990, 20.9005, -156.4500, 7.2, 152]]},
          {"rider": "dustin", "session": "S2", "spot": null, "started": 500, "last": 995, "ended": null,
           "points": [[995, 20.95, -156.40, 3.0, null]]}]}
        """
        b.take(try JSONDecoder().decode(LiveFeed.self, from: Data(first.utf8)))
        XCTAssertEqual(b.after, 995)
        let rows = b.rows(from: (20.91, -156.44), now: 1000, me: "dustin", beaches: beaches)
        XCTAssertEqual(rows.map(\.rider), ["walter"])
        let w = rows[0]
        XCTAssertEqual(w.place, "passing Ka'a")
        XCTAssertEqual(w.toward, "Kahului Harbor")
        XCTAssertEqual(w.hr, 152)
        XCTAssertEqual(w.age, 10)
        XCTAssertEqual(w.minutesOut, 9)
        XCTAssertEqual(w.bearing!, 225, accuracy: 25)  // south-west of here
        XCTAssertEqual(w.meters!, 1500, accuracy: 300)

        let second = """
        {"now": 1010, "riders": [
          {"rider": "walter", "session": "S1", "started": 400, "last": 1000, "ended": 1009,
           "points": [[1000, 20.9005, -156.4510, 6.0, 150]]}]}
        """
        b.take(try JSONDecoder().decode(LiveFeed.self, from: Data(second.utf8)))
        XCTAssertEqual(b.riders.count, 1)
        XCTAssertEqual(b.riders[0].recent.count, 4)
        XCTAssertTrue(b.rows(from: nil, now: 1010, me: nil, beaches: beaches)[0].ended)
    }

    func testHelpComesFirstAndMessagesShow() throws {
        var b = OutBoard()
        let feed = """
        {"now": 1000, "riders": [
          {"rider": "jeff", "session": "S1", "started": 400, "last": 990, "ended": null,
           "points": [[990, 20.9005, -156.4500, 7.2, 152]],
           "message": {"id": "m1", "t": 980, "text": "Going to be a while", "urgent": false}},
          {"rider": "walter", "session": "S2", "started": 400, "last": 300, "ended": null,
           "points": [[300, 20.95, -156.40, 0.0, null]],
           "message": {"id": "m2", "t": 300, "text": "Need help", "urgent": true}}]}
        """
        b.take(try JSONDecoder().decode(LiveFeed.self, from: Data(feed.utf8)))
        let rows = b.rows(from: (20.9005, -156.4500), now: 1000, me: nil, beaches: beaches)
        XCTAssertEqual(rows.map(\.rider), ["walter", "jeff"])  // walter is further, but asking for help
        XCTAssertTrue(rows[0].needsHelp)
        XCTAssertEqual(rows[1].message?.text, "Going to be a while")
        var trails = LiveTrails()
        trails.take(try JSONDecoder().decode(LiveFeed.self, from: Data(feed.utf8)), full: true)
        XCTAssertEqual(trails.shown.map(\.rider), ["walter", "jeff"])
    }

    func testQuickMessagesInTheBatch() throws {
        XCTAssertEqual(QuickMessage.clean("  Back\nsoon  "), "Backsoon")
        XCTAssertEqual(QuickMessage.clean(String(repeating: "x", count: 50)).count, QuickMessage.maxLength)
        // only control characters go: the joiner inside an emoji stays (dwp #227)
        XCTAssertEqual(QuickMessage.clean("On my way 👨\u{200D}👩\u{200D}👧\u{7F}"), "On my way 👨\u{200D}👩\u{200D}👧")
        let none = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                     ended: false))
        XCTAssertFalse(String(decoding: none, as: UTF8.self).contains("messages"))
        let m = LiveMessage(id: "m1", t: 5, text: "Heading in", urgent: false)
        let one = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                    ended: false, messages: [m]))
        XCTAssertEqual(try JSONDecoder().decode(LiveBody.self, from: one).messages, [m])
        XCTAssertEqual(QuickMessage.starting.filter(\.urgent).map(\.text), ["Need help"])
    }

    func testGearAndDestinationInTheBatch() throws {
        let d = Destination(name: "Kanaha", lat: 20.9, lon: -156.44)
        let body = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                     ended: false, foil: "ART 999", destination: d))
        let obj = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        XCTAssertEqual(obj["foil"] as? String, "ART 999")
        XCTAssertTrue(obj["board"] is NSNull)  // sent as null: the server keeps what's latest
        XCTAssertEqual((obj["destination"] as? [String: Any])?["name"] as? String, "Kanaha")
        let none = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [], ended: false))) as! [String: Any]
        XCTAssertTrue(none["destination"] is NSNull)  // taken back: cleared on the server
    }

    func testRouteInTheBatch() throws {
        func sent(_ r: LiveRoute??) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(
                LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [], ended: false, route: r))) as! [String: Any]
        }
        let off = RouteNow(name: "Pailolo Channel",
                           guidance: Guidance(state: .off, side: .left, edgeMeters: 230.44, pos: -1.2, along: 0.3, back: 90))
        let r = try sent(LiveRoute.field(picked: "pailolo", now: off))["route"] as? [String: Any]
        XCTAssertEqual(r?["state"] as? String, "off")
        XCTAssertEqual(r?["side"] as? String, "left")
        XCTAssertEqual(r?["edge_m"] as? Double, 230.4)
        XCTAssertTrue(try sent(LiveRoute.field(picked: nil, now: off))["route"] is NSNull)  // none picked: cleared
        XCTAssertNil(try sent(LiveRoute.field(picked: "pailolo", now: nil))["route"])        // no guidance yet: left out
    }

    func testPinsInTheBatch() throws {
        func sent(_ pins: [Pin]) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(
                LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [], ended: false, pins: pins))) as! [String: Any]
        }
        XCTAssertNil(try sent([])["pins"])  // none: left out
        let pins = try sent([Pin(t: 5), Pin(t: 9, name: "📤 Sent: Heading in")])["pins"] as? [[String: Any]]
        XCTAssertEqual(pins?.map { $0["t"] as? Double }, [5, 9])
        XCTAssertEqual(pins?.last?["name"] as? String, "📤 Sent: Heading in")
    }

    func testFinishedRunsAndEta() throws {
        let feed = """
        {"now": 5000, "riders": [
          {"rider": "walter", "session": "S1", "started": 400, "last": 1000, "ended": null, "state": "quiet",
           "points": [[1000, 20.92, -156.46, 0, null]], "replay": null},
          {"rider": "jeff", "session": "S2", "started": 4000, "last": 4990, "ended": null, "state": "live",
           "foil": "Orca 685", "destination": {"name": "Kanaha", "lat": 20.90152, "lon": -156.44048},
           "eta": {"km": 3.2, "kmh": 7.7, "minutes": 25},
           "points": [[4990, 20.93, -156.47, 2, null]], "replay": null}]}
        """
        var b = OutBoard()
        b.take(try JSONDecoder().decode(LiveFeed.self, from: Data(feed.utf8)))
        let rows = b.rows(from: nil, now: 5000, me: nil, beaches: beaches)
        XCTAssertEqual(rows.map(\.rider), ["jeff", "walter"])
        XCTAssertEqual(rows[0].heading, "→ Kanaha · 3.2 km · 25 min")
        XCTAssertEqual(rows[0].foil, "Orca 685")
        XCTAssertTrue(rows[1].ended)
        XCTAssertEqual(rows[1].place, "Last seen 2.6 km NNW of Ka'a")
        XCTAssertNil(rows[1].heading)
    }

    func testReplaysAreMarkedAndListedLast() throws {
        let feed = """
        {"now": 1000, "riders": [
          {"rider": "dustin", "session": "R1", "started": 900, "last": 990, "ended": null,
           "replay": {"of": "S0", "started": 500}, "points": [[990, 20.9, -156.45, 5.0, null]]},
          {"rider": "walter", "session": "S1", "started": 900, "last": 990, "ended": null,
           "points": [[990, 20.95, -156.5, 5.0, null]]}]}
        """
        var b = OutBoard()
        b.take(try JSONDecoder().decode(LiveFeed.self, from: Data(feed.utf8)))
        let rows = b.rows(from: (20.9, -156.45), now: 1000, me: nil, beaches: [])
        XCTAssertEqual(rows.map(\.rider), ["walter", "dustin"])  // dustin is nearer, but a replay
        XCTAssertNil(rows[0].replayOf)
        XCTAssertEqual(rows[1].replayOf, 500)
    }

    func testDistanceText() {
        XCTAssertTrue(Geo.distance(642) == ("640", "m"))
        XCTAssertTrue(Geo.distance(1834) == ("1.8", "km"))
        XCTAssertEqual(Geo.bearing(20, -156, 21, -156), 0, accuracy: 0.01)
    }
}

final class LiveTrailsTests: XCTestCase {
    func feed(_ json: String) throws -> LiveFeed { try JSONDecoder().decode(LiveFeed.self, from: Data(json.utf8)) }

    func testMergesBreaksAtGapsAndDrops() throws {
        var t = LiveTrails()
        t.take(try feed("""
        {"now": 1000, "riders": [{"rider": "walter", "session": "S1", "spot": "maliko", "started": 400,
          "points": [[900, 20.90, -156.40, 5.0, 140], [901, 20.90, -156.4001, 6.0, 141], [902, 20.90, -156.4002, 5.0, null]]}]}
        """), full: true)
        XCTAssertEqual(t.after, 902)
        // A resend of 902 and a point after a long gap.
        t.take(try feed("""
        {"now": 1100, "riders": [{"rider": "walter", "session": "S1", "spot": "maliko", "started": 400,
          "points": [[902, 20.90, -156.4002, 5.0, null], [990, 20.91, -156.41, 7.0, 150], [991, 20.91, -156.4101, 7.5, 151]]}]}
        """), full: false)
        let w = try XCTUnwrap(t.riders["walter"])
        XCTAssertEqual(w.points.map(\.t), [900, 901, 902, 990, 991])
        XCTAssertEqual(w.lines.map(\.count), [3, 2])
        let st = try XCTUnwrap(w.stats(now: 1000))
        XCTAssertEqual(st.speed, 7.5)
        XCTAssertEqual(st.max5, 7.5)
        XCTAssertEqual(st.hr, 151)
        XCTAssertEqual(st.seconds, 91)
        // A full poll without walter: gone.
        t.take(try feed(#"{"now": 1200, "riders": []}"#), full: true)
        XCTAssertTrue(t.shown.isEmpty)
    }
}

extension LiveTrailsTests {
    func testSpeedSeriesAveragesAndDropsJumps() {
        var t = LiveTrails.Trail(rider: "walter", session: "S", isReplay: false)
        t.points = [
            .init(t: 100, lat: 20.9, lon: -156.4, spd: 4, hr: nil),
            .init(t: 105, lat: 20.9, lon: -156.4, spd: 6, hr: nil),
            .init(t: 111, lat: 20.9, lon: -156.4, spd: 8, hr: nil),
            .init(t: 115, lat: 20.9, lon: -156.4, spd: 90, hr: nil),
        ]
        let s = t.speedSeries(step: 10)
        XCTAssertEqual(s.map { $0.t }, [100, 110])
        XCTAssertEqual(s.map { $0.v }, [5, 8])
    }
}

extension LiveTrailsTests {
    func testPlaceAlongTheCoast() {
        let kaa = Beach(name: "Ka'a", region: "Maui North Shore", lat: 20.89891, lon: -156.44946)
        let harbor = Beach(name: "Kahului Harbor", region: "Maui North Shore", lat: 20.89897, lon: -156.47459)
        var t = LiveTrails.Trail(rider: "walter", session: "S", isReplay: false)
        t.points = [.init(t: 0, lat: 20.9005, lon: -156.4490, spd: 6, hr: nil),
                    .init(t: 10, lat: 20.9005, lon: -156.4500, spd: 6, hr: nil)]  // heading west, off Ka'a
        XCTAssertEqual(t.place(speed: 6, beaches: [kaa, harbor]), "passing Ka'a, toward Kahului Harbor")
        t.ended = 20
        XCTAssertEqual(t.place(speed: 6, beaches: [kaa, harbor]), "Landed at Ka'a")
    }

    func testDownwindPickAndMemory() {
        let kaa = Beach(name: "Ka'a", region: "Maui North Shore", lat: 20.89891, lon: -156.44946)
        let kanaha = Beach(name: "Kanaha", region: "Maui North Shore", lat: 20.90152, lon: -156.44048)
        let harbor = Beach(name: "Kahului Harbor", region: "Maui North Shore", lat: 20.89897, lon: -156.47459)
        // Heading west along the shore east of Kanaha: Kanaha is the one ahead.
        let fixes = (0...60).map { Fix(t: Double($0), lat: 20.905, lon: -156.415 - Double($0) * 1e-4) }
        let c = Beach.course(fixes)
        XCTAssertEqual(c ?? 0, 270, accuracy: 2)
        let here = (lat: 20.905, lon: -156.421)
        XCTAssertEqual(Beach.downwind(near: here, toward: c, beaches: [kaa, kanaha, harbor])?.name, "Kanaha")
        XCTAssertEqual(Beach.downwind(near: (20.9, -156.444), toward: c, beaches: [kaa, kanaha, harbor])?.name, "Ka'a")
        XCTAssertNil(Beach.course(Array(fixes.prefix(3))))  // hasn't gone 50 m
        XCTAssertEqual(Beach.toward(course: nil, windFrom: 70), 250)
        let d = UserDefaults(suiteName: "dest-test")!
        d.removePersistentDomain(forName: "dest-test")
        XCTAssertEqual(DestinationMemory.start(Fix(t: 0, lat: 20.905, lon: -156.43), beaches: [kaa, kanaha]), "Kanaha")
        XCTAssertNil(DestinationMemory.start(fixes[0], beaches: [kaa, kanaha]))  // over 2 km from any
        DestinationMemory.set(Destination(kaa), for: "Kanaha", defaults: d)
        XCTAssertEqual(DestinationMemory.get("Kanaha", defaults: d)?.name, "Ka'a")
        DestinationMemory.set(nil, for: "Kanaha", defaults: d)
        XCTAssertNil(DestinationMemory.get("Kanaha", defaults: d))
        // A newer run from there wins over an older pick, and a newer pick over it.
        DestinationMemory.setHistory(["Kanaha": Trip(to: Destination(harbor), t: 4e9)], defaults: d)
        XCTAssertEqual(DestinationMemory.get("Kanaha", defaults: d)?.name, "Kahului Harbor")
        DestinationMemory.set(Destination(kaa), for: "Kanaha", defaults: d, now: 5e9)
        XCTAssertEqual(DestinationMemory.get("Kanaha", defaults: d)?.name, "Ka'a")
        let g = Gear.from(csv: "ts,foil,board,start_beach,end_beach,end_lat,end_lon\n1,F,B,Ohukai Rd,Wailea,20.68,-156.44\n3,F,B,Ohukai Rd,Maluaka,20.64,-156.44\n")
        XCTAssertEqual(g.trips?["Ohukai Rd"]?.to?.name, "Maluaka")
    }

    func testEscortsKeptApart() throws {
        let json = """
        {"now": 1000, "riders": [], "escorts": [{"name": "swift-honu", "session": "E1", "icon": "🚤",
          "label": null, "for": ["dustin"], "last": 990, "points": [[980, 20.9, -156.45, 2.0], [990, 20.901, -156.45, 2.0]]}]}
        """
        let feed = try JSONDecoder().decode(LiveFeed.self, from: Data(json.utf8))
        var b = OutBoard()
        b.take(feed)
        XCTAssertEqual(b.riders.count, 0)
        XCTAssertEqual(b.escorts.map(\.at.t), [990])
        XCTAssertEqual(b.after, 990)
        let rows = b.escortRows(from: (20.9, -156.45), now: 1000)
        XCTAssertEqual(rows.first?.escort.title, "Escort · swift-honu")
        XCTAssertEqual(rows.first?.escort.with, "with dustin")
        XCTAssertEqual(rows.first?.escort.icon, "🚤")
        XCTAssertEqual(rows.first?.age, 10)
        // Nothing new for it in the next poll: kept where it was.
        var e = feed.escorts![0]
        e.points = []
        b.take(LiveFeed(now: 1010, riders: [], escorts: [e]))
        XCTAssertEqual(b.escorts.map(\.at.t), [990])
        var t = LiveTrails()
        t.take(feed, full: true)
        XCTAssertEqual(t.escortsShown.first?.points.count, 2)
        t.take(LiveFeed(now: 1010, riders: [], escorts: []), full: false)
        XCTAssertTrue(t.escortsShown.isEmpty)
    }
}
