import XCTest

/// Swipes through the watch app's pages and back, a few rounds: each page
/// must come up within a time limit, so a page that stalls a swipe fails the
/// test instead of passing slowly. apps/apple/test runs it;
/// apps/apple/profile runs it under Instruments to show what each swipe costs.
///
/// From the environment (xcodebuild passes TEST_RUNNER_<name> as <name>):
/// DWP_PROFILE_WAIT, seconds to wait after launch so the recorder can attach;
/// DWP_SWIPE_ROUNDS, how many times across and back (default 2);
/// DWP_PROFILE_HOLD, seconds to keep the app open after the swipes, so the
/// recorder stops on its own time limit with the app still alive (a trace
/// whose app was killed under it comes out unreadable).
final class SwipeTests: XCTestCase {
    static let launchLimit: TimeInterval = 5
    /// A swipe must land on the next page this soon (simulator, generous).
    static let stepLimit: TimeInterval = 2
    /// From the swipe to the app idle again (XCTest waits for that before
    /// each step): longer means the page did slow work after it came up.
    static let busyLimit: TimeInterval = 2.5
    /// The spots and buoys open from the pick page now (dwp #87), not as pages.
    static let pages = ["page-pick", "page-out", "page-you"]

    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testSwipeThroughPages() throws {
        let env = ProcessInfo.processInfo.environment
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["page-pick"].waitForExistence(timeout: Self.launchLimit),
                      "pick page not up within \(Self.launchLimit) s")
        if let wait = env["DWP_PROFILE_WAIT"].flatMap(Double.init) { Thread.sleep(forTimeInterval: wait) }
        let rounds = env["DWP_SWIPE_ROUNDS"].flatMap(Int.init) ?? 2
        var times: [(String, Double)] = []
        for _ in 0..<rounds {
            for left in [true, false] {
                for _ in 0..<(Self.pages.count - 1) {
                    let from = try XCTUnwrap(shown(), "no page on screen")
                    let start = Date()
                    left ? app.swipeLeft() : app.swipeRight()
                    XCTAssertTrue(wait { self.shown().map { $0 != from } ?? false },
                                  "swipe \(left ? "left" : "right") from \(from) didn't land within \(Self.stepLimit) s")
                    let took = Date().timeIntervalSince(start)
                    let to = shown() ?? "?"
                    let step = "\(from) → \(to)"
                    print(String(format: "swipe %@: %.2f s", step, took))
                    times.append((step, took))
                }
            }
        }
        if let hold = env["DWP_PROFILE_HOLD"].flatMap(Double.init) { Thread.sleep(forTimeInterval: hold) }
        let sorted = times.sorted { $0.1 < $1.1 }
        print(String(format: "swipes: %d, median %.2f s, slowest %.2f s (%@)", times.count,
                     sorted[sorted.count / 2].1, sorted.last?.1 ?? 0, sorted.last?.0 ?? ""))
        for (step, took) in times where took > Self.busyLimit {
            XCTFail(String(format: "swipe %@ kept the app busy %.2f s (limit %.1f s)", step, took, Self.busyLimit))
        }
    }

    /// The page on screen: the one whose element can be hit.
    private func shown() -> String? {
        Self.pages.first { id in
            let e = app.descendants(matching: .any)[id].firstMatch
            return e.exists && e.isHittable
        }
    }

    private func wait(_ cond: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(Self.stepLimit)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return cond()
    }
}
