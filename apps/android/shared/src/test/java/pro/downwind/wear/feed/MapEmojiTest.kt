package pro.downwind.wear.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MapEmojiTest {
    /** The same cases as dwp-api's FeedSpec ("takes a rider's map emoji"). */
    @Test
    fun whatDwpApiTakes() {
        assertEquals(
            listOf(true, false, false, false, false, false, false),
            listOf("🦈", "🏄‍♀️", "🛥️", "⚠️", "D", "🦈 shark", "").map(MapEmoji::ok),
        )
        assertTrue(MapEmoji.SUGGESTIONS.all(MapEmoji::ok))
    }
}
