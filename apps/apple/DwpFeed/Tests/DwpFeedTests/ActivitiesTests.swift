@testable import DwpFeed
import XCTest

final class ActivitiesTests: XCTestCase {
    let activitiesCSV = """
        slug,name,health,kinds
        wing,Wing,sail,"board,foil,wing"
        sup_foil,SUP foil,paddle,"board,foil"
        sup,SUP,paddle,board

        """

    let gearCSV = """
        kind,name,retired,runs,last_ts,activities
        wing,Duotone 5m,false,3,2025-12-02 18:00:00,wing
        foil,Orca 685,false,40,2025-12-01 20:00:00,sup_foil
        board,Gator 95,false,40,2025-12-01 20:00:00,sup_foil
        foil,ART 999,false,10,2025-11-30 19:00:00,"sup_foil,wing"
        board,Kalama 105,true,9,2025-11-01 19:00:00,sup_foil
        foil,unspecified,false,2,2025-10-01 19:00:00,sup_foil

        """

    func testActivitiesFromCSVPutSUPFoilFirst() {
        let list = Activity.from(csv: activitiesCSV)
        XCTAssertEqual(list.map(\.slug), ["sup_foil", "wing", "sup"])
        XCTAssertEqual(list[1].kinds, ["board", "foil", "wing"])
        XCTAssertEqual(list[1].health, "sail")
        XCTAssertEqual(Activity.from(csv: ""), Activity.builtIn)
        XCTAssertEqual(Activity.from(csv: "slug,name\n"), Activity.builtIn)
    }

    func testFindAndShownKinds() {
        let list = Activity.from(csv: activitiesCSV)
        XCTAssertEqual(Activity.find(nil, in: list).slug, "sup_foil")
        XCTAssertEqual(Activity.find("kite", in: list).name, "Kite")  // from the built-in list
        XCTAssertEqual(Activity.find("hydro_bike", in: list).name, "Hydro Bike")
        XCTAssertEqual(Activity.find("wing", in: list).shownKinds, ["wing", "foil", "board"])
    }

    func testChoiceLabelFoldsInDownwind() {
        let list = Activity.builtIn
        XCTAssertEqual(ActivityChoice().label(list), "SUP foil downwind")
        XCTAssertEqual(ActivityChoice(slug: "wing", downwind: false).label(list), "Wing")
    }

    func testGearListFromCSV() {
        let g = GearList.from(csv: gearCSV)
        XCTAssertEqual(g.items.count, 5)  // "unspecified" isn't gear
        XCTAssertEqual(g.items.first?.name, "Duotone 5m")
        XCTAssertEqual(g.names(kind: "foil", for: "wing"), ["ART 999", "Orca 685"])  // a wing's first, then all
        XCTAssertEqual(g.names(kind: "foil", for: "sup_foil"), ["Orca 685", "ART 999"])
        XCTAssertEqual(g.names(kind: "board", for: "sup_foil"), ["Gator 95"])  // retired left out
        XCTAssertEqual(g.names(kind: "board", for: "wing"), ["Gator 95"])  // none ridden for wings: all
        XCTAssertTrue(GearList.from(csv: "").isEmpty)
    }

    func testGearForActivities() {
        // dwp #117: gear tagged with what it's for is offered only for those.
        let g = GearList.from(csv: "kind,name,retired,runs,last_ts,activities,for\n" +
            "board,Gator 95,false,3,30,sup_foil,\"sup_foil,prone\"\n" +
            "board,Starboard 12,false,2,20,sup,sup\n" +
            "board,Spare,false,0,,,\n")
        XCTAssertEqual(g.names(kind: "board", for: "sup_foil"), ["Gator 95", "Spare"])
        XCTAssertEqual(g.names(kind: "board", for: "prone"), ["Gator 95", "Spare"])
        XCTAssertEqual(g.names(kind: "board", for: "sup"), ["Starboard 12", "Spare"])
        XCTAssertEqual(g.names(kind: "board", for: "wing"), ["Spare"])
        // A list saved before "only" existed still reads.
        let old = #"{"kind":"board","name":"Gator 95","retired":false,"activities":["sup_foil"]}"#
        let item = try? JSONDecoder().decode(GearItem.self, from: Data(old.utf8))
        XCTAssertEqual(item?.only, [])
        XCTAssertEqual(item?.isFor("sup"), true)
    }

    func testGearListFromRunsGear() {
        let g = GearList.from(gear: Gear(foils: ["Orca 685", "ART 999"], boards: ["Gator 95"]))
        XCTAssertEqual(g.names(kind: "foil", for: "sup_foil"), ["Orca 685", "ART 999"])
        XCTAssertEqual(g.names(kind: "board", for: "sup_foil"), ["Gator 95"])
    }

    func testGuessAndSummary() {
        let g = GearList.from(csv: gearCSV)
        let wing = Activity.find("wing", in: Activity.builtIn)
        // Nothing remembered: the latest of each kind ridden for a wing.
        var picks = GearPicks.guess(for: wing, spot: "kihei", gear: g) { _ in nil }
        XCTAssertEqual(picks, ["wing": "Duotone 5m", "foil": "ART 999"])
        XCTAssertEqual(GearPicks.summary(picks, for: wing), "Duotone 5m · ART 999")
        // What was used at the spot wins, then anywhere.
        let mem = [GearMemory.key("wing", "board", "kihei"): "Gator 95",
                   GearMemory.key("wing", "foil", nil): "Orca 685"]
        picks = GearPicks.guess(for: wing, spot: "kihei", gear: g) { mem[$0] }
        XCTAssertEqual(picks, ["wing": "Duotone 5m", "foil": "Orca 685", "board": "Gator 95"])
        // Nothing to guess: no summary, and the screen says "Gear".
        let sup = Activity.find("sup", in: Activity.builtIn)
        XCTAssertEqual(GearPicks.guess(for: sup, spot: nil, gear: g) { _ in nil }, [:])
        XCTAssertNil(GearPicks.summary(["board": GearName.unspecified], for: sup))
        XCTAssertEqual(GearPicks.summary(["board": "new Gator 85"], for: sup), "Gator 85")
        XCTAssertEqual(GearPicks.final(["foil": "new ", "wing": "Duotone 5m", "kite": "x"], for: wing),
                       ["foil": GearName.unspecified, "tail": GearName.unspecified, "board": GearName.unspecified, "wing": "Duotone 5m"])
    }

    func testMemorySavesSkipUnspecified() {
        let saves = GearMemory.saves(["foil": "ART 999", "board": GearName.unspecified], activity: "wing", spot: "kihei")
        XCTAssertEqual(saves.map(\.0), ["gear-wing-foil-kihei", "gear-wing-foil-any"])
        XCTAssertEqual(saves.map(\.1), ["ART 999", "ART 999"])
    }

    func testGPXSaysWhatTheRunIs() throws {
        var h = RunHeader(started: 1_764_700_000, spot: .kihei, foil: "ART 999", board: "Gator 95",
                          live: false, app: "watch/1.0")
        let plain = String(decoding: RunRecord(header: h).gpx(), as: UTF8.self)
        XCTAssertFalse(plain.contains("dwp:run"))
        XCTAssertFalse(plain.contains("<extensions>"))
        XCTAssertTrue(plain.contains("<type>sup</type>"))

        h.set(ActivityChoice(slug: "wing", downwind: false),
              gear: ["foil": "ART 999", "wing": "Duotone 5m & co", "kite": GearName.unspecified])
        XCTAssertEqual(h.foil, "ART 999")
        XCTAssertNil(h.board)
        let text = String(decoding: RunRecord(header: h).gpx(), as: UTF8.self)
        XCTAssertTrue(text.contains("<type>wing</type>"))
        XCTAssertTrue(text.contains("<extensions><dwp:run activity=\"wing\" downwind=\"false\">"))
        XCTAssertTrue(text.contains("<dwp:gear kind=\"wing\">Duotone 5m &amp; co</dwp:gear>"))
        XCTAssertFalse(text.contains("kind=\"kite\""))

        // The upload's summary reads what the run was back.
        let summary = try XCTUnwrap(GPXSummary.read(RunRecord(header: h).gpx()))
        XCTAssertEqual(summary.activity, "wing")
        XCTAssertEqual(summary.downwind, false)
        XCTAssertNil(try XCTUnwrap(GPXSummary.read(RunRecord(header: RunHeader(
            started: 1, spot: nil, foil: nil, board: nil, live: false, app: "watch/1.0")).gpx())).activity)

        // An old journal (no activity fields) still reads.
        let old = #"{"session":"x","started":1,"live":false,"app":"watch/1.0"}"#
        let decoded = try JSONDecoder().decode(RunHeader.self, from: Data(old.utf8))
        XCTAssertNil(decoded.activity)
    }
}
