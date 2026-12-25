import AVFoundation
import DwpFeed

/// Route cues and escort hints said aloud by the watch (Dustin 2026-12-23:
/// the watch speaks, the phone stays quiet while the watch records): into
/// headphones paired to it, else from its speaker. One voice, by priority
/// (Speaker, dwp #207).
@MainActor
final class WatchSpeech {
    static let shared = WatchSpeech()
    private let speaker = Speaker(options: [.duckOthers])

    private init() {}

    func say(_ words: String, _ priority: SpeechQueue.Priority) {
        guard WatchPrefs.shared.screen.routeSpoken else { return }
        speaker.say(words, priority)
    }
}
