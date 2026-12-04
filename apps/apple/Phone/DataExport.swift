import DwpFeed
import SwiftUI
import UIKit

/// "Export my data" on the You page (dwp #42): dwp-api (live/app_exports.py)
/// queues it, the server builds the zip, and a notification says when it's
/// ready; tapping it opens the You page, where the link is to copy. The
/// last answer is kept, so the page shows it at once, then asks for news
/// in the background while one is being built.
@MainActor
final class DataExport: ObservableObject {
    static let shared = DataExport()
    static let api = URL(string: "https://api.downwind.pro/v1/exports")!

    struct Export: Codable, Equatable {
        var id: String
        var state: String  // queued, building, done, expired, failed
        var requested: Double
        var finished: Double?
        var url: String?
        var expires: Double?
        var runs: Int?
        var size: Int?
        var why: String?

        var working: Bool { state == "queued" || state == "building" }
    }

    @Published private(set) var export: Export? {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(export), forKey: "dataExport") }
    }
    /// Asking right now (the button shows it at once).
    @Published private(set) var asking = false
    /// Why the last ask didn't reach the server.
    @Published private(set) var problem: String?
    /// A tapped "export ready" notification: open the You page.
    @Published var opened = false

    private var polling: Task<Void, Never>?

    private init() {
        export = UserDefaults.standard.data(forKey: "dataExport").flatMap { try? JSONDecoder().decode(Export.self, from: $0) }
    }

    func request() {
        guard !asking else { return }
        asking = true
        problem = nil
        Task {
            defer { asking = false }
            // Permission and a push token, for the "ready" notification; without
            // them it still works, and the You page shows the link.
            let push = await LiveAlerts.shared.pushTarget()
            var body: [String: String] = [:]
            if let push { body = ["platform": push.platform, "app": push.app, "token": push.token] }
            if await call(Self.api, body) { poll() }
        }
    }

    /// The You page is showing: fresh news, and more while it's being built.
    func refresh() {
        Task { if await call(Self.api.appendingPathComponent("status"), [:]) { poll() } }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    private func poll() {
        guard export?.working == true, polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                _ = await self.call(Self.api.appendingPathComponent("status"), [:])
                if self.export?.working != true { break }
            }
            self?.polling = nil
        }
    }

    private struct Reply: Decodable { var export: Export? }

    /// POST a signed body; true when the server answered with an export.
    private func call(_ url: URL, _ fields: [String: String]) async -> Bool {
        guard let id = Identity.load() else { return false }
        var obj = fields
        obj["key"] = id.publicKey
        guard let body = try? JSONEncoder().encode(obj), let sig = try? id.key.signature(for: body) else { return false }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = body
        r.timeoutInterval = FeedClient.timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              let code = (resp as? HTTPURLResponse)?.statusCode else {
            problem = "Can't reach downwind.pro right now."
            return false
        }
        guard code == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            let why = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            problem = why.map { "The server said: \($0)" } ?? "The server said \(code)."
            return false
        }
        export = reply.export
        return true
    }
}

/// The You page's "Your data" section.
struct DataExportView: View {
    @ObservedObject private var exporter = DataExport.shared
    @State private var copied = false

    var body: some View {
        Group {
            if let e = exporter.export, e.working {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Building your export. You'll get a notification when it's ready.")
                        .font(.footnote)
                }
            } else if let e = exporter.export, e.state == "done", let url = e.url {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your export is ready").font(.headline)
                    Text(detail(e)).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    UIPasteboard.general.url = URL(string: url)
                    UIPasteboard.general.string = url
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy download link", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                exportButton("Export again")
            } else {
                if let e = exporter.export, e.state == "failed" {
                    Text(e.why ?? "The last export didn't work.").font(.footnote).foregroundStyle(.red)
                } else if exporter.export?.state == "expired" {
                    Text("Your last export's link has expired.").font(.footnote).foregroundStyle(.secondary)
                }
                exportButton("Export my data")
                Text("A zip of everything downwind.pro has about you: a GPX file for each run, a spreadsheet of "
                     + "your runs, a database, and a summary. You'll get a notification when it's ready.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let p = exporter.problem {
                Text(p).font(.footnote).foregroundStyle(.red)
            }
        }
        .onAppear { exporter.refresh() }
        .onDisappear { exporter.stop() }
    }

    private func exportButton(_ title: String) -> some View {
        Button {
            exporter.request()
        } label: {
            HStack {
                Label(title, systemImage: "square.and.arrow.down")
                if exporter.asking { Spacer(); ProgressView() }
            }
        }
        .disabled(exporter.asking)
    }

    private func detail(_ e: DataExport.Export) -> String {
        var bits: [String] = []
        if let n = e.runs { bits.append("\(n) runs") }
        if let s = e.size { bits.append(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
        if let x = e.expires {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            bits.append("link works until \(f.string(from: Date(timeIntervalSince1970: x)))")
        }
        return bits.joined(separator: " · ")
    }
}
