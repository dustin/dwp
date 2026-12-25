import AVFoundation
import DwpFeed

/// The one voice for route cues, escort places and escort messages, on the
/// watch and the phone (dwp #207): SpeechQueue decides whether a cue cuts off
/// the one playing, waits for it, or is dropped, so a reminder to look at the
/// watch never cuts off a warning.
@MainActor
final class Speaker: NSObject {
    private let synth = AVSpeechSynthesizer()
    private var queue = SpeechQueue()
    /// The utterance playing now, to tell its end from one cut off.
    private var current: ObjectIdentifier?
    private let options: UInt

    init(options: AVAudioSession.CategoryOptions) {
        self.options = options.rawValue
        super.init()
        synth.delegate = self
    }

    func say(_ words: String, _ priority: SpeechQueue.Priority) {
        guard let line = queue.add(words, priority, at: Date().timeIntervalSince1970) else { return }
        start(line)
    }

    private func start(_ line: SpeechQueue.Line) {
        let options = AVAudioSession.CategoryOptions(rawValue: self.options)
        // The audio session can block for a while: set it up off the main thread.
        Self.audio.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .voicePrompt, options: options)
            try? session.setActive(true)
            Task { @MainActor in self.play(line) }
        }
    }

    private func play(_ line: SpeechQueue.Line) {
        // a newer line took over while the session was set up
        guard queue.playing == line else { return }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: RouteNow.forVoice(line.words))
        current = ObjectIdentifier(u)
        synth.speak(u)
    }

    fileprivate func ended(_ id: ObjectIdentifier) {
        guard id == current else { return }
        current = nil
        if let next = queue.finished(at: Date().timeIntervalSince1970) {
            start(next)
        } else {
            // music back up once it's said
            Self.audio.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }

    nonisolated private static let audio = DispatchQueue(label: "pro.downwind.speech")
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }
}
