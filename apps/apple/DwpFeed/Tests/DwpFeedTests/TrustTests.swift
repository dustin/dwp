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
}
