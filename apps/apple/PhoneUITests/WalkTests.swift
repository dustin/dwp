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

    override func setUp() {
        continueAfterFailure = true
        // A walk is long; apps/apple/test stops other UI tests after 60 s.
        executionTimeAllowance = 300
        app.launchEnvironment["DWP_WALK"] = "1"
        app.launchEnvironment["DWP_WALK_RIDER"] = ProcessInfo.processInfo.environment["DWP_WALK_RIDER"] ?? "dustin"
        // apps/apple/test's per-screen timing (TEST_RUNNER_DWP_TIMING_DIR).
        if let dir = ProcessInfo.processInfo.environment["DWP_TIMING_DIR"] {
            app.launchEnvironment["DWP_TIMING_DIR"] = dir
        }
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

    /// Follow everything declared on `screen`, the end of `path`, top to
    /// bottom: what's in view, then scroll on, until a scroll shows nothing
    /// new. Of many things of one kind (run:…, upload:…) only the first.
    private func walk(from path: [String], screen here: String, depth: Int) {
        guard depth < Self.maxDepth else { return }
        var done = Set<String>()
        var kinds = Set<String>()
        var lastInView: [String] = []
        for _ in 0...Self.maxSwipes {
            let inView = marks(["open:", "present:", "menu:"]).map(\.id)
            for item in inView where !done.contains(item) {
                done.insert(item)
                let parts = item.split(separator: ":")
                if parts.count > 2 {
                    let kind = parts.prefix(2).joined(separator: ":")
                    if kinds.contains(kind) { continue }
                    kinds.insert(kind)
                }
                guard follow(item, path: path, here: here, depth: depth) else { return }
            }
            if inView == lastInView { break }  // the scroll moved nothing: the end
            lastInView = inView
            scroll()
        }
    }

    /// Tap one declared item on `here` and check what it led to. False when
    /// the walk can't get back to `here`.
    private func follow(_ item: String, path: [String], here: String, depth: Int) -> Bool {
        let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
        let (kind, target) = (parts[0], parts.count > 1 ? parts[1] : "")
        let trail = (path + [target]).joined(separator: " → ")
        // A menu's items are what appears once it's open.
        let presentBefore = kind == "menu" ? Set(marks(["present:"], anywhere: true).map(\.id)) : []
        guard tap(item) else {
            XCTFail("\(trail): \(item) went out of view on \(here)")
            return true
        }
        switch kind {
        case "open":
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
                return showing(here)
            }
        case "present":
            present(target, trail: trail, here: here)
        case "menu":
            let entries = waitFor { self.marks(["present:"], anywhere: true).map(\.id).filter { !presentBefore.contains($0) } }
            if entries.isEmpty { print("walk: \(trail): menu has no declared items") }
            for (n, entry) in entries.enumerated() {
                if n > 0 {
                    guard tap(item) else { break }
                    _ = waitFor { self.marks([entry], anywhere: true).map(\.id) }
                }
                let name = String(entry.dropFirst("present:".count))
                guard tap(entry, anywhere: true) else {
                    XCTFail("\(trail): \(name) gone from the menu")
                    continue
                }
                present(name, trail: (path + [target, name]).joined(separator: " → "), here: here)
            }
        default:
            break
        }
        return true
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

    /// Tap the middle of the declared item where it is now (not .tap(),
    /// which waits on isHittable: it said no for things in plain view).
    private func tap(_ id: String, anywhere: Bool = false) -> Bool {
        guard let m = marks([id], anywhere: anywhere).first(where: { $0.id == id }) else { return false }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: m.frame.midX, dy: m.frame.midY)).tap()
        steps += 1
        return true
    }

    /// Declared things with these prefixes in view, top to bottom, from one
    /// snapshot: between the navigation bar and the tab bar, except toolbar
    /// menus (in the navigation bar) and, with `anywhere`, menus' items.
    private func marks(_ prefixes: [String], anywhere: Bool = false) -> [(id: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var nav = CGRect.null, tabs = CGRect.null
        var found: [(id: String, frame: CGRect)] = []
        var stack: [XCUIElementSnapshot] = [root]
        while let e = stack.popLast() {
            if e.elementType == .navigationBar, nav.isNull { nav = e.frame }
            if e.elementType == .tabBar, tabs.isNull { tabs = e.frame }
            if prefixes.contains(where: { e.identifier.hasPrefix($0) }), !found.contains(where: { $0.id == e.identifier }),
               e.frame.width > 0, e.frame.height > 0 {
                found.append((id: e.identifier, frame: e.frame))
            }
            stack.append(contentsOf: e.children.reversed())
        }
        let window = root.frame
        let top = nav.isNull ? window.minY + 60 : nav.maxY
        let bottom = tabs.isNull ? window.maxY - 60 : tabs.minY
        return found.filter { m in
            let (x, y) = (m.frame.midX, m.frame.midY)
            guard x > window.minX, x < window.maxX, y > window.minY, y < window.maxY else { return false }
            return anywhere || (y > top && y < bottom) || (m.id.hasPrefix("menu:") && nav.contains(CGPoint(x: x, y: y)))
        }
        .sorted { $0.frame.minY < $1.frame.minY }
    }

    /// Drag up in the lower part of the screen (app.swipeUp() swipes the
    /// middle: on Conditions that's today's pick, which doesn't scroll), and
    /// hold at the end so nothing is still gliding when the next tap lands
    /// (a tap on a gliding page only stops it: Maliko's buoy didn't open).
    private func scroll() {
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .default, thenHoldForDuration: 0.3)
    }

    /// What `get` finds once it finds anything, within the step limit.
    private func waitFor(_ get: () -> [String]) -> [String] {
        var got: [String] = []
        _ = wait { got = get(); return !got.isEmpty }
        return got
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
