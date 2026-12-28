import DwpFeed
import SwiftUI

// Queued from/to edits (dwp #175): every change to a run or to the rider's
// gear goes in an outbox at once (the screen shows it at once too) and is
// sent until dwp-api acks it: now, when the app comes back, when the phone
// is linked, and every minute while something waits. The state on each
// reply says how the rider's edits went; the You page lists them.
// Android: apps/android/phone/.../Edits.kt.

@MainActor
final class EditQueue: ObservableObject {
    static let shared = EditQueue()
    static let api = AppAPI.app("edits")

    @Published private(set) var log: EditLog
    private let file: URL
    private var sending = false
    private var retry: Task<Void, Never>?
    private var watching: Task<Void, Never>?

    init() {
        // The navigation walk's edits stay in its throwaway folder.
        let dir = Walk.on ? Walk.storage : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("edits.json")
        log = (try? JSONDecoder().decode(EditLog.self, from: Data(contentsOf: file))) ?? EditLog()
        NotificationCenter.default.addObserver(forName: Runs.linked, object: nil, queue: .main) { _ in
            Task { @MainActor in EditQueue.shared.kick() }
        }
    }

    /// Keep them and send them; nothing waits on the network.
    func add(_ edits: [Edit]) {
        guard !edits.isEmpty else { return }
        log.add(edits)
        save()
        kick()
    }

    func kick() { Task { await flush() } }

    /// What dwp-api says now, for the Edits list.
    func refresh() {
        Task {
            await refreshNow()
            watchSettling()
        }
    }

    private func refreshNow() async {
        struct Mine: Decodable { var edits: [SentEdit]? }
        if let s = await AppAPI.state(Mine.self), let sent = s.edits {
            log.took(acked: [], refused: [], sent: sent)
            save()
        }
    }

    /// Something sent and not settled yet: the bot settles it in seconds,
    /// so ask again a few times while the app is open (then on the next
    /// open, or the next look at You).
    private var unsettled: Bool { log.sent.contains { $0.state == "queued" } }

    private func watchSettling() {
        guard watching == nil, unsettled else { return }
        watching = Task { [weak self] in
            for wait in [5, 15, 30, 60, 120] {
                try? await Task.sleep(for: .seconds(wait))
                guard let queue = self, queue.unsettled else { break }
                await queue.refreshNow()
            }
            self?.watching = nil
        }
    }

    private struct Body: Encodable {
        var key: String
        var edits: [Edit]
    }

    private struct Reply: Decodable {
        struct Refusal: Decodable { var id: String; var error: String }
        struct State: Decodable { var edits: [SentEdit]? }
        var acked: [String]
        var refused: [Refusal]?
        var state: State?
    }

    func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while !log.outbox.isEmpty {
            let batch = log.next
            guard let id = Identity.load(),
                  let body = try? JSONEncoder().encode(Body(key: id.publicKey, edits: batch)),
                  let sig = try? id.key.signature(for: body) else { return }
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = body
            req.timeoutInterval = FeedClient.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
            req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return retryLater() }
            let status = (resp as? HTTPURLResponse)?.statusCode
            // dwp-api refuses a whole batch for one bad edit ("edits[3]: why"):
            // that one is refused here, and the rest go again at once, so
            // one edit never holds up the ones after it
            if status == 400, let bad = Self.badEdit(data, batch) {
                log.took(acked: [], refused: [bad], sent: nil)
                save()
                continue
            }
            // no answer, not linked yet, a server in trouble: kept, and tried again
            guard status == 200, let r = try? JSONDecoder().decode(Reply.self, from: data) else { return retryLater() }
            log.took(acked: r.acked, refused: (r.refused ?? []).map { ($0.id, $0.error) }, sent: r.state?.edits)
            save()
            if r.acked.isEmpty && (r.refused ?? []).isEmpty { return retryLater() }  // nothing moved: don't spin
            watchSettling()
        }
    }

    /// The edit a refusal names ("edits[i]: why"), and why.
    nonisolated static func badEdit(_ data: Data, _ batch: [Edit]) -> (id: String, why: String)? {
        struct Problem: Decodable { var error: String }
        guard let e = (try? JSONDecoder().decode(Problem.self, from: data))?.error,
              e.hasPrefix("edits["), let close = e.firstIndex(of: "]"),
              let i = Int(e[e.index(e.startIndex, offsetBy: 6)..<close]), batch.indices.contains(i) else { return nil }
        let why = e[e.index(after: close)...].drop { $0 == ":" || $0 == " " }
        return (batch[i].id, String(why))
    }

    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.retry = nil
            await self?.flush()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(log) { try? data.write(to: file, options: .atomic) }
    }
}

/// The You page's "Edits" section: what's waiting, and how the latest went.
/// You → Edits: the edit log on its own page.
struct EditsView: View {
    var body: some View { screenBody.screenName("edits") }

    @ViewBuilder private var screenBody: some View {
        List { EditsSection() }.navigationTitle("Edits")
    }
}

struct EditsSection: View {
    @ObservedObject private var queue = EditQueue.shared
    @State private var all = false

    var body: some View {
        let rows = queue.log.rows
        if !rows.isEmpty {
            Section("Edits") {
                ForEach(all ? rows : Array(rows.prefix(5))) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.what)
                        HStack {
                            Text(r.outcome).foregroundStyle(color(r.replaced ? "replaced" : r.state))
                            Spacer()
                            Text(RunText.day(Date(timeIntervalSince1970: r.edit.made)))
                                .foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        if let again = r.again {
                            Button("Use mine") { queue.add([again]) }.font(.footnote)
                        }
                    }
                }
                if rows.count > 5 {
                    Button(all ? "Fewer" : "All \(rows.count)") { all.toggle() }
                }
            }
        }
    }

    private func color(_ state: String) -> Color {
        switch state {
        case "conflict", "refused", "failed": .orange
        case "applied", "same": .green
        default: .secondary
        }
    }
}
