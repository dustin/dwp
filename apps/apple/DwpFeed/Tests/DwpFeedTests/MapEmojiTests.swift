@testable import DwpFeed
import XCTest

final class MapEmojiTests: XCTestCase {
    /// The same cases as dwp-api's FeedSpec ("takes a rider's map emoji").
    func testWhatDwpApiTakes() {
        XCTAssertEqual(["🦈", "🏄‍♀️", "🛥️", "⚠️", "D", "🦈 shark", ""].map(MapEmoji.ok),
                       [true, false, false, false, false, false, false])
        XCTAssertTrue(MapEmoji.suggestions.allSatisfy(MapEmoji.ok))
    }

    func testSentWithTheBatchButNotByAFiller() throws {
        let own = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                    ended: false, emoji: "🦈"))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: own) as! [String: Any])["emoji"] as? String, "🦈")
        let none = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                     ended: false))
        XCTAssertTrue((try JSONSerialization.jsonObject(with: none) as! [String: Any])["emoji"] is NSNull)
        let filler = try JSONEncoder().encode(LiveBody(key: "k", session: "s", spot: nil, started: 0, points: [],
                                                       ended: false, emoji: "🦈", filler: true))
        XCTAssertNil((try JSONSerialization.jsonObject(with: filler) as! [String: Any])["emoji"])
    }
}
