import DwpFeed
import SwiftUI

// The rider's name (dwp #213): shown exactly as written on the hub, compare
// and replays; everywhere else shows their username as it is. Saving queues
// a name edit (EditQueue, the bot's "name" field), shown here at once and on
// the site once the bot has published it. Only a linked rider gets here.
// Android: apps/android/phone/.../NameScreen.kt.

/// "Name" on You: what they're shown as, and the way to change it.
struct NameRow: View {
    let rider: String
    @ObservedObject private var others = OtherRiders.shared
    @ObservedObject private var edits = EditQueue.shared

    var body: some View {
        NavigationLink {
            NameView(rider: rider)
        } label: {
            LabeledContent("Name", value: NameView.shown(rider, others: others, log: edits.log) ?? "none")
        }
        // The cached riders.csv at once, then the CDN's; again once a name
        // edit settles, so the site's name is the one it made.
        .task { await others.loadRiders() }
        .onChange(of: edits.log.askedName == nil) { _, settled in
            if settled { Task { await others.loadRiders() } }
        }
    }
}

struct NameView: View {
    let rider: String
    @ObservedObject private var others = OtherRiders.shared
    @ObservedObject private var edits = EditQueue.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    /// Their name as it stands: one asked for and not settled yet, else the
    /// site's; nil for none.
    static func shown(_ rider: String, others: OtherRiders, log: EditLog) -> String? {
        log.askedName ?? others.rider(rider)?.named
    }

    private var current: String? { Self.shown(rider, others: others, log: edits.log) }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { trimmed.count > Edit.nameMax }

    var body: some View {
        Form {
            Section {
                TextField(rider, text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
                    .onSubmit { if !tooLong { save(trimmed) } }
            } footer: {
                Text(tooLong ? "At most \(Edit.nameMax) characters."
                     : "Shown exactly as you write it on the hub, compare and replays. Everywhere else shows your username, \(rider).")
                    .foregroundStyle(tooLong ? .red : .secondary)
            }
            Section {
                Button("Save") { save(trimmed) }
                    .disabled(tooLong || trimmed.isEmpty || trimmed == current)
                if current != nil {
                    Button("No name: show \(rider)", role: .destructive) { save(nil) }
                }
            }
        }
        .navigationTitle("Name")
        .task {
            if others.riders.isEmpty { await others.loadRiders() }
            name = current ?? ""
        }
    }

    private func save(_ to: String?) {
        EditQueue.shared.add([Edit.riderName(from: current, to: to)])
        dismiss()
    }
}
