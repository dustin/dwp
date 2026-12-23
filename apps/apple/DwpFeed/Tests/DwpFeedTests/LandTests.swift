@testable import DwpFeed
import Foundation
import XCTest

/// The run screen's Land and Beach fields (#119). The distance math itself
/// is held to testcases/land-distance.json in SharedCasesTests.
final class LandTests: XCTestCase {
    let square = Land(rings: [[[-156.46, 20.79], [-156.44, 20.79], [-156.44, 20.81], [-156.46, 20.81], [-156.46, 20.79]]])
    let beaches = [Beach(name: "Kaʻa", region: "Maui North Shore", lat: 20.80, lon: -156.42),
                   Beach(name: "Far", region: nil, lat: 21.5, lon: -157.0)]

    func testBundledOutlinesDecode() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/DwpFeed/Resources/islands.json")
        let land = try XCTUnwrap(Land.decode(try Data(contentsOf: url)))
        XCTAssertGreaterThan(land.rings.count, 5)
        // Kahului, inland: on land.
        XCTAssertEqual(land.nearest(lat: 20.87, lon: -156.46)?.meters, 0)
        // A couple of km off Kanaha: land to the south.
        let off = try XCTUnwrap(land.nearest(lat: 20.93, lon: -156.44))
        XCTAssertGreaterThan(off.meters, 500)
        XCTAssertLessThan(off.meters, 5000)
        let b = try XCTUnwrap(off.bearing)
        XCTAssertTrue(b > 120 && b < 240, "\(b)")
    }

    func testWhereabouts() {
        let w = Whereabouts(lat: 20.80, lon: -156.43, land: square, beaches: beaches)
        XCTAssertEqual(w.beach, "Kaʻa")
        XCTAssertEqual(w.beachMeters ?? 0, 1040, accuracy: 10)
        XCTAssertEqual(w.beachBearing ?? 0, 90, accuracy: 1)
        XCTAssertEqual(w.land?.meters ?? 0, 1040.6, accuracy: 0.5)
        XCTAssertEqual(w.land?.bearing ?? 0, 270, accuracy: 0.1)
    }

    func testFields() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var n = RunNow(now: t, started: t, lastFixAt: t)
        XCTAssertEqual(Slot(.land).shown(n), FieldShown("--", "", dim: true, note: "No GPS fix"))

        n.whereabouts = Whereabouts(lat: 20.80, lon: -156.43, land: square, beaches: beaches)
        n.heading = 180
        let land = Slot(.land).shown(n)
        XCTAssertEqual(land.value, "1.0")
        XCTAssertEqual(land.unit, "km")
        XCTAssertEqual(land.note, "270°")
        XCTAssertEqual(land.arrow ?? -1, 90, accuracy: 0.1)  // west, facing south: to the right
        XCTAssertFalse(land.dim)

        let beach = Slot(.beach).shown(n)
        XCTAssertEqual(beach.label, "KAʻA")
        XCTAssertEqual(beach.note, "090°")
        XCTAssertEqual(beach.unit, "km")

        n.whereabouts = Whereabouts(lat: 20.80, lon: -156.45, land: square, beaches: beaches)
        XCTAssertEqual(Slot(.land).shown(n), FieldShown("0", "m", note: "On land"))

        n.whereabouts = Whereabouts(lat: 20.80, lon: -156.43, land: nil, beaches: [])
        XCTAssertEqual(Slot(.land).shown(n).note, "Loading…")
        XCTAssertEqual(Slot(.beach).shown(n).note, "No beaches")

        n.whereabouts = Whereabouts(lat: 20.80, lon: -156.43, land: square, beaches: beaches)
        n.now = t.addingTimeInterval(60)
        XCTAssertTrue(Slot(.land).shown(n).dim)
    }
}
