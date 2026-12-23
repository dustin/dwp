import AVFoundation
import DwpFeed

/// Route cues and escort hints said aloud into headphones paired to the
/// watch (Dustin 2026-12-23: the watch speaks, the phone stays quiet while
/// the watch records). With no headphones on the watch, the taps alone:
/// nothing comes out of its speaker.
@MainActor
final class WatchSpeech: NSObject {
    static let shared = WatchSpeech()
    private let synth = AVSpeechSynthesizer()

    override private init() {
        super.init()
        synth.delegate = self
    }

    func say(_ words: String) {
        guard WatchPrefs.shared.screen.routeSpoken else { return }
        // The audio session can block for a while: set it up off the main thread.
        Self.audio.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
            try? session.setActive(true)
            // the route shows where the audio would go once the session is active
            guard session.currentRoute.outputs.contains(where: { Self.headphones.contains($0.portType) }) else {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                return
            }
            Task { @MainActor in WatchSpeech.shared.speak(words) }
        }
    }

    private func speak(_ words: String) {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        synth.speak(AVSpeechUtterance(string: words))
    }

    nonisolated private static let audio = DispatchQueue(label: "pro.downwind.speech")

    nonisolated private static let headphones: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones]
}

extension WatchSpeech: AVSpeechSynthesizerDelegate {
    // music back up once it's said
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        WatchSpeech.audio.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
