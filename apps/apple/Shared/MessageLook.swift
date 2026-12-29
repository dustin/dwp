import DwpFeed
import SwiftUI

// One look for every message (unified messages, Dustin 2026-12-29): a
// rider's quick messages and an escort's show the same way, an emoji on
// their color, on the phone and the watch.

extension HintColor {
    var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
    /// The words on it.
    var ink: Color { darkText ? .black : .white }
}

/// A message as a row: its emoji and words on its color.
struct MessageChip: View {
    let emoji: String
    let text: String
    let tint: HintColor
    var note: String? = nil
    var font: Font = .body.weight(.semibold)

    var body: some View {
        HStack(spacing: 8) {
            Text(emoji)
            Text(text).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if let note { Text(note).font(.caption2.bold()).opacity(0.85) }
        }
        .font(font)
        .foregroundStyle(tint.ink)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.color))
    }
}

#if os(iOS)
/// Picking a message's emoji and color, for a rider's messages and an
/// escort's alike.
struct MessageLookSections: View {
    @Binding var emoji: String
    @Binding var color: HintColor

    var body: some View {
        Section("Emoji") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 6) {
                ForEach(EscortMessage.emojis, id: \.self) { e in
                    Text(e).font(.title3).padding(4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(emoji == e ? Color.gray.opacity(0.4) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.blue, lineWidth: emoji == e ? 2 : 0))
                        .onTapGesture { emoji = e }
                }
            }
        }
        Section("Color") {
            HStack(spacing: 8) {
                ForEach(HintColor.allCases, id: \.self) { c in
                    Circle().fill(c.color).frame(width: 28, height: 28)
                        .overlay(Circle().stroke(Color.primary, lineWidth: color == c ? 3 : 0).padding(-3))
                        .onTapGesture { color = c }
                }
            }
        }
    }
}
#endif
