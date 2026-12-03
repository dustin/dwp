import XCTest
@testable import DwpFeed

final class RunLogTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_796_148_000) // 2026-12-01 08:00 HST
    let run = "2026-12-01/maliko/10"

    func testLatestPerKindWaits() {
        var log = RunLog()
        log.record(.going, run: run, at: "10:30", seq: 1, now: now)
        log.record(.going, run: run, at: "10:45", seq: 2, now: now)
        log.record(.rate, run: run, score: 8, seq: 3, now: now)
        XCTAssertEqual(log.pending.map(\.seq), [2, 3])
        XCTAssertEqual(log.mine[run], MyRun(run: run, at: "10:45", outcome: nil, score: 8))
        XCTAssertEqual(log.pending[0].ts, "2026-12-01T08:00:00-10:00")
        log.record(.notGoing, run: run, seq: 4, now: now)
        XCTAssertNil(log.mine[run]?.at)
    }

    func testUndoWent() {
        var log = RunLog()
        log.record(.went, run: run, seq: 1, now: now)
        log.record(.rate, run: run, score: 3, seq: 2, now: now)
        log.record(.clearRate, run: run, seq: 3, now: now)
        log.record(.clearOutcome, run: run, seq: 4, now: now)
        XCTAssertNil(log.mine[run])  // nothing said any more
        XCTAssertEqual(log.pending.map(\.cmd), [.clearRate, .clearOutcome])  // they replace the went and the rate
    }

    func testClaim() {
        var log = RunLog()
        XCTAssertFalse(log.wantsWord)
        log.claimName(" Dustin ")
        XCTAssertEqual(log.claim, "dustin")
        XCTAssertEqual(log.shownAccount, Account(name: "dustin", status: "sending"))
        XCTAssertTrue(log.wantsWord)
        log.heard(Account(name: "dustin", status: "pending"))
        XCTAssertNil(log.claim)
        XCTAssertTrue(log.wantsWord) // keep asking until it's decided
        log.heard(Account(name: "dustin", status: "linked"))
        XCTAssertFalse(log.wantsWord)
        log.claimName("dustin") // already mine: nothing to send
        XCTAssertNil(log.claim)
        log.claimName("api")
        log.heard(Account(name: "api", status: "refused", why: "that name is reserved"))
        XCTAssertEqual(log.shownAccount?.why, "that name is reserved")
        log.heard(nil) // an older server says nothing: keep what we had
        XCTAssertEqual(log.account?.status, "refused")
        log.heard(Account(name: "walter", status: "expired", why: "nobody answered; ask again"))
        log.claimName("walter") // an expired ask can be made again
        XCTAssertEqual(log.claim, "walter")
        let old = try! JSONDecoder().decode(RunLog.self, from: Data(#"{"pending":[],"mine":{}}"#.utf8))
        XCTAssertNil(old.account)
    }

    func testPeopleRunUnknown() throws {
        let json = #"{"run":"2026-12-01/kihei/10","hour":10,"going":[{"at":"10:30","n":2}],"went":1,"didntGo":0,"rated":null,"unknown":{"going":[{"at":"10:45","n":1}],"went":0,"didntGo":0,"rated":null}}"#
        let r = try JSONDecoder().decode(PeopleRun.self, from: Data(json.utf8))
        XCTAssertEqual(r.unknown?.summary, "going 10:45")
        XCTAssertEqual(Tally(going: r.going, went: r.went).summary, "going 10:30 ×2 · went 1")
        let old = #"{"run":"2026-12-01/kihei/10","hour":10,"going":[],"went":0,"didntGo":0,"rated":null}"#
        XCTAssertNil(try JSONDecoder().decode(PeopleRun.self, from: Data(old.utf8)).unknown)
    }

    func testVouch() {
        var log = RunLog()
        XCTAssertNil(log.devices)
        log.vouch = "0123456789abcdef0123456789abcdef"
        XCTAssertTrue(log.wantsWord)
        XCTAssertEqual(log.devices, ["0123456789abcdef0123456789abcdef"])
        log.vouched("0123456789abcdef0123456789abcdef")
        XCTAssertNil(log.vouch)
        XCTAssertFalse(log.wantsWord)
    }

    func testAckAndLostCounter() {
        var log = RunLog()
        log.record(.going, run: run, at: "10:30", seq: 1, now: now)
        log.record(.went, run: run, seq: 2, now: now)
        XCTAssertEqual(log.acked(1, issued: 2), 2)
        XCTAssertEqual(log.pending.map(\.seq), [2])
        // The server already had seq 57 from this key: renumber and resend.
        XCTAssertEqual(log.acked(57, issued: 2), 58)
        XCTAssertEqual(log.pending.map(\.seq), [58])
    }

    func testBatchEncodesWithoutNulls() throws {
        var log = RunLog()
        log.record(.went, run: run, seq: 1, now: now)
        let json = String(decoding: try JSONEncoder().encode(log.batch), as: UTF8.self)
        XCTAssertFalse(json.contains("score"))
        XCTAssertTrue(json.contains("\"cmd\":\"went\""))
    }

    func testClock() {
        XCTAssertEqual(RunClock.day(now), "2026-12-01")
        XCTAssertEqual(RunClock.run(day: "2026-12-01", spot: .kihei, at: "13:15"), "2026-12-01/kihei/13")
        XCTAssertEqual(RunClock.quarters(from: 8 * 60 + 1, to: 9 * 60), ["08:15", "08:30", "08:45", "09:00"])
    }

    func testPrune() {
        var log = RunLog()
        log.record(.went, run: "2026-11-28/kihei/09", seq: 1, now: now.addingTimeInterval(-3 * 86400))
        log.record(.went, run: run, seq: 2, now: now)
        log.prune(now: now)
        XCTAssertEqual(log.pending.map(\.seq), [2])
        XCTAssertEqual(Array(log.mine.keys), [run])
    }
}
