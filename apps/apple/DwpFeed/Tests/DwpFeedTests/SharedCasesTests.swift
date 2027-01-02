@testable import DwpFeed
import Foundation
import XCTest

/// testcases/ at the top of the repo (dwp #151): the cases db/run-stats.sql,
/// the web and the Android feed run too, so the copies of each rule can't
/// drift apart. Read from the checkout, since SwiftPM resources must live
/// inside the target.
final class SharedCasesTests: XCTestCase {
    func testcase(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("testcases/\(name)"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testUnits() throws {
        let doc = try testcase("units.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Any])
        XCTAssertEqual(rule["choices"] as? [String: [String]], Units.choices)
        XCTAssertEqual(rule["defaults"] as? [String: String], Units.defaults)
        XCTAssertEqual(rule["wind_per_kn"] as? [String: Double], Units.windPerKn)
        XCTAssertEqual(rule["speed_per_kmh"] as? [String: Double], Units.speedPerKmh)
        XCTAssertEqual(rule["distance_unit_m"] as? [String: Double], Units.distanceUnitM)
        XCTAssertEqual(rule["height_per_ft"] as? [String: Double], Units.heightPerFt)
        XCTAssertEqual(rule["labels"] as? [String: [String: String]], Units.labels)
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let u = Units.from(c["prefs"] as! [String: String])
            let input = (c["input"] as! [Any]).map { ($0 as? NSNumber)?.doubleValue }
            let got: String
            switch c["fn"] as! String {
            case "wind": got = u.wind(input[0]!, input[1]!, input[2])
            case "windValue": got = u.windValue(input[0]!)
            case "speed": got = u.speed(input[0]!)
            case "distance": got = u.distance(input[0]!)
            case "distanceRough": got = u.distanceRough(input[0]!)
            case "pace": got = u.pace(input[0]!)
            case "temperature": got = u.temperature(input[0]!)
            case "height": got = u.height(input[0]!)
            case "clock": got = u.clock(input[0]!)
            case "date": got = u.date(input[0]!)
            default: XCTFail("\(name): no \(c["fn"]!)"); continue
            }
            XCTAssertEqual(got, c["expect"] as! String, name)
        }
    }

    func testFoilIslands() throws {
        let doc = try testcase("foil-islands.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["foil_kmh"]! / 3.6, FoilIslands.foiling, accuracy: 1e-9)
        XCTAssertEqual(rule["bridge_s"], FoilIslands.bridge)
        XCTAssertEqual(rule["paddle_up_s"], FoilIslands.paddleUp)
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let points = c["points"] as! [[Double]]
            let expect = c["expect"] as! [String: Any]
            var f = FoilIslands()
            for p in points { f.add(t: p[0], v: p[1] / 3.6, meters: p[2]) }
            XCTAssertEqual(f.meters, (expect["foil_m"] as! NSNumber).doubleValue, accuracy: 1e-6, name)
            XCTAssertEqual(f.paddleUps, (expect["paddle_ups"] as! NSNumber).intValue, name)
        }
    }

    func testWindAt() throws {
        let doc = try testcase("wind-at.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["max_gap_s"], StationWind.maxGap)
        XCTAssertEqual(rule["held_exact_s"], StationWind.heldExact)
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let wind = (doc["readings"] as! [[Any]]).map {
            WindReading(t: num($0[0])!, wavg: num($0[1]), wgust: num($0[2]), wlull: num($0[3]), wdir: num($0[4]))
        }
        for c in doc["cases"] as! [[String: Any]] {
            let name = c["name"] as! String
            let got = StationWind.at(num(c["t"])!, in: wind)
            guard let e = c["expect"] as? [String: Any] else {
                XCTAssertNil(got, name)
                continue
            }
            let w = try XCTUnwrap(got, name)
            for (k, v) in [("wavg", w.wavg), ("wgust", w.wgust), ("wlull", w.wlull), ("wdir", w.wdir)] {
                if let x = num(e[k]) {
                    XCTAssertEqual(try XCTUnwrap(v, "\(name): \(k)"), x, accuracy: 1e-6, "\(name): \(k)")
                } else {
                    XCTAssertNil(v, "\(name): \(k)")
                }
            }
            XCTAssertEqual(w.approx, e["approx"] as? Bool, name)
        }
    }

    func testLandDistance() throws {
        let doc = try testcase("land-distance.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["kx_m_per_deg"], Land.kx)
        XCTAssertEqual(rule["ky_m_per_deg"], Land.ky)
        let tol = rule["tolerance_m"]!
        let land = Land(rings: try XCTUnwrap(doc["rings"] as? [[[Double]]]))
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let e = c["expect"] as! [String: Any]
            let got = try XCTUnwrap(land.nearest(lat: c["lat"] as! Double, lon: c["lon"] as! Double), name)
            XCTAssertEqual(got.meters, (e["meters"] as! NSNumber).doubleValue, accuracy: tol, name)
            if let b = e["bearing"] as? NSNumber {
                XCTAssertEqual(try XCTUnwrap(got.bearing, name), b.doubleValue, accuracy: 0.1, name)
            } else {
                XCTAssertNil(got.bearing, name)
            }
        }
    }

    func testBeachLand() throws {
        let doc = try testcase("beach-land.json")
        XCTAssertEqual((doc["rule"] as? [String: Double])?["shore_m"], BeachLand.shore)
        let land = try XCTUnwrap(BeachLand.decode(try JSONSerialization.data(withJSONObject: doc["data"]!)))
        for c in doc["cases"] as! [[String: Any]] {
            let name = c["name"] as! String
            let e = c["expect"] as! [Any]
            let beach = e[1] as? String ?? ""
            let want: BeachLand.Place
            switch e[0] as! String {
            case "land": want = .land(beach)
            case "water": want = .water(beach)
            case "shore": want = .shore(beach)
            default: want = .away
            }
            let lat = (c["lat"] as! NSNumber).doubleValue, lon = (c["lon"] as! NSNumber).doubleValue
            XCTAssertEqual(land.place(lat: lat, lon: lon), want, name)
        }
    }

    func testRouteGuide() throws {
        let doc = try testcase("route-guide.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["warn_m"], RouteGuide.defaultWarn)
        XCTAssertEqual(rule["pickup_m"], RouteGuide.defaultPickup)
        XCTAssertEqual(rule["heading_deg"], RouteGuide.headingDeg)
        let route = try JSONDecoder().decode(Routes.Route.self,
                                             from: JSONSerialization.data(withJSONObject: doc["route"]!))
        let cases = try XCTUnwrap(doc["guide"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let e = c["expect"] as! [String: Any]
            let g = try XCTUnwrap(RouteGuide.guide(route, lat: (c["lat"] as! NSNumber).doubleValue,
                                                   lon: (c["lon"] as! NSNumber).doubleValue), name)
            XCTAssertEqual(g.state.rawValue, e["state"] as? String, name)
            XCTAssertEqual(g.side.rawValue, e["side"] as? String, name)
            XCTAssertEqual(g.edgeMeters, (e["edge_m"] as! NSNumber).doubleValue, accuracy: 1, name)
            XCTAssertEqual(g.pos, (e["pos"] as! NSNumber).doubleValue, accuracy: 0.01, name)
            XCTAssertEqual(g.along, (e["along"] as! NSNumber).doubleValue, accuracy: 0.01, name)
            var d = (g.back - (e["back"] as! NSNumber).doubleValue).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            XCTAssertLessThan(abs(d), 1, name)
        }
        for c in doc["picks_up"] as! [[String: Any]] {
            let name = c["name"] as! String
            XCTAssertEqual(RouteGuide.picksUp(route, lat: (c["lat"] as! NSNumber).doubleValue,
                                              lon: (c["lon"] as! NSNumber).doubleValue,
                                              course: (c["course"] as? NSNumber)?.doubleValue),
                           c["expect"] as? Bool, name)
        }
    }

    func testEscortHints() throws {
        let doc = try testcase("escort-hints.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Any])
        XCTAssertEqual((rule["shown_s"] as! NSNumber).doubleValue, HintTracker.shown)
        XCTAssertEqual((rule["screen_s"] as! NSNumber).doubleValue, HintTracker.screen)
        XCTAssertEqual((rule["arrived_m"] as! NSNumber).doubleValue, HintTracker.arrived)
        XCTAssertEqual((rule["hazard_near_m"] as! NSNumber).doubleValue, HintTracker.hazardNear)
        XCTAssertEqual(rule["kinds"] as? [String], EscortHint.Kind.allCases.map(\.rawValue))
        let escorts = try JSONDecoder().decode([LiveFeed.Escort].self,
                                               from: JSONSerialization.data(withJSONObject: doc["escorts"]!))
        for c in doc["for_me"] as! [[String: Any]] {
            XCTAssertEqual(HintTracker.forMe(escorts, me: c["me"] as? String).map(\.id),
                           c["expect"] as? [String], c["me"] as! String)
        }
        let tr = doc["tracker"] as! [String: Any]
        var tracker = HintTracker()
        for (i, step) in (tr["steps"] as! [[String: Any]]).enumerated() {
            if let now = step["take"] as? NSNumber {
                let fresh = tracker.take(escorts, me: tr["me"] as? String, now: now.doubleValue)
                XCTAssertEqual(fresh?.id, step["expect_new"] as? String, "step \(i)")
            } else if let id = step["dismiss"] as? String {
                tracker.dismiss(id)
            } else {
                let n = tracker.now(t: (step["t"] as! NSNumber).doubleValue, lat: (step["lat"] as! NSNumber).doubleValue,
                                    lon: (step["lon"] as! NSNumber).doubleValue)
                guard let e = step["expect"] as? [String: Any] else {
                    XCTAssertNil(n, "step \(i)")
                    continue
                }
                let got = try XCTUnwrap(n, "step \(i)")
                XCTAssertEqual(got.hint.id, e["id"] as? String, "step \(i)")
                XCTAssertEqual(got.full, e["full"] as? Bool, "step \(i)")
                XCTAssertEqual(try XCTUnwrap(got.meters), (e["meters"] as! NSNumber).doubleValue, accuracy: 5, "step \(i)")
            }
        }
        XCTAssertEqual((rule["again_s"] as! NSNumber).doubleValue, HintTracker.again)
        XCTAssertEqual((rule["nag_s"] as! NSNumber).doubleValue, HintTracker.nag)
        // messages (#171): what to cue, and acknowledgements
        let ta = doc["tracker_ack"] as! [String: Any]
        var acking = HintTracker()
        for (i, step) in (ta["steps"] as! [[String: Any]]).enumerated() {
            if let now = step["take"] as? NSNumber {
                let fresh = acking.take(escorts, me: ta["me"] as? String, now: now.doubleValue)
                XCTAssertEqual(fresh?.id, step["expect_new"] as? String, "ack step \(i)")
            } else if let id = step["dismiss"] as? String {
                acking.dismiss(id)
                XCTAssertEqual(acking.acks, step["expect_acks"] as? [String], "ack step \(i)")
            } else {
                let n = acking.due(t: (step["due"] as! NSNumber).doubleValue, lat: (step["lat"] as! NSNumber).doubleValue,
                                   lon: (step["lon"] as! NSNumber).doubleValue)
                guard let e = step["expect"] as? [String: Any] else {
                    XCTAssertNil(n, "ack step \(i)")
                    continue
                }
                XCTAssertEqual(n?.hint.id, e["id"] as? String, "ack step \(i)")
                XCTAssertEqual(n?.reminder, e["reminder"] as? Bool, "ack step \(i)")
            }
        }
        // repeats, and what goes back to the escort
        XCTAssertEqual((rule["repeat_window_s"] as! NSNumber).doubleValue, EscortHint.repeatWindow)
        let tp = doc["tracker_repeat"] as! [String: Any]
        let all = tp["hints"] as! [[String: Any]]
        var rep = HintTracker()
        for (i, step) in (tp["steps"] as! [[String: Any]]).enumerated() {
            if let now = step["take"] as? NSNumber {
                let ids = step["hints"] as! [String]
                var e = tp["escort"] as! [String: Any]
                e["hints"] = all.filter { ids.contains($0["id"] as! String) }
                let es = try JSONDecoder().decode([LiveFeed.Escort].self, from: JSONSerialization.data(withJSONObject: [e]))
                let fresh = rep.take(es, me: tp["me"] as? String, now: now.doubleValue)
                XCTAssertEqual(fresh?.id, step["expect_new"] as? String, "repeat step \(i)")
                if let a = step["expect_arrived"] as? [String] { XCTAssertEqual(rep.arrived.map(\.hint.id), a, "repeat step \(i) arrived") }
            } else if let id = step["dismiss"] as? String {
                rep.dismiss(id)
            } else if let ids = step["told"] as? [String] {
                rep.told(ids)
            } else {
                let n = rep.now(t: (step["t"] as! NSNumber).doubleValue, lat: (step["lat"] as! NSNumber).doubleValue,
                                lon: (step["lon"] as! NSNumber).doubleValue)
                XCTAssertEqual(n?.hint.id, step["expect"] as? String, "repeat step \(i)")
            }
            if let a = step["expect_acks"] as? [String] { XCTAssertEqual(rep.acks, a, "repeat step \(i) acks") }
            if let g = step["expect_got"] as? [String] { XCTAssertEqual(rep.got, g, "repeat step \(i) got") }
        }
        // places on the guidance page (Dustin 2026-12-24)
        XCTAssertEqual((rule["look_ahead_m"] as! NSNumber).doubleValue, HintTracker.lookAhead)
        XCTAssertEqual((rule["clearance_m"] as! NSNumber).doubleValue, HintTracker.clearance)
        XCTAssertEqual((rule["inside_m"] as! NSNumber).doubleValue, HintTracker.inside)
        XCTAssertEqual((rule["straight_deg"] as! NSNumber).doubleValue, HintTracker.straight)
        XCTAssertEqual((rule["turn_deg"] as! NSNumber).doubleValue, HintTracker.turnDeg)
        XCTAssertEqual((rule["turn_hold_deg"] as! NSNumber).doubleValue, HintTracker.turnHold)
        XCTAssertEqual((rule["go_again_s"] as! NSNumber).doubleValue, HintTracker.goAgain)
        XCTAssertEqual((rule["ahead_again_s"] as! NSNumber).doubleValue, HintTracker.aheadAgain)
        XCTAssertEqual((rule["inside_again_s"] as! NSNumber).doubleValue, HintTracker.insideAgain)
        XCTAssertEqual((rule["quiet_s"] as! NSNumber).doubleValue, HintTracker.quiet)
        XCTAssertEqual((rule["end_shows_s"] as! NSNumber).doubleValue, HintTracker.endShows)
        XCTAssertEqual((rule["max_accuracy_m"] as! NSNumber).doubleValue, RouteTracker.maxAccuracy)
        XCTAssertEqual((rule["stale_s"] as! NSNumber).doubleValue, HintTracker.stale)
        for c in doc["position_age"] as! [[Any]] {
            let a = (c[0] as! NSNumber).doubleValue
            XCTAssertEqual(HintTracker.old(a, spoken: false), c[1] as? String, "position age \(a)")
            XCTAssertEqual(HintTracker.old(a, spoken: true), c[2] as? String, "position age \(a)")
        }
        let pg = doc["place_guide"] as! [String: Any]
        let pes = try JSONDecoder().decode([LiveFeed.Escort].self, from: JSONSerialization.data(withJSONObject: [pg["escort"]!]))
        var places = HintTracker()
        for (i, step) in (pg["steps"] as! [[String: Any]]).enumerated() {
            if let now = step["take"] as? NSNumber {
                XCTAssertEqual(places.take(pes, me: pg["me"] as? String, now: now.doubleValue)?.id,
                               step["expect_new"] as? String, "place step \(i)")
            } else if let id = step["dismiss"] as? String {
                places.dismiss(id)
            } else if let t = step["guide"] as? NSNumber {
                let g = places.guide(t: t.doubleValue, lat: (step["lat"] as! NSNumber).doubleValue,
                                     lon: (step["lon"] as! NSNumber).doubleValue, course: (step["course"] as? NSNumber)?.doubleValue,
                                     accuracy: (step["accuracy"] as? NSNumber)?.doubleValue)
                if let e = step["expect"] as? [String: Any] {
                    let g = try XCTUnwrap(g, "place step \(i)")
                    XCTAssertEqual(g.hint.id, e["id"] as? String, "place step \(i)")
                    XCTAssertEqual(g.state.rawValue, e["state"] as? String, "place step \(i)")
                    XCTAssertEqual(g.steer?.rawValue, e["steer"] as? String, "place step \(i)")
                    XCTAssertEqual(g.headline, e["headline"] as? String, "place step \(i)")
                } else {
                    XCTAssertNil(g, "place step \(i)")
                }
                if let s = step["say"] as? [String: Any] {
                    let said = try XCTUnwrap(places.say, "place step \(i) say")
                    XCTAssertEqual(said.hint.id, s["id"] as? String, "place step \(i) say")
                    XCTAssertEqual(said.cue?.rawValue, s["cue"] as? String, "place step \(i) say")
                    XCTAssertEqual(said.spoken, s["spoken"] as? String, "place step \(i) say")
                } else {
                    XCTAssertNil(places.say, "place step \(i) say")
                }
            } else {
                let n = places.now(t: (step["t"] as! NSNumber).doubleValue, lat: (step["lat"] as! NSNumber).doubleValue,
                                   lon: (step["lon"] as! NSNumber).doubleValue, accuracy: (step["accuracy"] as? NSNumber)?.doubleValue)
                let e = step["expect"] as! [String: Any]
                XCTAssertEqual(n?.hint.id, e["id"] as? String, "place step \(i)")
                XCTAssertEqual(n?.full, e["full"] as? Bool, "place step \(i)")
                XCTAssertEqual(try XCTUnwrap(n?.meters), (e["meters"] as! NSNumber).doubleValue, accuracy: 5, "place step \(i)")
            }
        }
        for (i, c) in (doc["receipts"] as! [[String: Any]]).enumerated() {
            let h = try JSONDecoder().decode(EscortHint.self, from: JSONSerialization.data(withJSONObject: c["hint"]!))
            let got = h.receipts(targets: c["targets"] as! [String], through: c["through"] as! Bool)
            let want = (c["expect"] as! [[Any]]).map { r in
                HintReceipt(rider: r[0] as! String, state: HintReceipt.State(rawValue: r[1] as! String)!,
                            after: (r[2] as? NSNumber)?.doubleValue)
            }
            XCTAssertEqual(got, want, "receipts \(i)")
        }
    }

    func testRunFilters() throws {
        let doc = try testcase("run-filters.json")
        let runs = RunList.from(csv: doc["runs_csv"] as! String)
        func filter(_ c: [String: Any]) -> RunFilter {
            var picks: [RunFacet: String] = [:]
            for (k, v) in c["picks"] as? [String: String] ?? [:] { picks[RunFacet(rawValue: k)!] = v }
            return RunFilter(query: c["query"] as? String ?? "", picks: picks)
        }
        for c in doc["cases"] as! [[String: Any]] {
            XCTAssertEqual(filter(c).apply(runs).map(\.id), c["ids"] as? [String], c["name"] as? String ?? "")
        }
        for c in doc["options"] as! [[String: Any]] {
            let got = filter(c).options(RunFacet(rawValue: c["facet"] as! String)!, in: runs)
            let want = (c["expect"] as! [[Any]]).map { "\($0[0])=\(($0[1] as! NSNumber).intValue)" }
            XCTAssertEqual(got.map { "\($0.value)=\($0.count)" }, want, c["name"] as? String ?? "")
        }
    }

    func testDestinationOverride() throws {
        let doc = try testcase("destination-override.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["window_s"], DestinationOverrides.window)
        XCTAssertEqual(rule["min_span_s"], DestinationOverrides.minSpan)
        XCTAssertEqual(rule["closing_ms"], DestinationOverrides.closing)
        XCTAssertEqual(rule["keep_s"], DestinationOverrides.keep)
        let now = (doc["now"] as! NSNumber).doubleValue
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        func decode<T: Decodable>(_ type: T.Type, _ v: Any?) throws -> T? {
            guard let v, !(v is NSNull) else { return nil }
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed))
        }
        for c in cases {
            let name = c["name"] as! String
            let s = c["session"] as! [String: Any]
            let rider = s["rider"] as! String
            var t = LiveTrails.Trail(rider: rider, session: s["session"] as! String, isReplay: false)
            t.state = s["state"] as? String
            t.ridersDestination = try decode(Destination.self, s["destination"])
            t.ridersEta = try decode(LiveFeed.Eta.self, s["eta"])
            t.points = (c["points"] as! [[Double]]).map { OutRider.Pt(t: $0[0], lat: $0[1], lon: $0[2]) }
            var trails = LiveTrails()
            trails.riders[rider] = t
            trails.applyPicks(try XCTUnwrap(decode([String: DestinationOverride].self, c["overrides"])), now: now)
            let got = try XCTUnwrap(trails.riders[rider])
            let expect = c["expect"] as! [String: Any]
            XCTAssertEqual(got.destination, try decode(Destination.self, expect["destination"]), name)
            XCTAssertEqual(got.picked ?? false, expect["overridden"] as! Bool, name)
            let want = try decode(LiveFeed.Eta.self, expect["eta"])
            XCTAssertEqual(got.eta == nil, want == nil, name)
            if let e = got.eta, let w = want {
                XCTAssertEqual(e.km, w.km, accuracy: 1e-9, name)
                XCTAssertEqual(e.kmh == nil, w.kmh == nil, name)
                if let a = e.kmh, let b = w.kmh { XCTAssertEqual(a, b, accuracy: 1e-9, name) }
                XCTAssertEqual(e.minutes, w.minutes, name)
            }
            // The watch's Who's out rows show the same (#136, from its recent points).
            var board = OutBoard()
            board.riders = [OutRider(rider: rider, session: t.session, recent: t.points, state: t.state,
                                     destination: t.ridersDestination, eta: t.ridersEta)]
            let row = try XCTUnwrap(board.rows(from: nil, now: now, me: nil, beaches: [],
                                               picks: try XCTUnwrap(decode([String: DestinationOverride].self, c["overrides"]))).first, name)
            XCTAssertEqual(row.picked, expect["overridden"] as! Bool, name)
            XCTAssertEqual(row.heading, row.ended ? nil : LiveFeed.Eta.text(got.destination, got.eta), name)
        }
    }

    func testEditRows() throws {
        let doc = try testcase("edit-rows.json")
        func value(_ v: Any?) throws -> EditValue {
            try JSONDecoder().decode(EditValue.self, from: JSONSerialization.data(withJSONObject: v ?? NSNull(), options: .fragmentsAllowed))
        }
        for c in doc["cases"] as! [[String: Any]] {
            let name = c["name"] as! String
            var rows: [EditRow] = []
            for r in c["rows"] as! [[String: Any]] {
                let run = r["run"] as? String, field = r["field"] as! String
                let from = try value(r["from"]), to = try value(r["to"])
                var current: EditValue?
                if r.keys.contains("current") { current = try value(r["current"]) }
                rows.append(EditRow(edit: Edit(id: r["id"] as! String, subject: .implied(run: run, field: field), run: run, field: field,
                                               from: from, to: to, made: (r["made"] as! NSNumber).doubleValue),
                                    state: r["state"] as! String, current: current, why: r["why"] as? String, mine: true))
            }
            let got = EditRow.marked(rows)
            for (row, e) in zip(got, c["expect"] as! [[String: Any]]) {
                XCTAssertEqual(row.outcome, e["outcome"] as? String, name)
                XCTAssertEqual(row.again != nil, (e["again"] as! NSNumber).boolValue, name)
            }
        }
    }

    func testPinEdits() throws {
        let doc = try testcase("pin-edits.json")
        XCTAssertEqual(((doc["rule"] as? [String: Any])?["note_max"] as? NSNumber)?.intValue, PinEdits.noteMax)
        func json(_ v: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: v ?? NSNull(), options: .fragmentsAllowed) }
        let track = (doc["track"] as! [[Double]]).map { (t: $0[0], lat: $0[1], lon: $0[2]) }
        let pins = try JSONDecoder().decode([RunDetail.Pin].self, from: json(doc["pins"]))
        let run = "00000000-0000-0000-0000-000000000001"
        for c in doc["make"] as! [[String: Any]] {
            let name = c["name"] as! String
            let change = c["change"] as! [String: Any]
            let id = c["pin"] as! String
            let pin = pins.first { $0.id == id }
            let edit: Edit
            if let p = pin, let text = change["description"] {
                edit = PinEdits.description(run: run, pin: p, to: text as? String)
            } else if let p = pin, let icon = change["icon"] {
                edit = PinEdits.icon(run: run, pin: p, to: icon as? String)
            } else if let p = pin, let note = change["note"] {
                edit = PinEdits.note(run: run, pin: p, to: note as? String)
            } else if let p = pin, let t = change["t"] as? NSNumber {
                edit = PinEdits.move(run: run, pin: p, to: t.doubleValue, track: track)
            } else if let p = pin, let d = change["deleted"] as? NSNumber {
                edit = PinEdits.delete(run: run, pin: p, deleted: d.boolValue)
            } else {
                edit = PinEdits.add(run: run, id: id, lat: (change["lat"] as! NSNumber).doubleValue,
                                    lon: (change["lon"] as! NSNumber).doubleValue,
                                    note: change["note"] as? String, track: track)
            }
            let want = c["edit"] as! [String: Any]
            XCTAssertEqual(edit.field, want["field"] as? String, name)
            XCTAssertEqual(edit.from, try JSONDecoder().decode(EditValue.self, from: json(want["from"])), name)
            XCTAssertEqual(edit.to, try JSONDecoder().decode(EditValue.self, from: json(want["to"])), name)
        }
        for c in doc["shown"] as! [[String: Any]] {
            let name = c["name"] as! String
            let edits = try (c["edits"] as! [[String: Any]]).map {
                (field: $0["field"] as! String, to: try JSONDecoder().decode(EditValue.self, from: json($0["to"])))
            }
            let got = PinEdits.apply(pins, edits: edits, track: track)
            let want = c["expect"] as! [[String: Any]]
            XCTAssertEqual(got.map(\.id), want.map { $0["id"] as! String }, name)
            for (g, w) in zip(got, want) {
                XCTAssertEqual(g.t, (w["tsi"] as! NSNumber).doubleValue, accuracy: 1e-9, name)
                XCTAssertEqual(g.lat, (w["lat"] as! NSNumber).doubleValue, accuracy: 1e-9, name)
                XCTAssertEqual(g.lon, (w["lon"] as! NSNumber).doubleValue, accuracy: 1e-9, name)
                XCTAssertEqual(g.note, w["note"] as? String, name)
                if w.keys.contains("icon") { XCTAssertEqual(g.icon, w["icon"] as? String, name) }
                if w.keys.contains("description") { XCTAssertEqual(g.description, w["description"] as? String, name) }
            }
        }
        let rule = doc["rule"] as! [String: Any]
        XCTAssertEqual(rule["default_icon"] as? String, PinEdits.defaultIcon)
        XCTAssertEqual((rule["description_max"] as? NSNumber)?.intValue, PinEdits.descriptionMax)
        XCTAssertEqual((rule["icon_max_code_points"] as? NSNumber)?.intValue, PinEdits.iconMax)
        for c in doc["icons"] as! [[String: Any]] {
            let s = c["icon"] as! String
            if c["refused"] as? Bool == true {
                XCTAssertFalse(PinEdits.isIcon(s), s)
            } else {
                XCTAssertTrue(PinEdits.isIcon(s), s)
                XCTAssertEqual(PinEdits.cleanIcon(s), c["ok"] as? String, s)
            }
        }
    }

    func testTideCurve() throws {
        let doc = try testcase("tide-curve.json")
        let spots = try XCTUnwrap(doc["spots"] as? [[String: Any]])
        XCTAssertEqual(spots.map { $0["name"] as? String }, TideSpot.all.map(\.name))
        for (s, mine) in zip(spots, TideSpot.all) {
            XCTAssertEqual(s["region"] as? String, mine.region)
            XCTAssertEqual(s["station"] as? String, mine.station)
            XCTAssertEqual((s["enough"] as? NSNumber)?.doubleValue, mine.enough)
        }
        let stations = try XCTUnwrap(doc["stations"] as? [String: [String: String]])
        XCTAssertEqual(stations.mapValues { $0["id"] }, TideSpot.stations.mapValues { $0.id })
        XCTAssertEqual(stations.mapValues { $0["name"] }, TideSpot.stations.mapValues { $0.name })
        let turns = try XCTUnwrap(doc["extremes"] as? [[Any]]).map {
            TideTurn(t: ($0[0] as! NSNumber).doubleValue, ft: ($0[1] as! NSNumber).doubleValue, high: $0[2] as! Bool)
        }
        for h in try XCTUnwrap(doc["heights"] as? [[Any]]) {
            let t = (h[0] as! NSNumber).doubleValue
            let want = h[1] as? NSNumber
            let got = TideCurve.height(turns, at: t)
            if let want { XCTAssertEqual(try XCTUnwrap(got), want.doubleValue, accuracy: 1e-3, "height at \(t)") } else { XCTAssertNil(got, "height at \(t)") }
        }
        let span = try XCTUnwrap(doc["span"] as? [Double])
        for l in try XCTUnwrap(doc["levels"] as? [[String: Any]]) {
            let level = (l["level"] as! NSNumber).doubleValue
            let xs = TideCurve.crossings(turns, level: level)
            let want = l["crossings"] as! [[Any]]
            XCTAssertEqual(xs.count, want.count, "crossings of \(level)")
            for (x, w) in zip(xs, want) {
                XCTAssertEqual(x.t, (w[0] as! NSNumber).doubleValue, accuracy: 1e-3)
                XCTAssertEqual(x.rising, w[1] as? Bool)
            }
            let spans = TideCurve.enoughSpans(turns, level: level, from: span[0], to: span[1])
            let wantSpans = l["spans"] as! [[Double]]
            XCTAssertEqual(spans.count, wantSpans.count, "spans over \(level)")
            for (s, w) in zip(spans, wantSpans) {
                XCTAssertEqual(s.from, w[0], accuracy: 1e-3)
                XCTAssertEqual(s.to, w[1], accuracy: 1e-3)
            }
        }
    }

    func testGearStats() throws {
        let doc = try testcase("gear-stats.json")
        let runs = RunList.from(csv: doc["runs_csv"] as! String)
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func same(_ got: Double?, _ want: Any?, _ what: String) {
            if let w = num(want) {
                XCTAssertEqual(got ?? .nan, w, accuracy: 1e-6, what)
            } else {
                XCTAssertNil(got, what)
            }
        }
        for c in doc["cases"] as! [[String: Any]] {
            let name = c["name"] as! String
            let ids = c["ids"] as! [String]
            let e = c["expect"] as! [String: Any]
            let s = GearStats.of(runs.filter { ids.contains($0.id) })
            XCTAssertEqual(s.sessions, (e["sessions"] as! NSNumber).intValue, name)
            XCTAssertEqual(s.paddleUps, (e["paddle_ups"] as! NSNumber).intValue, name)
            same(s.time, e["time"], "\(name): time")
            same(s.dist, e["dist"], "\(name): dist")
            same(s.pctOnFoil, e["pct_on_foil"], "\(name): pct_on_foil")
            same(s.foilTime, e["foil_time"], "\(name): foil_time")
            same(s.foilDist, e["foil_dist"], "\(name): foil_dist")
            same(s.foilSpeed, e["foil_speed"], "\(name): foil_speed")
            same(s.avgHr, e["avg_hr"], "\(name): avg_hr")
            same(s.first, e["first"], "\(name): first")
            same(s.last, e["last"], "\(name): last")
            for (k, v) in e["bests"] as! [String: Any] {
                let got = s.bests[k]
                if let w = v as? [Any] {
                    XCTAssertEqual(got?.runId, w[1] as? String, "\(name): \(k)")
                    same(got?.value, w[0], "\(name): \(k)")
                } else {
                    XCTAssertNil(got, "\(name): \(k)")
                }
            }
        }
    }

    func testSpeechQueue() throws {
        let doc = try testcase("speech-queue.json")
        XCTAssertEqual(((doc["rule"] as! [String: Any])["fresh_s"] as! NSNumber).doubleValue, SpeechQueue.fresh)
        var q = SpeechQueue()
        for (i, step) in (doc["steps"] as! [[String: Any]]).enumerated() {
            let started: SpeechQueue.Line?
            if let words = step["add"] as? String {
                let p = try XCTUnwrap(["reminder": SpeechQueue.Priority.reminder, "message": .message, "guide": .guide,
                                       "safety": .safety][step["priority"] as! String], "speech step \(i)")
                started = q.add(words, p, at: (step["t"] as! NSNumber).doubleValue)
            } else {
                started = q.finished(at: (step["finished"] as! NSNumber).doubleValue)
            }
            XCTAssertEqual(started?.words, step["start"] as? String, "speech step \(i)")
        }
    }

    /// RouteTracker's cues (#210): the same fixes, the same things said, on both platforms.
    func testRouteCues() throws {
        let doc = try testcase("route-cues.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["max_accuracy_m"], RouteTracker.maxAccuracy)
        XCTAssertEqual(rule["repeat_off_s"], RouteTracker.repeatOff)
        XCTAssertEqual(rule["quiet_s"], RouteTracker().quiet)
        XCTAssertEqual(rule["clear_m"], RouteTracker.clear)
        XCTAssertEqual(rule["leave_m"], RouteTracker.leave)
        XCTAssertEqual(rule["moving_ms"], RouteTracker.moving)
        XCTAssertEqual(rule["closing_min_ms"], RouteTracker.closingMin)
        XCTAssertEqual(rule["closing_share"], RouteTracker.closingShare)
        XCTAssertEqual(rule["returning_max_s"], RouteTracker.returningMax)
        XCTAssertEqual(rule["repeat_returning_s"], RouteTracker.repeatReturning)
        XCTAssertEqual(rule["closing_over_s"], RouteTracker.closingOver)
        XCTAssertEqual(rule["closing_span_s"], RouteTracker.closingSpan)
        XCTAssertEqual(rule["closing_hold"], RouteTracker.closingHold)
        let route = try JSONDecoder().decode(Routes.Route.self,
                                             from: JSONSerialization.data(withJSONObject: doc["route"]!))
        let routes = Routes(routes: [route])
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        for sc in doc["scenarios"] as! [[String: Any]] {
            let name = sc["name"] as! String
            var t = RouteTracker()
            if let q = num(sc["quiet_s"]) { t.quiet = q }
            for f in sc["fixes"] as! [[String: Any]] {
                let at = num(f["t"])!
                let label = "\(name) @\(at)"
                let cue = t.take(t: at, lat: num(f["lat"])!, lon: num(f["lon"])!, accuracy: num(f["accuracy"]),
                                 speed: num(f["speed"]), course: num(f["course"]), routes: routes)
                if let e = f["cue"] as? [String: Any] {
                    let side = (e["side"] as? String).flatMap(Guidance.Side.init(rawValue:))
                    switch (e["kind"] as! String, cue) {
                    case ("picked", .picked(let n)?), ("finished", .finished(let n)?):
                        XCTAssertEqual(n, e["name"] as? String, label)
                    case ("warn", .warn(let s)?), ("off", .off(let s)?):
                        XCTAssertEqual(s, side, label)
                    case ("returning", .returning(let secs)?):
                        XCTAssertEqual(secs, num(e["seconds"])!, accuracy: num(e["within"]) ?? 0, label)
                    case ("back", .back?): break
                    default: XCTFail("\(label): expected \(e), got \(String(describing: cue))")
                    }
                } else {
                    XCTAssertNil(cue, label)
                }
                if f.keys.contains("route") { XCTAssertEqual(t.route?.route, f["route"] as? String, label) }
                if f.keys.contains("back_at") { XCTAssertEqual(t.backAt, num(f["back_at"]), label) }
                if f.keys.contains("back_in") { XCTAssertEqual(t.backIn != nil, f["back_in"] is String, label) }
            }
        }
    }

    /// Who's ahead on one clock: the site's whos-ahead.js on real runs.
    func testWhosAhead() throws {
        let doc = try testcase("whos-ahead.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["loop_m"], RunsOnOneClock.loopM)
        let tol = rule["tolerance_m"]!
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func near(_ got: Double?, _ want: Any?, _ label: String) {
            if let w = num(want) {
                guard let g = got else { return XCTFail("\(label): nil, want \(w)") }
                XCTAssertEqual(g, w, accuracy: tol, label)
            } else {
                XCTAssertNil(got, label)
            }
        }
        var n = 0
        for g in try XCTUnwrap(doc["groups"] as? [[String: Any]]) {
            let name = g["name"] as! String
            let tracks = (g["tracks"] as! [[String: Any]]).map { t in
                (t["points"] as! [[Double]]).map {
                    TrackPoint(t: $0[0], lat: $0[1], lon: $0[2], speed: nil, hr: nil, distance: $0[3], distanceToLand: nil, synthetic: false)
                }
            }
            let clock = RunsOnOneClock(tracks, together: g["together"] as! Bool)
            XCTAssertEqual(clock.loop, g["loop"] as! Bool, name)
            for c in g["cases"] as! [[String: Any]] {
                let at = num(c["c"])!
                let label = "\(name) at \(at)"
                for (i, p) in (c["progress"] as! [Any]).enumerated() { near(clock.progress(i, at), p, "\(label): progress \(i)") }
                near(clock.ahead(at), c["ahead"], "\(label): ahead")
                let l = clock.leader(at)
                XCTAssertEqual(l?.index, (c["leader"] as? NSNumber)?.intValue, "\(label): leader")
                near(l?.by, c["by"], "\(label): by")
                n += 1
            }
        }
        XCTAssertGreaterThan(n, 0)
    }

    /// What a run starts as at a beach (run-defaults): the usual there, else the newer of pick and run.
    func testRunHabits() throws {
        let doc = try testcase("run-habits.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Any])
        XCTAssertEqual((rule["recent"] as! NSNumber).intValue, RunHabits.recent)
        XCTAssertEqual((rule["clear"] as! NSNumber).doubleValue, RunHabits.clear, accuracy: 1e-12)
        func choice(_ a: [Any]) -> ActivityChoice { ActivityChoice(slug: a[0] as! String, downwind: a[1] as! Bool) }
        for c in try XCTUnwrap(doc["cases"] as? [[String: Any]]) {
            let name = c["name"] as! String
            let runs = (c["runs"] as! [[Any]]).map {
                RunHabits.Ran(t: ($0[0] as! NSNumber).doubleValue, beach: $0[1] as! String, choice: choice(Array($0[2...])))
            }
            let habits = RunHabits.habits(runs)
            let picks = (c["picks"] as! [String: [Any]]).mapValues {
                HabitPick(choice: choice($0), t: ($0[2] as! NSNumber).doubleValue)
            }
            for (beach, want) in c["expect"] as! [String: Any] {
                let got = RunHabits.choice(habits[beach], pick: picks[beach])
                XCTAssertEqual(got, (want as? [Any]).map(choice), "\(name): \(beach)")
            }
        }
    }
}
