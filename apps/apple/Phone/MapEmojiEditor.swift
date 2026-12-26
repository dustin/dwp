import DwpFeed
import SwiftUI
import UIKit

/// You → Map emoji: the emoji inside your dot on everyone's live map
/// (mockup rider-emoji, Dustin 2026-12-25). A grid of suggestions, your
/// initial for none, and a tile that opens the emoji keyboard for any other.
/// Kept on this phone and sent to the watch; each live batch carries it.
struct MapEmojiEditor: View {
    @AppStorage(MapEmoji.key) private var picked = ""
    @State private var typing = false
    @State private var typed = ""
    @State private var refused = false
    private let rider: String?

    init(rider: String?) { self.rider = rider }

    var body: some View { screenBody.screenName("map-emoji") }

    @ViewBuilder private var screenBody: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Dot(mark: MapEmoji.ok(picked) ? picked : initial, size: 34)
                    Text("How others see you on live maps")
                }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                    tile(nil) { Text(initial).font(.headline).foregroundStyle(.secondary) }
                    ForEach(MapEmoji.suggestions, id: \.self) { e in
                        tile(e) { Text(e).font(.title2) }
                    }
                    Button { typing = true } label: {
                        Group {
                            if isOther {
                                Text(picked).font(.title2)
                            } else {
                                Image(systemName: "face.smiling").font(.title2)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: "plus.circle.fill").font(.caption).offset(x: 4, y: 4)
                                    }
                            }
                        }
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(isOther ? Color.accentColor.opacity(0.35) : Color(.tertiarySystemFill)))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Any emoji")
                }
                .padding(.vertical, 4)
                if typing {
                    EmojiField(text: $typed).frame(height: 1).opacity(0.01)
                }
            } footer: {
                if refused { Text("That one's kept for escorts.") }
            }
        }
        .navigationTitle("Map emoji")
        .onChange(of: typed) { _, t in
            guard let last = t.last.map(String.init) else { return }
            if MapEmoji.ok(last) {
                set(last)
                refused = false
                typing = false
            } else {
                refused = true
            }
            typed = ""
        }
    }

    private var initial: String { String((rider ?? "?").prefix(1)).uppercased() }
    private var isOther: Bool { MapEmoji.ok(picked) && !MapEmoji.suggestions.contains(picked) }

    private func tile(_ e: String?, @ViewBuilder label: () -> some View) -> some View {
        let on = e.map { $0 == picked } ?? !MapEmoji.ok(picked)
        return Button { set(e) } label: {
            label().frame(width: 40, height: 40)
                .background(Circle().fill(on ? Color.accentColor.opacity(0.35) : .clear))
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func set(_ e: String?) {
        picked = e ?? ""
        Pairing.shared.sendToWatch()
    }

    /// A rider's dot as the live map draws it.
    struct Dot: View {
        let mark: String
        var size: CGFloat = 22
        var body: some View {
            Circle().fill(Color.accentColor).frame(width: size, height: size)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .overlay(Text(mark).font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(.white))
        }
    }
}

/// A text field that opens on the emoji keyboard, focused at once.
private struct EmojiField: UIViewRepresentable {
    @Binding var text: String

    final class Field: UITextField {
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }
    }

    func makeUIView(context: Context) -> Field {
        let f = Field()
        f.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        DispatchQueue.main.async { f.becomeFirstResponder() }
        return f
    }

    func updateUIView(_ f: Field, context: Context) {
        if f.text != text { f.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject {
        let text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ f: UITextField) { text.wrappedValue = f.text ?? "" }
    }
}
