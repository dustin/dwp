@testable import DwpFeed
import Foundation
import XCTest

/// testcases/ at the top of the repo (dwp #151): the cases db/run-stats.sql,
/// the web and the Android feed run too, so the copies of each rule can't
/// drift apart. Read from the checkout, since SwiftPM resources must live
/// inside the target.
final class SharedCasesTests: XCTestCase {
    func testcase(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("testcases/\(name)"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testFoilIslands() throws {
        let doc = try testcase("foil-islands.json")
        let rule = try XCTUnwrap(doc["rule"] as? [String: Double])
        XCTAssertEqual(rule["foil_kmh"]! / 3.6, FoilIslands.foiling, accuracy: 1e-9)
        XCTAssertEqual(rule["bridge_s"], FoilIslands.bridge)
        XCTAssertEqual(rule["paddle_up_s"], FoilIslands.paddleUp)
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let points = c["points"] as! [[Double]]
            let expect = c["expect"] as! [String: Any]
            var f = FoilIslands()
            for p in points { f.add(t: p[0], v: p[1] / 3.6, meters: p[2]) }
            XCTAssertEqual(f.meters, (expect["foil_m"] as! NSNumber).doubleValue, accuracy: 1e-6, name)
            XCTAssertEqual(f.paddleUps, (expect["paddle_ups"] as! NSNumber).intValue, name)
        }
    }
}
