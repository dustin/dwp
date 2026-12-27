import XCTest
@testable import DwpFeed

// Queued from/to edits (dwp #175).
// Mirrors apps/android/shared/src/test/java/pro/downwind/wear/feed/EditsTest.kt.
final class EditsTests: XCTestCase {
    private func json(_ e: Edit) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as! [String: Any]
    }

    func testFromIsLeftOutOnlyWhenTheDeviceCantKnow() throws {
        let wing = Edit.gear(run: "r", kind: "wing", from: nil, to: "Duotone Unit 5")
        XCTAssertNil(try json(wing)["from"])
        let none = Edit.gear(run: "r", kind: "foil", from: .name(nil), to: "Orca 685")
        XCTAssertTrue(try json(none)["from"] is NSNull)
        // and back again, from a saved outbox
        let back = try JSONDecoder().decode([Edit].self, from: JSONEncoder().encode([wing, none]))
        XCTAssertEqual(back, [wing, none])
        XCTAssertNil(back[0].from)
        XCTAssertEqual(back[1].from, .null)
    }

    func testEachEditSaysWhatItsOf() throws {
        XCTAssertEqual(try json(Edit.activity(run: "r", from: "sup", to: "wing"))["subject"] as? String, "run")
        let item = Edit.gearItem(kind: "foil", from: nil, name: "Orca 685", retired: nil, only: nil)
        XCTAssertEqual(try json(item)["subject"] as? String, "gear")
        XCTAssertNil(try json(item)["run"])
        XCTAssertEqual(try json(Edit.riderName(from: nil, to: "D"))["subject"] as? String, "rider")
        // an outbox an older build saved, without one: as dwp-api implies it
        let old = #"[{"id":"a","field":"gear-item:board","to":null,"made":1},{"id":"b","run":"r","field":"trim","to":null,"made":1},{"id":"c","field":"name","to":null,"made":1}]"#
        XCTAssertEqual(try JSONDecoder().decode([Edit].self, from: Data(old.utf8)).map(\.subject), [.gear, .run, .rider])
    }

    func testDeletingARunAndBringingItBack() throws {
        let gone = Edit.deleted(run: "r", true)
        XCTAssertEqual(gone.field, "deleted")
        XCTAssertEqual(gone.from, .bool(false))
        XCTAssertEqual(gone.to, .bool(true))
        XCTAssertEqual(try json(gone)["subject"] as? String, "run")
        XCTAssertEqual(Edit.deleted(run: "r", false).to, .bool(false))
        XCTAssertEqual(EditRow(edit: gone, state: "applied", mine: true).what, "Delete the run")
        let run = { (id: String, at: Double) in
            DeletedRun(run: id, start: Date(timeIntervalSince1970: 0), title: "Kanaha", distanceKm: 3, durationSec: 600, at: at, edit: "e" + id)
        }
        let kept = DeletedRun.live([run("a", 100), run("b", 200), run("old", 0)], now: DeletedRun.keep + 50,
                                   undone: { $0 == "eb" })
        XCTAssertEqual(kept.map(\.run), ["a"])
        XCTAssertEqual(DeletedRun.live([run("a", 100), run("b", 200)], now: 300).map(\.run), ["b", "a"])
    }

    func testFields() {
        XCTAssertEqual(Edit.glitch(run: "r", at: 1766401234.4, dropped: true).field, "glitch:1766401234")
        XCTAssertEqual(Edit.autoTrim(run: "r", from: (start: 10, end: nil)).to, .string("auto"))
        XCTAssertEqual(Edit.trim(run: "r", from: (start: 10, end: nil), to: nil).from,
                       .object(["start": .number(10), "end": .null]))
        let gator = GearItem(kind: "board", name: "Gator", retired: false, only: ["sup_foil"])
        let retire = Edit.gearItem(kind: "board", from: gator, name: nil, retired: true, only: nil)
        XCTAssertEqual(retire.field, "gear-item:board")
        XCTAssertEqual(retire.from, .object(["name": .string("Gator"), "retired": .bool(false)]))
        XCTAssertEqual(retire.to, .object(["retired": .bool(true)]))
        let new = Edit.gearItem(kind: "foil", from: nil, name: "Orca 685", retired: nil, only: nil)
        XCTAssertEqual(new.from, .null)
        XCTAssertEqual(new.to, .object(["name": .string("Orca 685"), "retired": .bool(false), "for": .array([])]))
    }

    func testRiderName() throws {
        // As written, trimmed; blank is none (dwp #213).
        let set = Edit.riderName(from: nil, to: "  dustin SALLINGS ")
        XCTAssertNil(set.run)
        XCTAssertEqual(set.field, "name")
        XCTAssertEqual(set.from, .null)
        XCTAssertEqual(set.to, .string("dustin SALLINGS"))
        XCTAssertEqual(Edit.riderName(from: "Dusty", to: " ").to, .null)
        var log = EditLog()
        XCTAssertEqual(log.askedName, .none, "nothing asked")
        log.add([set])
        XCTAssertEqual(log.askedName, .some("dustin SALLINGS"))
        XCTAssertEqual(log.rows.first?.what, "Name: none → dustin SALLINGS")
        let clear = Edit.riderName(from: "dustin SALLINGS", to: nil)
        log.add([clear])
        XCTAssertEqual(log.askedName, .some(nil), "the newest asked: none")
        // Settled: the site's name is what's shown again.
        let state = """
        [{"id": "\(clear.id)", "field": "name", "from": "dustin SALLINGS", "to": null, "made": 1, "received": 2,
          "state": "applied", "mine": true}]
        """
        log.took(acked: [set.id, clear.id], refused: [], sent: try JSONDecoder().decode([SentEdit].self, from: Data(state.utf8)))
        XCTAssertEqual(log.askedName, .none, "nothing asked")
    }

    func testOutboxAndState() throws {
        var log = EditLog()
        let a = Edit.activity(run: "r", from: "sup_foil", to: "wing")
        let b = Edit.downwind(run: "r", from: true, to: false)
        log.add([a, b])
        XCTAssertEqual(log.rows.map(\.state), ["waiting", "waiting"])
        let state = """
        [{"id": "\(a.id)", "run": "r", "field": "activity", "from": "sup_foil", "to": "wing", "made": 1, "received": 2,
          "state": "conflict", "current": "prone", "why": null, "done": 3, "mine": true}]
        """
        let sent = try JSONDecoder().decode([SentEdit].self, from: Data(state.utf8))
        log.took(acked: [a.id], refused: [(id: b.id, why: "that id is taken")], sent: sent)
        XCTAssertTrue(log.outbox.isEmpty)
        XCTAssertTrue(log.undone(a.id))
        XCTAssertTrue(log.undone(b.id))
        XCTAssertFalse(log.undone(nil))
        let row = log.rows[0]
        XCTAssertEqual(row.what, "Activity: sup_foil → wing")
        XCTAssertEqual(row.outcome, "Not changed: it's prone now")
        XCTAssertEqual(row.again?.from, .string("prone"))
        XCTAssertEqual(row.again?.to, .string("wing"))
        XCTAssertNotEqual(row.again?.id, a.id)
    }

    func testTrimEndsFromRunJson() throws {
        let t = try JSONDecoder().decode(RunDetail.Trim.self, from: Data("""
        {"auto": true, "start_tsi": 1766401234, "end_tsi": null,
         "head": {"seconds": 0, "distance": 0, "points": []}, "tail": {"seconds": 0, "distance": 0, "points": []}}
        """.utf8))
        XCTAssertEqual(t.startTsi, 1766401234)
        XCTAssertNil(t.endTsi)
    }
}
