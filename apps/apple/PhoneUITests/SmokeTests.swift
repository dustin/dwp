import XCTest

/// The basics, fast: the app opens to its main screen quickly, switches spot
/// pages, opens and closes Record, and switches tabs. Every step has a
/// short time limit, so a hang fails the test instead of passing slowly.
/// Run by the "iPhone app" workflow (.github/workflows/apple.yml) on demand.
final class SmokeTests: XCTestCase {
    /// The main screen must be up and answering this soon after launch (cold,
    /// in a simulator: the test launch itself takes part of it).
    static let launchLimit: TimeInterval = 2
    /// Each tap must be answered this soon.
    static let stepLimit: TimeInterval = 3

    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testOpensFastAndEveryScreenAnswers() {
        let start = Date()
        app.launch()
        XCTAssertTrue(app.staticTexts["TODAY'S PICK"].waitForExistence(timeout: Self.launchLimit),
                      "main screen not up within \(Self.launchLimit) s")
        let launch = Date().timeIntervalSince(start)
        print("launch to main screen: \(String(format: "%.2f", launch)) s")

        // Spot pages and the buoy list.
        for spot in ["Maliko", "Buoys", "Kīhei"] {
            let b = app.buttons[spot].firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: Self.stepLimit), "no \(spot) tab")
            b.tap()
            XCTAssertTrue(wait { b.isSelected }, "\(spot) didn't become the page")
        }

        // Record opens and closes; each tab answers (dwp #103).
        open("Record a run", closeWith: "Cancel", expect: "Start")
        for tab in ["Live", "Runs", "You", "Conditions"] {
            // a bottom tab bar on a phone; on a wide screen (iPad, the Duo) the
            // tabs float at the top and aren't a tab bar to XCUITest
            let bar = app.tabBars.buttons[tab].firstMatch
            let b = bar.waitForExistence(timeout: 1) ? bar : app.buttons[tab].firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: Self.stepLimit), "no \(tab) tab")
            b.tap()
            XCTAssertTrue(wait { b.isSelected }, "\(tab) tab didn't open")
        }

        // Still answering after all that.
        XCTAssertTrue(app.buttons["Maliko"].firstMatch.isHittable)
    }

    private func open(_ button: String, closeWith close: String, expect: String?) {
        let b = app.buttons[button].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: Self.stepLimit), "no \(button) button")
        b.tap()
        if let expect {
            XCTAssertTrue(app.descendants(matching: .any)[expect].firstMatch.waitForExistence(timeout: Self.stepLimit),
                          "\(button): \(expect) not shown within \(Self.stepLimit) s")
        }
        let c = app.buttons[close].firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: Self.stepLimit), "\(button): no \(close)")
        c.tap()
        XCTAssertTrue(b.waitForExistence(timeout: Self.stepLimit) && wait { b.isHittable },
                      "\(button): main screen not back within \(Self.stepLimit) s")
    }

    private func wait(_ cond: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(Self.stepLimit)
        while Date() < deadline {
            if cond() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return cond()
    }
}
