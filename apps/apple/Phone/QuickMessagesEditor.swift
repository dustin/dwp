import DwpFeed
import SwiftUI

/// The rider's list of quick messages to send from a run (api/src/API/Live.hs):
/// kept here, sent to the watch with the run screen (Pairing), picked on the
/// watch's Messages page or the phone's run screens.
@MainActor
final class QuickMessagesStore: ObservableObject {
    static let shared = QuickMessagesStore()

    @Published var list: [QuickMessage] {
        didSet {
            guard list != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "quick-messages")
            Pairing.shared.sendToWatch()
        }
    }

    init() {
        list = UserDefaults.standard.data(forKey: "quick-messages")
            .flatMap { try? JSONDecoder().decode([QuickMessage].self, from: $0) } ?? QuickMessage.starting
    }
}

/// You page > Messages: the everyday messages, each with its emoji and
/// color (unified messages, Dustin 2026-12-29: the same look and editor as
/// an escort's), and apart from them the urgent one (Need help): its words
/// can change, but it stays, 🆘 in red, last on the watch, hold to send.
struct QuickMessagesEditor: View {
    @ObservedObject private var store = QuickMessagesStore.shared
    /// The message being written or edited (a new one isn't in the list yet).
    @State private var editing: QuickMessage?

    private var plain: [QuickMessage] { store.list.filter { !$0.urgent } }
    private var urgent: [QuickMessage] { store.list.filter(\.urgent) }

    var body: some View { screenBody.screenName("messages") }

    @ViewBuilder private var screenBody: some View {
        Form {
            Section {
                ForEach(plain) { m in
                    Button { editing = m } label: {
                        MessageChip(emoji: m.symbol, text: m.text, tint: m.tint, note: m.needsAck ? "NEEDS OK" : nil)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                }
                .onDelete { gone in
                    var p = plain
                    p.remove(atOffsets: gone)
                    set(plain: p)
                }
                .onMove { from, to in
                    var p = plain
                    p.move(fromOffsets: from, toOffset: to)
                    set(plain: p)
                }
                Button("New message") { editing = QuickMessage(text: "", emoji: "💬", color: .blue) }
            } header: {
                Text("Messages")
            } footer: {
                Text("""
                Send one from the Messages page on your watch, or the run screen here, while a run records.                 It goes to everyone in your crews: on their watch if they're out on a run, as a notification if not.                 It also shows next to you on the live maps for 15 minutes. Tap one to change its words, emoji or color.                 Gray 💬 ones are from before messages had a look.
                """)
            }
            Section {
                ForEach(urgent) { m in
                    HStack(spacing: 8) {
                        Text(m.symbol)
                        field(m)
                    }
                    .foregroundStyle(.red)
                }
            } header: {
                Text("Asking for help")
            } footer: {
                Text("""
                Needs a 3 second hold. Alerts everyone with the app, even people who don't follow you, \
                and keeps you red on the maps until your next message. It alerts friends, not 911.
                """)
            }
            Section {
                Button("Start over with the standard list") { store.list = QuickMessage.starting }
            }
        }
        .navigationTitle("Messages")
        .toolbar { EditButton() }
        .sheet(item: $editing) { m in
            NavigationStack {
                // the escort's composer, as a rider's (unified messages)
                ComposerView(start: nil, editing: store.list.contains { $0.id == m.id }, rider: (m, { done in
                    if let i = store.list.firstIndex(where: { $0.id == done.id }) {
                        store.list[i] = done
                    } else {
                        set(plain: plain + [done])
                    }
                }))
            }
        }
        .onAppear {
            // A list from before this editor may have no urgent message left.
            if urgent.isEmpty, let help = QuickMessage.starting.first(where: \.urgent) { store.list.append(help) }
        }
    }

    /// Need help's words, edited in place. Spaces stay while typing;
    /// LiveSender trims when it sends.
    private func field(_ m: QuickMessage) -> some View {
        TextField("Message", text: Binding(
            get: { store.list.first { $0.id == m.id }?.text ?? "" },
            set: { new in
                guard let i = store.list.firstIndex(where: { $0.id == m.id }) else { return }
                store.list[i].text = String(new.filter { !$0.isNewline }.prefix(QuickMessage.maxLength))
            }))
    }

    private func set(plain p: [QuickMessage]) {
        store.list = p + urgent
    }
}
