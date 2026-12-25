package pro.downwind.wear.feed

/**
 * One voice for every cue (dwp #207): route cues, escort places and escort messages each keep their own gaps, so two
 * can come together. A cue at least as urgent as the one playing cuts it off; a less urgent one waits for it to end
 * (the newest of the most urgent waiting, said only if still fresh), except a reminder to look at the watch, which is
 * dropped: it comes again in a few seconds. Mirrors SpeechQueue.swift; testcases/speech-queue.json.
 */
class SpeechQueue {
    enum class Priority(val id: String) {
        /** "Message from your escort, look at your watch". */
        REMINDER("reminder"),
        /** An escort's message. */
        MESSAGE("message"),
        /** Course and place guidance: picked up, back, turn, reached, clear. */
        GUIDE("guide"),
        /** Off the course or near its edge, a hazard ahead or inside it, a hazard message. */
        SAFETY("safety");

        companion object {
            /** A route cue's. */
            fun of(cue: RouteTracker.Cue): Priority =
                if (cue is RouteTracker.Cue.Off || cue is RouteTracker.Cue.Warn) SAFETY else GUIDE

            /** An escort place cue's. */
            fun of(p: PlaceGuide): Priority =
                if (p.cue == PlaceGuide.Cue.AHEAD || p.cue == PlaceGuide.Cue.INSIDE) SAFETY else GUIDE

            /** An escort message's. */
            fun of(h: HintNow): Priority = if (h.reminder) REMINDER else if (h.hint.isHazard) SAFETY else MESSAGE
        }
    }

    data class Line(val words: String, val priority: Priority, val at: Double)

    var playing: Line? = null
        private set
    var waiting: Line? = null
        private set

    /** Something to say at [t]: the line to start now (stopping whatever plays), or null when it waits or is dropped. */
    @Synchronized
    fun add(words: String, priority: Priority, t: Double): Line? {
        val line = Line(words, priority, t)
        val p = playing
        if (p == null || priority >= p.priority) {
            playing = line
            return line
        }
        if (priority == Priority.REMINDER) return null
        val w = waiting
        if (w == null || priority >= w.priority) waiting = line
        return null
    }

    /** The line playing ended at [t]: the next to start, if any. */
    @Synchronized
    fun finished(t: Double): Line? {
        playing = null
        val w = waiting ?: return null
        waiting = null
        if (t - w.at > FRESH) return null
        playing = w
        return w
    }

    companion object {
        /** A line waiting longer than this is no longer said. */
        const val FRESH = 10.0
    }
}
