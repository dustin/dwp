import DwpFeed
import SwiftUI

/// The rider's list of quick messages to send from a run (live/app_live.py):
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

/// You page > Messages: edit, reorder, add and remove; urgent or not.
struct QuickMessagesEditor: View {
    @ObservedObject private var store = QuickMessagesStore.shared
    @State private var adding = ""

    var body: some View {
        Form {
            Section {
                ForEach($store.list) { $m in
                    VStack(alignment: .leading, spacing: 4) {
                        // Spaces stay while typing; LiveSender trims when it sends.
                        TextField("Message", text: Binding(get: { m.text }, set: {
                            m.text = String($0.filter { !$0.isNewline }.prefix(QuickMessage.maxLength))
                        }))
                            .foregroundStyle(m.urgent ? .red : .primary)
                        Toggle("Urgent", isOn: $m.urgent).font(.footnote)
                    }
                }
                .onDelete { store.list.remove(atOffsets: $0) }
                .onMove { store.list.move(fromOffsets: $0, toOffset: $1) }
                HStack {
                    TextField("Add a message", text: $adding)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(QuickMessage.clean(adding).isEmpty)
                }
            } footer: {
                Text("""
                Send one from the Messages page on your watch, or the run screen here, while a run records. \
                It shows next to you on the live maps, and people who follow you get a notification. \
                Urgent messages need a hold, alert everyone with the app and keep you red on the maps \
                until your next message. They alert friends, not 911.
                """)
            }
            Section {
                Button("Start over with the standard list") { store.list = QuickMessage.starting }
            }
        }
        .navigationTitle("Messages")
        .toolbar { EditButton() }
    }

    private func add() {
        let text = QuickMessage.clean(adding)
        guard !text.isEmpty else { return }
        store.list.append(QuickMessage(text: text))
        adding = ""
    }
}
