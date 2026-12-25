import Foundation

/// The emoji a rider picks for their dot on the live maps (phone You → Map
/// emoji). Kept on the phone, sent to the watch with the run screen, and
/// sent with every live batch (`emoji`), so everyone's live map shows it
/// inside the rider's colored dot. dwp-api refuses what `ok` refuses
/// (API.Live riderEmojiOk).
public enum MapEmoji {
    /// Where it's kept (UserDefaults), on the phone and the watch.
    public static let key = "map-emoji"

    /// The picker's suggestions; the emoji keyboard has the rest.
    public static let suggestions = [
        "🦈", "🐬", "🐋", "🐙", "🦑", "🦀", "🐠", "🐡", "🦭", "🪼", "🦅", "🦜",
        "🌺", "🍍", "🥥", "🌈", "☀️", "🌙", "⭐", "🔥", "⚡", "🚀", "🎯", "👑",
    ]

    /// The first code point of each escort icon (Escort choices) and of the
    /// markers escorts place (⚠️ hazard, 📍 head here, ✋ stop): a rider
    /// never reads as a boat or a hazard. Variants count too: 🏄‍♀️ is 🏄.
    static let escortMarks: Set<UInt32> = Set(
        (EscortIcon.choices + ["⚠️", "📍", "✋"]).compactMap { $0.unicodeScalars.first?.value })

    /// One emoji, not an escort's: what dwp-api takes.
    public static func ok(_ s: String) -> Bool {
        let e = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard e.count == 1, let first = e.unicodeScalars.first, e.unicodeScalars.count <= 16 else { return false }
        return e.unicodeScalars.allSatisfy { $0.value >= 128 } && !escortMarks.contains(first.value)
    }

    /// The pick as kept, if it's still one dwp-api takes.
    public static func current(_ defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key).flatMap { ok($0) ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    }
}
