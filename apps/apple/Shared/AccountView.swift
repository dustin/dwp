import DwpFeed
import SwiftUI

/// The name this device goes by. Saving asks for it with the next send; a
/// room admin links it to that rider (the bot's !link), and until then the
/// status says it's waiting. The device id is what the bot's !people shows.
/// Nothing here waits on the network.
struct AccountView: View {
    @EnvironmentObject var runs: Runs
    @State private var name = ""
    /// How I heard about downwind.pro: optional, sent with the name so a
    /// room admin can see where a name is coming from.
    @State private var via = ""
    /// Asking for another name once linked: two deliberate taps, so it
    /// can't happen by accident (Dustin, 2026-12-03).
    @State private var changing = false
    @State private var confirming = false

    var body: some View {
        let account = runs.log.shownAccount
        VStack(alignment: .leading, spacing: 6) {
            if let account, account.status == "linked", let rider = account.name, !changing {
                Text("You're \(rider.capitalized)").font(.headline)
                Button("Not \(rider.capitalized)?") { confirming = true }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .confirmationDialog("Ask for a different name?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Ask for a different name") { name = ""; changing = true }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("You stay \(rider.capitalized) until a different name is approved.")
                    }
            } else {
                Text("Your name").font(.headline)
                TextField("rider name", text: $name)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .onSubmit(save)
                TextField("how did you hear about this? (optional)", text: $via)
                    .font(.footnote)
                    #if os(iOS)
                    .textInputAutocapitalization(.sentences)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .onSubmit(save)
                HStack {
                    Button("Save", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    if changing {
                        Button("Cancel") { changing = false }
                    }
                }
                if let account, let shown = account.name {
                    Text(Self.status(shown, account)).font(.footnote)
                } else {
                    Text("Until a name is linked, your plans count anonymously.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let id = runs.deviceId {
                Text("Device \(id.prefix(8))").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .onAppear { name = runs.log.shownAccount?.name ?? "" }
    }

    private func save() {
        runs.claim(name, via: via)
        changing = false
    }

    static func status(_ name: String, _ a: Account) -> String {
        switch a.status {
        case "linked": return "You're \(name)."
        case "pending": return "Asked to be \(name); waiting for approval."
        case "refused": return "\(name): \(a.why ?? "not approved"). Email support@downwind.pro to sort it out."
        case "expired": return "Nobody answered about \(name). Save to ask again."
        default: return "Asking to be \(name)…"
        }
    }
}
