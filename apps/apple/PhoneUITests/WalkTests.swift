import XCTest

/// The navigation walk: from a tab's first screen, tap everything that says
/// what it leads to and check that's what came up.
/// - `.opens(x)` (links, and buttons that push): the screen that comes up
///   must say it is x (`.screenName`), and be the only screen showing. The
///   walk goes on into it, then Back must show the screen it came from.
/// - `.presents(x)` (buttons that open a sheet): the sheet must say it is x;
///   the walk closes it with Cancel, or a swipe down, never anything else.
/// - `.menuName(x)`: a menu whose `.presents` items the walk opens one by one.
/// Nothing else is tapped.
///
/// The app runs with DWP_WALK (Phone/Walk.swift): dwp-api is refused, runs,
/// uploads and edits live in a throwaway folder, and it shows itself as
/// linked to DWP_WALK_RIDER (dustin unless TEST_RUNNER_DWP_WALK_RIDER says
/// otherwise), reading that rider's real published files. Nothing it does
/// reaches the server or the simulator's own state.
///
/// Each step prints "walk: ✔ you → uploads → upload:…" to the log; every
/// wrong screen is a failure of its own, and the walk carries on.
final class WalkTests: XCTestCase {
    /// How many links deep from the tab's first screen.
    static let maxDepth = 2
    /// Each screen must be up this soon after a tap.
    static let stepLimit: TimeInterval = 5
    /// Swipes to look for links further down a screen.
    static let maxSwipes = 8

    let app = XCUIApplication()
    private var steps = 0
    /// Why reveal last failed, for the failure message.
    private var lastMiss = ""

    override func setUp() {
        continueAfterFailure = true
        // A walk is long; apps/apple/test stops other UI tests after 60 s.
        executionTimeAllowance = 300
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
    }

    func testYou() {
        walkTab("You", root: "you")
    }

    func testRuns() {
        walkTab("Runs", root: "runs")
    }

    /// Each spot page, then the buoy list: the segments only switch the page.
    func testConditions() {
        guard open(tab: "Conditions", root: "conditions") else { return }
        for page in ["Kīhei", "Maliko", "Buoys"] {
            let b = app.buttons[page].firstMatch
            guard b.waitForExistence(timeout: Self.stepLimit) else {
                XCTFail("no \(page) page button")
                continue
            }
            b.tap()
            sleep(2)
            walk(from: ["conditions(\(page))"], screen: "conditions", depth: 0)
        }
        finish("Conditions")
    }

    private func walkTab(_ tab: String, root: String) {
        guard open(tab: tab, root: root) else { return }
        walk(from: [root], screen: root, depth: 0)
        finish(tab)
    }

    private func open(tab: String, root: String) -> Bool {
        let bar = app.tabBars.buttons[tab].firstMatch
        let b = bar.waitForExistence(timeout: 3) ? bar : app.buttons[tab].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: Self.stepLimit), "no \(tab) tab")
        b.tap()
        guard showing(root) else {
            XCTFail("\(tab) tab doesn't say screen:\(root); showing \(screens())")
            return false
        }
        // The rider's data loads from CloudFront after the page is up.
        sleep(3)
        return true
    }

    private func finish(_ tab: String) {
        print("walk: \(tab): \(steps) steps")
        XCTAssertGreaterThan(steps, 0, "nothing declared to follow on \(tab)")
    }

    /// Follow everything declared on `screen`, the end of `path`.
    private func walk(from path: [String], screen here: String, depth: Int) {
        guard depth < Self.maxDepth else { return }
        for item in declared() {
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            let (kind, target) = (parts[0], parts.count > 1 ? parts[1] : "")
            let trail = (path + [target]).joined(separator: " → ")
            guard reveal(item) else {
                XCTFail("\(trail): \(item) not on screen on \(here) (\(lastMiss))")
                continue
            }
            switch kind {
            case "open":
                tap(item)
                if showing(target) {
                    print("walk: ✔ \(trail)")
                    walk(from: path + [target], screen: target, depth: depth + 1)
                } else {
                    XCTFail("\(trail): opened \(screens()) instead")
                }
                back()
                if !showing(here) {
                    XCTFail("\(trail): Back showed \(screens()), not \(here)")
                    back()
                    if !showing(here) { return }
                }
            case "present":
                tap(item)
                present(target, trail: trail, here: here)
            case "menu":
                tap(item)
                sleep(1)
                let entries = ids("present:")
                if entries.isEmpty { print("walk: \(trail): menu has no declared items") }
                for (n, entry) in entries.enumerated() {
                    if n > 0 {
                        guard reveal(item) else { break }
                        tap(item)
                        sleep(1)
                    }
                    let name = String(entry.dropFirst("present:".count))
                    let e = app.descendants(matching: .any)[entry].firstMatch
                    guard e.waitForExistence(timeout: Self.stepLimit) else {
                        XCTFail("\(trail): \(name) gone from the menu")
                        continue
                    }
                    e.tap()
                    steps += 1
                    present(name, trail: (path + [target, name]).joined(separator: " → "), here: here)
                }
            default:
                break
            }
        }
    }

    /// A sheet named `name` came up over `here`: check it, close it, and
    /// check `here` is back.
    private func present(_ name: String, trail: String, here: String) {
        if appears(name) {
            print("walk: ✔ \(trail) (sheet)")
        } else {
            XCTFail("\(trail): presented \(screens()) instead")
        }
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            let sheet = app.descendants(matching: .any)["screen:" + name].firstMatch
            (sheet.exists ? sheet : app.windows.firstMatch).swipeDown(velocity: .fast)
        }
        if !showing(here) {
            XCTFail("\(trail): closing the sheet left \(screens()), not \(here)")
        }
    }

    /// Tap the middle of the visible element (not .tap(), which waits for
    /// isHittable).
    private func tap(_ id: String) {
        let e = onScreen(id) ?? app.descendants(matching: .any)[id].firstMatch
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        steps += 1
    }

    /// What this screen declares, top to bottom, scrolling to find it all; of
    /// many things of one kind (run:…, upload:…) only the first.
    private func declared() -> [String] {
        var seen: [String] = []
        var kinds = Set<String>()
        var swipes = 0
        for _ in 0...Self.maxSwipes {
            let before = seen.count
            for id in ids("open:") + ids("present:") + ids("menu:") where !seen.contains(id) {
                let parts = id.split(separator: ":")
                if parts.count > 2 {
                    let kind = parts.prefix(2).joined(separator: ":")
                    if kinds.contains(kind) { continue }
                    kinds.insert(kind)
                }
                seen.append(id)
            }
            if seen.count == before { break }
            scroll(up: true)
            swipes += 1
        }
        toTop(swipes)
        return seen
    }

    /// Scroll until the element is on screen and can be tapped.
    /// Scroll until the element is on screen, between the navigation bar
    /// and the tab bar. Not isHittable: it said no for a filter chip on Runs
    /// and a run on Achievements that were in plain view at the top.
    private func reveal(_ id: String) -> Bool {
        if onScreen(id) != nil { return true }
        for _ in 0...Self.maxSwipes {
            scroll(up: true)
            if onScreen(id) != nil { return true }
        }
        toTop(Self.maxSwipes + 1)
        for _ in 0...Self.maxSwipes {
            if onScreen(id) != nil { return true }
            scroll(up: true)
        }
        let all = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
        lastMiss = "matches: " + all.map { "\($0.elementType.rawValue) \($0.frame) hittable \($0.isHittable)" }
            .joined(separator: "; ") + "; visible band \(band())"
        return false
    }

    /// The element with this identifier whose middle is in the visible band.
    private func onScreen(_ id: String) -> XCUIElement? {
        let b = band()
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.first { e in
            let f = e.frame
            return f.width > 0 && f.height > 0 && f.midY > b.lowerBound && f.midY < b.upperBound
                && f.midX > 0 && f.midX < app.frame.maxX
        }
    }

    /// From under the navigation bar (search field included) to above the tab bar.
    private func band() -> ClosedRange<CGFloat> {
        let nav = app.navigationBars.firstMatch
        let tabs = app.tabBars.firstMatch
        let top = nav.exists ? nav.frame.maxY : app.frame.minY + 60
        let bottom = tabs.exists ? tabs.frame.minY : app.frame.maxY - 60
        return top...max(top, bottom)
    }

    private func toTop(_ swipes: Int) {
        for _ in 0..<swipes { scroll(up: false) }
    }

    /// Drag in the lower part of the screen: app.swipeUp() swipes the
    /// middle, which on Conditions is today's pick, which doesn't scroll, so
    /// the spot page's links below never came into view.
    private func scroll(up: Bool) {
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        if up {
            low.press(forDuration: 0.05, thenDragTo: high)
        } else {
            high.press(forDuration: 0.05, thenDragTo: low)
        }
    }

    private func back() {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists { b.tap() }
    }

    /// The screen named `name` comes up within the step limit, and is the
    /// only screen showing.
    private func showing(_ name: String) -> Bool {
        wait { self.screens() == [name] }
    }

    /// A sheet named `name` comes up within the step limit (what it covers
    /// stays in the tree).
    private func appears(_ name: String) -> Bool {
        wait { self.screens().contains(name) }
    }

    private func wait(_ cond: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(Self.stepLimit)
        while Date() < deadline {
            if cond() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// Every screen that says what it is, as now in the accessibility tree.
    private func screens() -> [String] {
        var names: [String] = []
        for id in ids("screen:") {
            let n = String(id.dropFirst("screen:".count))
            if !names.contains(n) { names.append(n) }
        }
        return names
    }

    /// Identifiers with this prefix, read from one snapshot of the tree, so a
    /// screen animating away mid-read can't fail the lookup.
    private func ids(_ prefix: String) -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        var found: [String] = []
        var stack: [XCUIElementSnapshot] = [root]
        while let e = stack.popLast() {
            if e.identifier.hasPrefix(prefix) { found.append(e.identifier) }
            stack.append(contentsOf: e.children.reversed())
        }
        return found
    }
}
