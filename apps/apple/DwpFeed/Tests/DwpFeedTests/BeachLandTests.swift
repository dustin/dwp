import XCTest
@testable import DwpFeed

final class BeachLandTests: XCTestCase {
    /// A straight coast along latitude 20.9, its edge running west, so the
    /// land (on its left) is to the south.
    let land = BeachLand(beaches: [
        .init(name: "Ka'a", box: [20.89, -156.46, 20.91, -156.44],
              edges: [20.9, -156.43, 20.9, -156.47]),
    ])

    func testPlaces() {
        XCTAssertEqual(land.place(lat: 20.899, lon: -156.45), .land("Ka'a"))      // ~111 m inland
        XCTAssertEqual(land.place(lat: 20.901, lon: -156.45), .water("Ka'a"))     // ~111 m out
        XCTAssertEqual(land.place(lat: 20.9001, lon: -156.45), .shore("Ka'a"))    // ~11 m out
        XCTAssertEqual(land.place(lat: 20.95, lon: -156.45), .away)               // out of the box
    }

    func testDecodesPublishedShape() throws {
        let json = #"{"v":1,"margin_m":300,"beaches":[{"name":"Ka'a","box":[20.89,-156.46,20.91,-156.44],"edges":[20.9,-156.43,20.9,-156.47]}]}"#
        let l = try XCTUnwrap(BeachLand.decode(Data(json.utf8)))
        XCTAssertEqual(l, land)
    }

    func testAsksOnceAfterWaterThenLand() {
        var a = LandAsk()
        // Walking from the car to the water: land first asks nothing.
        for t in 0..<120 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .land("Ka'a"))) }
        for t in 120..<200 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .water("Ka'a"))) }
        for t in 200..<2000 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .away)) }
        // Ashore: a minute on land, then the ask.
        var asked: [String] = []
        for t in 2000..<2200 {
            if let b = a.take(t: Double(t), accuracy: 5, place: .land("Kanaha")) { asked.append(b) }
        }
        XCTAssertEqual(asked, ["Kanaha"])
        // Back on the water, and ashore again: asks again.
        _ = a.take(t: 2300, accuracy: 5, place: .water("Kanaha"))
        var again: String?
        for t in 2400...2460 { again = a.take(t: Double(t), accuracy: 5, place: .land("Kanaha")) ?? again }
        XCTAssertEqual(again, "Kanaha")
    }

    func testShoreAndRoughFixesDontCount() {
        var a = LandAsk()
        _ = a.take(t: 0, accuracy: 5, place: .water("Ka'a"))
        for t in 1..<100 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .shore("Ka'a"))) }
        for t in 100..<200 { XCTAssertNil(a.take(t: Double(t), accuracy: 60, place: .land("Ka'a"))) }
        // A break in being on land starts the minute again.
        for t in 200..<250 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .land("Ka'a"))) }
        XCTAssertNil(a.take(t: 250, accuracy: 5, place: .shore("Ka'a")))
        for t in 251..<300 { XCTAssertNil(a.take(t: Double(t), accuracy: 5, place: .land("Ka'a"))) }
        XCTAssertEqual(a.take(t: 311, accuracy: 5, place: .land("Ka'a")), "Ka'a")
    }

    func testAwayLongEnoughArms() {
        var a = LandAsk()
        for t in 0...300 { _ = a.take(t: Double(t), accuracy: 5, place: .away) }
        XCTAssertTrue(a.armed)
    }
}
