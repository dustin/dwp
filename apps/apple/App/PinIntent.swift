import AppIntents
import os

/// The Action button during a run (Apple Watch Ultra). RunMessages.press
/// decides what a press does from the page on screen: on a message page it
/// sends that message (press again to undo), on Need help it arms and then
/// sends, anywhere else it drops a pin, a timestamped "this was
/// interesting" mark kept with the run (Recorder.dropPin). The donated
/// action stays this one intent, so nothing is re-donated as pages change. The app donates it as the Action button's next
/// action once the workout session runs, whether the run was started from
/// the button or on screen. It only works with Downwind Pro picked in
/// Settings › Action Button › Workout, the same setting StartRunIntent
/// needs. Escort messages waiting for an OK may take the press later
/// (dwp #174); this is the default underneath.
struct PinIntent: AppIntent {
    static var title: LocalizedStringResource = "Mark this spot"
    static var description = IntentDescription("Drops a pin on the run you're recording.")
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        RunMessages.shared.press()
        // Apple keeps only the latest donation as the next action; giving
        // it again after each press keeps every press going to the app.
        await Self.donate()
        return .result()
    }

    private static let log = Logger(subsystem: "pro.downwind.app.watch", category: "pins")

    /// Makes the pin the Action button's next action for the running workout.
    @MainActor
    static func donate() async {
        do {
            try await StartRunIntent().donate(result: .result(actionButtonIntent: PinIntent()))
        } catch {
            log.error("couldn't give the Action button the pin: \(error.localizedDescription, privacy: .public)")
            // in the run's recorder events too, for a press that didn't send (#250)
            Recorder.shared.log("action-donate", error.localizedDescription)
        }
    }
}
