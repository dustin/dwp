import XCTest

/// The navigation walk: from the You page, tap every link that says what it
/// opens (.opens in the app), check that the screen that comes up says it is
/// that screen (.screenName), go on into it, then Back and check the screen
/// it came from is showing again. Only links are tapped, never buttons.
///
/// The app runs with DWP_WALK (Phone/Walk.swift): dwp-api is refused, runs
/// and uploads live in a throwaway folder, and it shows itself as linked to
/// DWP_WALK_RIDER (dustin unless TEST_RUNNER_DWP_WALK_RIDER says otherwise),
/// reading that rider's real published files. Nothing it does reaches the
/// server or the simulator's own state.
///
/// Each step prints "walk: ✔ you → uploads → upload:…" to the log; every
/// wrong screen is a failure of its own, and the walk carries on.
final class WalkTests: XCTestCase {
    /// How many links deep from You.
    static let maxDepth = 2
    /// Each screen must be up this soon after a tap.
    static let stepLimit: TimeInterval = 5
    /// Swipes to look for links further down a screen.
    static let maxSwipes = 8

    let app = XCUIApplication()
    private var steps = 0

    override func setUp() {
        continueAfterFailure = true
    }

    func testYouLinksOpenWhatTheySay() {
        app.launchEnvironment["DWP_WALK"] = "1"
        app.launchEnvironment["DWP_WALK_RIDER"] = ProcessInfo.processInfo.environment["DWP_WALK_RIDER"] ?? "dustin"
        // A permission alert would cover the screens: say no and carry on.
        addUIInterruptionMonitor(withDescription: "permission alert") { alert in
            for b in ["Don’t Allow", "Don't Allow", "Not Now", "Cancel"] where alert.buttons[b].exists {
                alert.buttons[b].tap()
                return true
            }
            return false
        }
        app.launch()

        let bar = app.tabBars.buttons["You"].firstMatch
        let tab = bar.waitForExistence(timeout: 3) ? bar : app.buttons["You"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: Self.stepLimit), "no You tab")
        tab.tap()
        guard showing("you") else {
            XCTFail("You page doesn't say screen:you; showing \(screens())")
            return
        }
        // Rider data loads from CloudFront after the page is up.
        sleep(3)
        walk(from: ["you"], depth: 0)
        print("walk: \(steps) links followed")
        XCTAssertGreaterThan(steps, 0, "no declared links found on the You page")
    }

    /// Follow each link on the screen at the end of `path`.
    private func walk(from path: [String], depth: Int) {
        guard depth < Self.maxDepth, let here = path.last else { return }
        for link in links() {
            let target = String(link.dropFirst("open:".count))
            let trail = (path + [target]).joined(separator: " → ")
            guard reveal(link) else {
                XCTFail("\(trail): link not found on \(here) again after coming back")
                continue
            }
            app.descendants(matching: .any)[link].firstMatch.tap()
            steps += 1
            if showing(target) {
                print("walk: ✔ \(trail)")
                walk(from: path + [target], depth: depth + 1)
            } else {
                XCTFail("\(trail): opened \(screens()) instead")
            }
            back()
            if !showing(here) {
                XCTFail("\(trail): Back showed \(screens()), not \(here)")
                // Get back to where the walk was, or stop this branch.
                back()
                if !showing(here) { return }
            }
        }
    }

    /// The links on this screen, top to bottom, scrolling to find them all;
    /// of links to many things of one kind (run:…, upload:…) only the first.
    private func links() -> [String] {
        var seen: [String] = []
        var kinds = Set<String>()
        var stale = 0
        var swipes = 0
        for _ in 0...Self.maxSwipes {
            let ids = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'open:'"))
                .allElementsBoundByIndex.map(\.identifier)
            let before = seen.count
            for id in ids where !seen.contains(id) {
                let kind = id.split(separator: ":").prefix(2).joined(separator: ":")
                if id.split(separator: ":").count > 2 {
                    if kinds.contains(kind) { continue }
                    kinds.insert(kind)
                }
                seen.append(id)
            }
            stale = seen.count == before ? stale + 1 : 0
            if stale >= 1 { break }
            app.swipeUp()
            swipes += 1
        }
        toTop(swipes)
        return seen
    }

    /// Scroll until the link is on screen and can be tapped.
    private func reveal(_ link: String) -> Bool {
        let e = app.descendants(matching: .any)[link].firstMatch
        if e.exists && e.isHittable { return true }
        for _ in 0...Self.maxSwipes {
            app.swipeUp()
            if e.exists && e.isHittable { return true }
        }
        toTop(Self.maxSwipes + 1)
        for _ in 0...Self.maxSwipes {
            if e.exists && e.isHittable { return true }
            app.swipeUp()
        }
        return false
    }

    private func toTop(_ swipes: Int) {
        for _ in 0..<swipes { app.swipeDown() }
    }

    private func back() {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists { b.tap() }
    }

    /// The screen named `name` comes up within the step limit, and is the
    /// only screen showing.
    private func showing(_ name: String) -> Bool {
        let deadline = Date().addingTimeInterval(Self.stepLimit)
        while Date() < deadline {
            if screens() == [name] { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// Every screen that says what it is, as now in the accessibility tree.
    private func screens() -> [String] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'screen:'"))
            .allElementsBoundByIndex.map { String($0.identifier.dropFirst("screen:".count)) }
    }
}
