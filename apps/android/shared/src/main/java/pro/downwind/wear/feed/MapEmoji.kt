package pro.downwind.wear.feed

import java.text.BreakIterator

/**
 * The emoji a rider picks for their dot on the live maps (phone You → Map
 * emoji). Kept on the phone, sent to the watch with the run screen, and sent
 * with every live batch (`emoji`), so everyone's live map shows it inside the
 * rider's colored dot. dwp-api refuses what [ok] refuses (API.Live
 * riderEmojiOk). Mirrors apps/apple/DwpFeed/Sources/DwpFeed/MapEmoji.swift.
 */
object MapEmoji {
    /** The picker's suggestions; the emoji keyboard has the rest. */
    val SUGGESTIONS = listOf(
        "🦈", "🐬", "🐋", "🐙", "🦑", "🦀", "🐠", "🐡", "🦭", "🪼", "🦅", "🦜",
        "🌺", "🍍", "🥥", "🌈", "☀️", "🌙", "⭐", "🔥", "⚡", "🚀", "🎯", "👑",
    )

    /**
     * The first code point of each escort icon and of the markers escorts
     * place (⚠️ hazard, 📍 head here, ✋ stop): a rider never reads as a boat
     * or a hazard. Variants count too: 🏄‍♀️ is 🏄.
     */
    private val escortMarks: Set<Int> = (ESCORT_ICONS + listOf("⚠️", "📍", "✋")).map { it.codePointAt(0) }.toSet()

    /** One emoji, not an escort's: what dwp-api takes. */
    fun ok(s: String?): Boolean {
        val e = s?.trim() ?: return false
        if (e.isEmpty() || e.codePointCount(0, e.length) > 16) return false
        if (e.codePoints().anyMatch { it < 128 }) return false
        if (e.codePointAt(0) in escortMarks) return false
        val b = BreakIterator.getCharacterInstance().apply { setText(e) }
        b.first()
        return b.next() == e.length
    }

    /** The pick, if it's still one dwp-api takes. */
    fun clean(s: String?): String? = s?.trim()?.takeIf { ok(it) }
}
