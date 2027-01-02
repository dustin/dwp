import DwpFeed
import Foundation

/// Watch motion captures on their way to the dwp database (dwp #265,
/// live/API.md /app/motion). Each one the watch hands over (Pairing) is
/// kept here, beside its iCloud Drive copy, until dwp-api has all of it:
/// first offered (a small call, so a switched-off rider sends nothing of
/// it), then sent in the 4 MiB parts the server doesn't have yet. Turned
/// down, it's dropped and things are as they were before: the iCloud Drive
/// copy is all there is. "Later" (the run's upload isn't there yet) and no
/// connection keep it for the next try. Every call is in the background,
/// so nothing waits on it.
@MainActor
final class MotionUploads {
    static let shared = MotionUploads()

    private let dir: URL
    private var working = false
    private var retrying = false

    private init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("motion", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func url(_ upload: String) -> URL { dir.appendingPathComponent("\(upload).csv.gz") }

    /// A capture from the watch, for the run with that upload id.
    func accept(_ data: Data, upload: String) {
        guard (try? data.write(to: url(upload), options: .atomic)) != nil else { return }
        kick()
    }

    func kick() {
        Task { await step() }
    }

    struct Reply: Decodable {
        var accept: Bool
        var retry: Bool
        var have: [Int]
        var parts: Int
        var part_bytes: Int?
        var complete: Bool
    }

    private struct Answer: Decodable {
        var motion: Reply
    }

    private func step() async {
        guard !working else { return }
        working = true
        defer { working = false }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var later = false
        for f in files where f.lastPathComponent.hasSuffix(".csv.gz") {
            let upload = String(f.lastPathComponent.dropLast(".csv.gz".count))
            switch await send(f, upload: upload) {
            case .done: try? FileManager.default.removeItem(at: f)
            case .later: later = true
            }
        }
        if later { retryLater() }
    }

    private enum Outcome { case done, later }

    /// Offer one capture and send what the server lacks. Done: it has it
    /// all, or doesn't want it.
    private func send(_ f: URL, upload: String) async -> Outcome {
        guard let data = try? Data(contentsOf: f, options: .mappedIfSafe), !data.isEmpty else { return .done }
        guard let offer = await call("offer", ["upload": upload, "bytes": data.count], timeout: FeedClient.timeout)
        else { return .later }
        if !offer.accept { return offer.retry ? .later : .done }
        if offer.complete { return .done }
        let size = offer.part_bytes ?? 4 * 1024 * 1024
        for i in 0..<offer.parts where !offer.have.contains(i) {
            let part = data.subdata(in: (i * size)..<min((i + 1) * size, data.count))
            guard let r = await call("part", ["upload": upload, "part": i, "data": part.base64EncodedString()],
                                     timeout: 120)
            else { return .later }
            if !r.accept { return r.retry ? .later : .done }
            if r.complete { return .done }
        }
        return .later  // all sent, and still not complete: ask again
    }

    /// A signed POST /app/motion/<path>; nil when it didn't get an answer.
    private func call(_ path: String, _ fields: [String: Any], timeout: TimeInterval) async -> Reply? {
        guard let id = Identity.load() else { return nil }
        var all = fields
        all["key"] = id.publicKey
        guard let body = try? JSONSerialization.data(withJSONObject: all),
              let sig = try? id.key.signature(for: body) else { return nil }
        var req = URLRequest(url: AppAPI.app("motion/\(path)"))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return nil }
        switch (resp as? HTTPURLResponse)?.statusCode {
        case 200: return (try? JSONDecoder().decode(Answer.self, from: data))?.motion
        // refused as sent (an older server has no such call: 404): sending it again won't change that
        case 400, 404: return Reply(accept: false, retry: false, have: [], parts: 0, part_bytes: nil, complete: false)
        default: return nil
        }
    }

    /// Try again in 10 minutes while the app is running; the next upload
    /// pass (Uploads.kick) tries too.
    private func retryLater() {
        guard !retrying else { return }
        retrying = true
        Task {
            try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
            retrying = false
            kick()
        }
    }
}
