import DwpFeed
import SwiftUI

/// The name this device goes by. Saving asks for it with the next send; a
/// room admin links it to that rider (the bot's !link), and until then the
/// status says it's waiting. The device id is what the bot's !people shows.
/// Nothing here waits on the network.
struct AccountView: View {
    @EnvironmentObject var runs: Runs
    @State private var name = ""

    var body: some View {
        let account = runs.log.shownAccount
        VStack(alignment: .leading, spacing: 6) {
            Text("Your name").font(.headline)
            TextField("rider name", text: $name)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder)
                #endif
                .onSubmit(save)
            Button("Save", action: save)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            if let account, let shown = account.name {
                Text(Self.status(shown, account)).font(.footnote)
            } else {
                Text("Until a name is linked, your plans count anonymously.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let id = runs.deviceId {
                Text("Device \(id.prefix(8))").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .onAppear { name = runs.log.shownAccount?.name ?? "" }
    }

    private func save() {
        runs.claim(name)
    }

    static func status(_ name: String, _ a: Account) -> String {
        switch a.status {
        case "linked": return "You're \(name)."
        case "pending": return "Asked to be \(name); waiting for approval."
        case "refused": return "\(name): \(a.why ?? "not approved")."
        case "expired": return "Nobody answered about \(name). Save to ask again."
        default: return "Asking to be \(name)…"
        }
    }
}
