import XCTest
@testable import DwpFeed

final class RiderHueTests: XCTestCase {
    func testHex() {
        let c = RiderHue.orange.rgb
        XCTAssertEqual(c.red, 1, accuracy: 0.001)
        XCTAssertEqual(c.green, 159.0 / 255, accuracy: 0.001)
        XCTAssertEqual(c.blue, 10.0 / 255, accuracy: 0.001)
    }

    func testPicksDropUnknownAndLowercase() {
        let p = RiderHue.picks(["Walter": "orange", "jeff": "plaid"])
        XCTAssertEqual(p, ["walter": .orange])
    }

    func testOf() {
        let raw = ["walter": "cyan"]
        XCTAssertEqual(RiderHue.of("Walter", in: raw), .cyan)
        XCTAssertNil(RiderHue.of("jeff", in: raw))
        XCTAssertNil(RiderHue.of("walter", in: nil))
    }
}
