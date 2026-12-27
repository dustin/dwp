import DwpFeed
import SwiftUI

/// Test runs (2026-12-25, after a test sent Need help to everyone): the
/// simulator's live runs say `test: true`, so dwp-api sends their messages
/// only to the rider's other devices (marked "Test") and keeps them off
/// everyone else's maps and the bot. A real watch or phone is never a test,
/// whatever the build: a Debug build ridden from Xcode must still reach
/// everyone.
enum TestMode {
    static let on: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()
}

/// An orange frame around the whole screen in test mode, drawn over it, so
/// nothing moves.
struct TestFrame: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay {
            if TestMode.on {
                Rectangle().strokeBorder(Color.orange, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// apps/apple/test's launch check, before any UI test: launched with
/// DWP_HEARTBEAT set (simulator only), the main thread writes the time to
/// tmp/heartbeat in the app's container four times a second, asked from a
/// thread of its own. A hung main thread (a hang at launch, an endless
/// redraw) stops the writes, and the check fails within seconds, where
/// XCUITest waits minutes for the app to go idle.
enum Heartbeat {
    static func start() {
        guard TestMode.on, ProcessInfo.processInfo.environment["DWP_HEARTBEAT"] != nil else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("heartbeat")
        Thread.detachNewThread {
            while true {
                DispatchQueue.main.async {
                    try? String(Date().timeIntervalSince1970).write(to: file, atomically: true, encoding: .utf8)
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }
}

/// The navigation walk (PhoneUITests/WalkTests.swift, Phone/Walk.swift):
/// the test launches the app with DWP_WALK set. Simulator only. The app then
/// refuses every request to dwp-api, keeps its runs and uploads in a
/// throwaway folder, and shows itself as linked to DWP_WALK_RIDER, so a
/// walk reads the real published data but can't change anything on the
/// server or in the simulator's own state.
enum Walk {
    static let on: Bool = TestMode.on && ProcessInfo.processInfo.environment["DWP_WALK"] != nil

    /// Emptied at the first use in each launch.
    static let storage: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("walk", isDirectory: true)
        try? FileManager.default.removeItem(at: d)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// UserDefaults for what the app keeps about runs and edits: a suite of
    /// its own in the walk, emptied at the first use in each launch.
    static let defaults: UserDefaults = {
        guard on, let d = UserDefaults(suiteName: "pro.downwind.walk") else { return .standard }
        d.removePersistentDomain(forName: "pro.downwind.walk")
        return d
    }()
}

// The walk's declarations (Phone/Walk.swift explains the walk).
extension View {
    /// Which screen this is, for the walk: "uploads", "upload:<id>". Put it
    /// on the screen's outermost view (inside any NavigationStack it owns).
    /// Per-screen timing (Timing in DwpFeed) logs its coming and going.
    func screenName(_ name: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier("screen:" + name)
            .onAppear { Timing.screen("appear", name) }
            .onDisappear { Timing.screen("disappear", name) }
    }

    /// The screen this link (or a button that pushes) opens, named as that
    /// screen's .screenName.
    func opens(_ name: String) -> some View {
        accessibilityIdentifier("open:" + name)
    }

    /// The sheet this button presents, named as the sheet's .screenName. The
    /// walk opens it and closes it with Cancel (or a swipe down), never
    /// anything else, so presenting must not change anything by itself.
    func presents(_ name: String) -> some View {
        accessibilityIdentifier("present:" + name)
    }

    /// A menu whose items are .presents buttons: the walk opens it to find
    /// them.
    func menuName(_ name: String) -> some View {
        accessibilityIdentifier("menu:" + name)
    }
}

