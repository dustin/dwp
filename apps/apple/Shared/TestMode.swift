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
}
