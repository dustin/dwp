import XCTest
@testable import DwpFeed

/// Trusting escorts on the watch on top of the phone's list (TrustEdit).
final class TrustTests: XCTestCase {
    func testWatchEditsOnTopOfThePhonesList() {
        let phone = ["Boat"]
        var edits = Trust.adding([], TrustEdit(name: "Ski", on: true, seq: 1))
        edits = Trust.adding(edits, TrustEdit(name: "boat", on: false, seq: 2))
        XCTAssertEqual(Trust.apply(phone, edits), ["Ski"])
        // A later change for the same escort replaces the earlier one.
        edits = Trust.adding(edits, TrustEdit(name: "Ski", on: false, seq: 3))
        XCTAssertEqual(edits.count, 2)
        XCTAssertEqual(Trust.apply(phone, edits), [])
    }

    func testCrewMatesTrustedOnlyWhenTurnedOn() {
        let crew: Set<String> = ["walter", "apphia"]
        XCTAssertEqual(Trust.effective(["Boat"], crewRiders: crew, crews: false), ["Boat"])
        XCTAssertEqual(Trust.effective(["Walter"], crewRiders: crew, crews: true), ["Walter", "apphia"])
        XCTAssertTrue(Trust.byCrew(["Boat"], "Walter", crewRiders: crew, crews: true))
        XCTAssertFalse(Trust.byCrew(["walter"], "Walter", crewRiders: crew, crews: true))
        XCTAssertFalse(Trust.byCrew([], "Walter", crewRiders: crew, crews: false))
        XCTAssertFalse(Trust.byCrew([], "Swift-honu", crewRiders: crew, crews: true))
    }
}
