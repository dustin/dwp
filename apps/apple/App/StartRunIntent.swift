import AppIntents

/// Lets the Action button (Settings → Action Button → Workout → Downwind
/// Pro) open the app on its start screen. It never starts recording by
/// itself: Start on that screen does.
struct StartRunIntent: StartWorkoutIntent {
    static var title: LocalizedStringResource = "Start a run"
    static var openAppWhenRun = true

    @Parameter(title: "Run")
    var workoutStyle: RunStyle

    static var suggestedWorkouts: [StartRunIntent] { [StartRunIntent(style: .downwind)] }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Downwind run")
    }

    init() {
        workoutStyle = .downwind
    }

    init(style: RunStyle) {
        workoutStyle = style
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Recorder.shared.wantsStart = true
        RunMessages.pressSeen()  // the Action button reached the app: it's set up (#250)
        return .result()
    }
}

enum RunStyle: String, AppEnum {
    case downwind

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Run"
    static var caseDisplayRepresentations: [RunStyle: DisplayRepresentation] = [
        .downwind: "Downwind run",
    ]
}
