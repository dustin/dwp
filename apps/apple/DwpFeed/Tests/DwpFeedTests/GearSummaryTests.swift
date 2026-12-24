@testable import DwpFeed
import XCTest

final class GearSummaryTests: XCTestCase {
    let json = #"""
        {"gear": [{"activity": "sup_foil", "downwind_only": true, "runs": 3,
          "totals": {"sessions": 3, "time": 7200, "dist": 40.5, "paddle_ups": 6, "foil_dist": 35.2,
                     "max_speed": {"v": 33.9, "id": "r2"}, "min_hr": {"v": 104, "id": "r1"}, "first": 100, "last": 300},
          "foils": [{"name": "Orca 685", "sessions": 2, "dist": 30, "max_speed": {"v": 33.9, "id": "r2"},
                     "min_hr": {"v": 110, "id": "r3"}, "months": {"2026-12": 2}},
                    {"name": "ART 999", "sessions": 1, "dist": 10.5, "max_speed": {"v": 30.1, "id": "r1"},
                     "min_hr": {"v": 104, "id": "r1"}, "months": {"2026-11": 1}}],
          "boards": [{"name": "Gator 95", "sessions": 3, "dist": 40.5, "months": {}}],
          "board_foils": [{"board": "Gator 95", "foil": "ART 999", "km": 10.5}, {"board": "Gator 95", "foil": "Orca 685", "km": 30}],
          "board_miles": {"Gator 95": [[100, 10.5], [200, 25], [300, 40.5]]}}]}
        """#

    func testGearFromSummaryJSON() throws {
        let s = RiderSummary.from(json: Data(json.utf8))
        XCTAssertEqual(s.gear.count, 1)
        let g = try XCTUnwrap(s.gear.first)
        XCTAssertEqual(g.activity, "sup_foil")
        XCTAssertTrue(g.downwindOnly)
        XCTAssertEqual(g.totals.bests["max_speed"], GearBest(value: 33.9, runId: "r2"))
        XCTAssertEqual(g.foils.map(\.name), ["Orca 685", "ART 999"])
        XCTAssertEqual(g.foils[0].months, ["2026-12": 2])
        XCTAssertEqual(g.foils(onBoard: "Gator 95").map(\.foil), ["Orca 685", "ART 999"])
        XCTAssertEqual(g.boards(underFoil: "ART 999").map(\.board), ["Gator 95"])
        XCTAssertEqual(g.boardMiles["Gator 95"]?.last?.km, 40.5)
        XCTAssertTrue(RiderSummary.from(json: Data("{}".utf8)).gear.isEmpty)
    }

    func testCardsApplyAndSort() throws {
        let g = try XCTUnwrap(RiderSummary.from(json: Data(json.utf8)).gear.first)
        let foilCards = GearCard.cards(kind: .foil, foil: true, downwind: true)
        XCTAssertEqual(foilCards.count, 16)
        XCTAssertEqual(GearCard.cards(kind: .board, foil: true, downwind: true).count, 13)
        XCTAssertFalse(GearCard.cards(kind: .board, foil: false, downwind: false).contains { $0.title == "Paddle ups" })
        let max = try XCTUnwrap(foilCards.first { $0.title == "Max speed" })
        XCTAssertEqual(max.rows(g.foils).map(\.item.name), ["Orca 685", "ART 999"])
        XCTAssertEqual(max.run(g.foils[1].stats), "r1")
        // Lower is better for heart rate.
        let hr = try XCTUnwrap(foilCards.first { $0.title == "Lowest foiling HR" })
        XCTAssertEqual(hr.rows(g.foils).map(\.item.name), ["ART 999", "Orca 685"])
        XCTAssertEqual(GearCard.text(1466, .km), "1,466 km")
        XCTAssertEqual(GearCard.text(27.27, .pace), "2:12")
        XCTAssertEqual(GearCard.text(0.9, .percent), "90%")
    }

    func testEditsShowUntilTheListHasThem() {
        let list = GearList(items: [GearItem(kind: "foil", name: "Orca 685"), GearItem(kind: "board", name: "Gator 95")])
        let now = Date()
        let edits = [GearEdit(kind: "foil", name: "orca 685", to: "Orca 685 v2", retired: true, asked: now),
                     GearEdit(kind: "foil", name: "Spitfire 1180", activities: ["wing"], asked: now),
                     GearEdit(kind: "board", name: "Gator 95", retired: true, asked: now.addingTimeInterval(-GearEdit.keep - 1))]
        let shown = GearEdit.apply(edits, to: list, now: now)
        XCTAssertEqual(shown.items.map(\.name), ["Orca 685 v2", "Gator 95", "Spitfire 1180"])
        XCTAssertEqual(shown.items.map(\.retired), [true, false, false])  // the old edit is dropped
        XCTAssertEqual(shown.items[2].only, ["wing"])
        // Once the list has the rename, the edit changes nothing.
        let later = GearList(items: [GearItem(kind: "foil", name: "Orca 685 v2", retired: true)])
        XCTAssertEqual(GearEdit.apply(Array(edits.prefix(1)), to: later, now: now).items.map(\.name), ["Orca 685 v2"])
    }

    func testStatsFromRuns() {
        // 2026-12-20 and 2026-11-20, noon Hawaii. Same case as GearSummaryTest.kt.
        func run(_ id: String, _ t: Double, _ dur: Double, _ km: Double, _ max: Double, _ best: Double, foil: String?,
                 _ onFoil: Double, _ foilSec: Double, _ ups: Int, _ minHr: Double, _ avgHr: Double) -> RunSummary {
            RunSummary(id: id, start: Date(timeIntervalSince1970: t), durationSec: dur, distanceKm: km, maxSpeedKmh: max,
                       bestKmKmh: best, startBeach: "", endBeach: "", region: "", activity: "sup_foil", downwind: true,
                       foil: foil, board: "Gator 95", hasTrack: true, distanceOnFoil: onFoil, durationOnFoil: foilSec,
                       paddleUps: ups, firstPaddleUp: nil, maxDistanceFromLand: nil, avgFoilingHr: avgHr,
                       minFoilingHr: minHr, longestSegment: nil, windAvg: nil, windGust: nil, windDir: nil,
                       effort: nil, activeKcal: nil)
        }
        let a = run("a", 1797804000, 3600, 10, 30, 20, foil: "Orca 685 1200.0 cm2", 8000, 1800, 2, 110, 140)
        let b = run("b", 1795212000, 1800, 5, 32, 18, foil: nil, 4000, 1200, 1, 0, 130)
        let s = GearStats.of([a, b])
        XCTAssertEqual(s.sessions, 2)
        XCTAssertEqual(s.dist, 15, accuracy: 1e-9)
        XCTAssertEqual(s.paddleUps, 3)
        XCTAssertEqual(s.foilDist, 12, accuracy: 1e-9)
        XCTAssertEqual(s.foilSpeed ?? 0, 3.6 * 12000 / 3000, accuracy: 1e-9)
        XCTAssertEqual(s.bests["max_speed"], GearBest(value: 32, runId: "b"))
        XCTAssertEqual(s.bests["best_km"], GearBest(value: 20, runId: "a"))
        XCTAssertEqual(s.bests["min_hr"], GearBest(value: 110, runId: "a"))
        XCTAssertEqual(s.bests["min_avg_hr"], GearBest(value: 130, runId: "b"))
        XCTAssertEqual(GearStats.months([a, b]), ["2026-12": 1, "2026-11": 1])
        XCTAssertTrue(GearOf.uses(a, .foil, "Orca 685"))
        XCTAssertTrue(GearOf.uses(b, .foil, "unknown foil"))
        XCTAssertFalse(GearOf.uses(a, .foil, "unknown"))
    }
    /// dwp #187: summary.json's kinds, activities.csv's tab order and names.
    func testEveryKindFromSummaryJSON() throws {
        let json = #"""
            {"gear": [{"activity": "wing", "runs": 2, "totals": {"sessions": 2},
              "foils": [{"name": "HA980", "sessions": 2}], "boards": [{"name": "SuperK", "sessions": 2}],
              "kinds": {"foil": [{"name": "HA980", "sessions": 2}], "board": [{"name": "SuperK", "sessions": 2}],
                        "wing": [{"name": "Unit 5.5", "sessions": 2}], "pump": [{"name": "P1", "sessions": 1}]}}]}
            """#
        let g = try XCTUnwrap(RiderSummary.from(json: Data(json.utf8)).gear.first)
        let acts = Activity.from(csv: """
            slug,name,health,kinds,kind_names
            wing,Wing,sail,"foil,tail,board,wing","Foils,Tails,Boards,Wings"
            sup,SUP,paddle,board,Boards

            """)
        XCTAssertEqual(g.kinds(acts).map(\.rawValue), ["foil", "board", "wing", "pump"])
        XCTAssertEqual(g.items(GearKind("wing")).map(\.name), ["Unit 5.5"])
        XCTAssertTrue(g.items(.tail).isEmpty)
        XCTAssertEqual(GearKind("wing").plural(acts), "Wings")
        XCTAssertEqual(GearKind("pump").plural(acts), "Pumps")
        XCTAssertEqual(GearKind.all(acts, also: ["pump", "board"]).map(\.rawValue), ["foil", "tail", "board", "wing", "pump"])
        // sup's board first doesn't put boards ahead of foils.
        XCTAssertEqual(GearKind.all(acts.reversed()).map(\.rawValue), ["foil", "tail", "board", "wing"])
        // A tail gets the cards every kind has, not the board- or foil-only ones.
        let tail = GearCard.cards(kind: .tail, foil: true, downwind: true).map(\.title)
        XCTAssertTrue(tail.contains("Avg foiling speed"))
        XCTAssertFalse(tail.contains("Longest run"))
        XCTAssertFalse(tail.contains("Avg % on foil"))
        // An older summary.json: foils and boards only.
        let old = try XCTUnwrap(RiderSummary.from(json: Data(self.json.utf8)).gear.first)
        XCTAssertEqual(old.kinds(acts).map(\.rawValue), ["foil", "board"])
    }

    func testGearOfReadsTheGearColumn() {
        let rows = RunList.from(csv: """
            id,ts,foil,board,tail,gear
            a,1797804000,Orca 685,Gator,125XS,"{""foil"":""Orca 685"",""board"":""Gator"",""tail"":""125XS"",""wing"":""Unit 5.5""}"
            b,1797800000,Orca 685,Gator,,

            """)
        let a = rows.first { $0.id == "a" }!, b = rows.first { $0.id == "b" }!
        XCTAssertEqual(GearOf.name(a, GearKind("wing")), "Unit 5.5")
        XCTAssertEqual(GearOf.name(a, .tail), "125XS")
        XCTAssertEqual(GearOf.name(b, .board), "Gator")
        XCTAssertNil(GearOf.name(b, GearKind("wing")))
    }
}
