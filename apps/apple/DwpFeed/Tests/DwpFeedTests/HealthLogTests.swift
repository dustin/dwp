import XCTest
@testable import DwpFeed

final class HealthLogTests: XCTestCase {
    private func item(_ id: String, _ t: Double, wanted: Bool = true, hash: String = "h") -> HealthLog.Item {
        HealthLog.Item(id: id, start: Date(timeIntervalSince1970: t), end: Date(timeIntervalSince1970: t + 3000),
                       source: "Workout", chips: [], hash: hash, wanted: wanted)
    }

    func testStates() {
        let runs = RunWindows(runs: [RunSpan(start: 1000, end: 4600, label: "A → B", health: true),
                                     RunSpan(start: 100_000, end: 103_000)])
        var log = HealthLog()
        log.take(item("on", 1000))
        log.markSent("on", hash: "h")
        log.take(item("wait", 100_000))
        log.markSent("wait", hash: "h")
        log.take(item("send", 100_000, hash: "new"))
        log.take(item("none", 50_000, wanted: false, hash: ""))
        XCTAssertEqual(HealthLog.state(log.items["on"]!, runs: runs), .onRun)
        XCTAssertEqual(HealthLog.state(log.items["wait"]!, runs: runs), .waitingForSite)
        XCTAssertEqual(HealthLog.state(log.items["send"]!, runs: runs), .toSend)
        XCTAssertEqual(HealthLog.state(log.items["none"]!, runs: runs), .noRun)
        // Taking a workout again keeps what was sent; a change makes it go again.
        log.take(item("on", 1000, hash: "h2"))
        XCTAssertEqual(log.items["on"]?.sent, "h")
        XCTAssertEqual(HealthLog.state(log.items["on"]!, runs: runs), .toSend)
        XCTAssertEqual(log.counts(runs: runs)[.toSend], 2)
    }

    func testMonths() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        var log = HealthLog()
        log.take(item("dec", 1_796_868_000))  // 2026-12-09
        log.take(item("nov", 1_795_000_000))  // 2026-11
        log.take(item("nov2", 1_794_900_000))
        let m = log.months(runs: RunWindows(), calendar: cal)
        XCTAssertEqual(m.map(\.month), ["2026-12", "2026-11"])
        XCTAssertEqual(m[1].items.map(\.id), ["nov", "nov2"])
        XCTAssertEqual(m[1].counts[.toSend], 2)
    }
}
