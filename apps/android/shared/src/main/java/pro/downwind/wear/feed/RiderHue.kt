package pro.downwind.wear.feed

/**
 * A color the rider picked for someone (Rider colors on the phone), used on
 * the radar, the Near field, Who's out and the live map. Riders with none
 * keep the color their name gives them. Kept on the phone and the watch
 * only, as rider name → hue name. Like apps/apple/DwpFeed RiderHue.
 */
enum class RiderHue(val argb: Long) {
    YELLOW(0xFFFFD60A), ORANGE(0xFFFF9F0A), RED(0xFFFF453A), PINK(0xFFFF375F), PURPLE(0xFFBF5AF2),
    BLUE(0xFF0A84FF), CYAN(0xFF64D2FF), GREEN(0xFF30D158), WHITE(0xFFFFFFFF);

    /** As kept and sent: "yellow" (the same names as the Apple apps). */
    val key: String get() = name.lowercase()
    val label: String get() = name.lowercase().replaceFirstChar { it.uppercase() }

    companion object {
        fun fromKey(k: String): RiderHue? = entries.firstOrNull { it.key == k }

        /** The picks: unknown hues dropped, names lowercased. */
        fun picks(raw: Map<String, String>): Map<String, RiderHue> =
            raw.mapNotNull { (r, h) -> fromKey(h)?.let { r.lowercase() to it } }.toMap()

        /** This rider's pick, if any. */
        fun of(rider: String, raw: Map<String, String>): RiderHue? = (raw[rider.lowercase()] ?: raw[rider])?.let(::fromKey)
    }
}
