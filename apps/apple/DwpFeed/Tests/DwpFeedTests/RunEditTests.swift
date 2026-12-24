import XCTest
@testable import DwpFeed

// Mirrors apps/android/shared/src/test/java/pro/downwind/wear/feed/RunEditTest.kt.
final class RunEditTests: XCTestCase {
    let gear = GearList(items: [
        GearItem(kind: "board", name: "Kalama Gator 95", only: ["sup_foil"]),
        GearItem(kind: "board", name: "Slingshot Wing Craft", only: ["wing"]),
        GearItem(kind: "board", name: "Old Board", retired: true),
        GearItem(kind: "foil", name: "Axis ART 999"),
    ])

    func testOffersOnlyGearForTheActivity() {
        XCTAssertEqual(gear.options(kind: "board", for: "sup_foil"), ["Kalama Gator 95"])
        XCTAssertEqual(gear.options(kind: "board", for: "wing"), ["Slingshot Wing Craft"])
        XCTAssertEqual(gear.options(kind: "board", for: nil), ["Kalama Gator 95"])
        XCTAssertEqual(gear.options(kind: "board", for: "wing", keeping: "Old Board"), ["Old Board", "Slingshot Wing Craft"])
        XCTAssertEqual(gear.options(kind: "board", for: "wing", keeping: "unspecified"), ["Slingshot Wing Craft"])
        XCTAssertEqual(gear.options(kind: "tail", for: "wing", fallback: ["a", "b"]), ["a", "b"])
    }

    func testPendingChangesShowOnTheRun() {
        let run = RunSummary(id: "r", start: Date(timeIntervalSince1970: 0), durationSec: 60, distanceKm: 1,
                             startBeach: "A", endBeach: "B", region: "R", activity: "sup_foil", downwind: true,
                             foil: "Axis ART 999", board: "Kalama Gator 95", hasTrack: true)
        let edits = [
            RunEdit(run: "r", kind: "activity", value: "wing", asked: 10),
            RunEdit(run: "r", kind: "downwind", value: "false", asked: 10),
            RunEdit(run: "r", kind: "board", value: "new Slingshot Wing Craft", asked: 10),
            RunEdit(run: "r", kind: "foil", value: "unspecified", asked: 10),
            RunEdit(run: "other", kind: "activity", value: "sup", asked: 10),
        ]
        let shown = RunEdit.apply(RunEdit.live(edits, now: 100), to: run)
        XCTAssertEqual(shown.activity, "wing")
        XCTAssertFalse(shown.downwind)
        XCTAssertEqual(shown.board, "Slingshot Wing Craft")
        XCTAssertNil(shown.foil)
        XCTAssertEqual(RunEdit.apply(RunEdit.live(edits, now: 10 + RunEdit.keep), to: run), run)
        // made offline, not settled yet: still shown however long it takes (dwp #176)
        let open = edits.map { RunEdit(run: $0.run, kind: $0.kind, value: $0.value, asked: $0.asked, id: "q") }
        XCTAssertEqual(RunEdit.apply(RunEdit.live(open, now: 10 + RunEdit.keep) { $0 == "q" }, to: run).activity, "wing")
        XCTAssertEqual(RunEdit.live([RunEdit(run: "r", kind: "activity", value: "wing", asked: 10),
                                     RunEdit(run: "r", kind: "activity", value: "sup", asked: 20)], now: 30),
                       [RunEdit(run: "r", kind: "activity", value: "sup", asked: 20)])
    }
}
