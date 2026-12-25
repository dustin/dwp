import Foundation

/// One voice for every cue (dwp #207): route cues, escort places and escort
/// messages each keep their own gaps, so two can come together. A cue at
/// least as urgent as the one playing cuts it off; a less urgent one waits
/// for it to end (the newest of the most urgent waiting, said only if still
/// fresh), except a reminder to look at the watch, which is dropped: it comes
/// again in a few seconds. Mirrors SpeechQueue.kt; testcases/speech-queue.json.
public struct SpeechQueue: Sendable {
    public enum Priority: Int, Sendable, Comparable {
        /// "Message from your escort, look at your watch".
        case reminder = 0
        /// An escort's message.
        case message = 1
        /// Course and place guidance: picked up, back, turn, reached, clear.
        case guide = 2
        /// Off the course or near its edge, a hazard ahead or inside it, a hazard message.
        case safety = 3

        public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }

        /// A route cue's.
        public static func of(_ cue: RouteTracker.Cue) -> Priority {
            switch cue {
            case .off, .warn: return .safety
            default: return .guide
            }
        }

        /// An escort place cue's.
        public static func of(_ p: PlaceGuide) -> Priority {
            p.cue == .ahead || p.cue == .inside ? .safety : .guide
        }

        /// An escort message's.
        public static func of(_ h: HintNow) -> Priority {
            h.reminder ? .reminder : h.hint.isHazard ? .safety : .message
        }
    }

    public struct Line: Sendable, Equatable {
        public var words: String
        public var priority: Priority
        public var at: Double

        public init(words: String, priority: Priority, at: Double) {
            self.words = words
            self.priority = priority
            self.at = at
        }
    }

    /// A line waiting longer than this is no longer said.
    public static let fresh = 10.0

    public private(set) var playing: Line?
    public private(set) var waiting: Line?

    public init() {}

    /// Something to say at `t`: the line to start now (stopping whatever
    /// plays), or nil when it waits or is dropped.
    public mutating func add(_ words: String, _ priority: Priority, at t: Double) -> Line? {
        let line = Line(words: words, priority: priority, at: t)
        guard let p = playing, priority < p.priority else {
            playing = line
            return line
        }
        if priority == .reminder { return nil }
        if waiting.map({ priority >= $0.priority }) ?? true { waiting = line }
        return nil
    }

    /// The line playing ended at `t`: the next to start, if any.
    public mutating func finished(at t: Double) -> Line? {
        playing = nil
        guard let w = waiting else { return nil }
        waiting = nil
        guard t - w.at <= Self.fresh else { return nil }
        playing = w
        return w
    }
}
