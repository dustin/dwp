import DwpFeed
import Foundation

/// Live position for followers: every 10 s while a run records, the points
/// since the server's `last` go to POST /v1/live (live/app_live.py), signed
/// like run events. Anything that doesn't get through stays in the journal
/// and goes with the next batch, oldest first, so the trail fills in. The
/// last batch says `ended`. Nothing on screen waits on it.
@MainActor
final class LiveSender: ObservableObject {
    static let shared = LiveSender()
    static let api = URL(string: "https://api.downwind.pro/v1/live")!
    static let every: Duration = .seconds(10)
    static let timeout: TimeInterval = 8

    /// When a batch last got through.
    @Published private(set) var sentAt: Date?
    /// Why live is off for this run (the server refused it).
    @Published private(set) var refused: String?
    /// Why the last try didn't get through (it keeps trying).
    @Published private(set) var failing: String?

    private var last = 0
    private var limit = Live.maxPoints
    private var session: String?
    private var loop: Task<Void, Never>?
    private var sending = false

    /// A run started (or came back after a crash: the server's `last` says
    /// where to pick up).
    func begin() {
        guard let id = Recorder.shared.record?.header.session else { return }
        if id != session {
            session = id
            last = 0
            sentAt = nil
            refused = nil
            failing = nil
            limit = Live.maxPoints
        }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.send(ended: false)
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    /// The run stopped: send what's left with `ended`, retrying for a while.
    /// The upload carries the whole track anyway.
    func finish() {
        loop?.cancel()
        loop = Task { [weak self] in
            for _ in 0..<40 {
                let done = await self?.send(ended: true) ?? true
                if done { return }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// true: nothing more to send.
    @discardableResult
    private func send(ended: Bool) async -> Bool {
        guard !sending, refused == nil, let rec = Recorder.shared.record, rec.header.session == session else {
            return true
        }
        guard rec.header.live else { return true }
        sending = true
        defer { sending = false }
        while true {
            let points = Live.points(rec, after: last, limit: limit)
            let more = points.count == limit
            if points.isEmpty && !ended { return true }
            guard let id = Identity.load() else { return false }
            let body = LiveBody(key: id.publicKey, session: rec.header.session, spot: rec.header.spot,
                                started: rec.header.started, points: points, ended: ended && !more)
            guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else {
                return false
            }
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = data
            req.timeoutInterval = Self.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
            let got: (Data, URLResponse)
            do { got = try await URLSession.shared.data(for: req) } catch {
                failing = "no connection"
                return false
            }
            let reply = got.0
            guard let status = (got.1 as? HTTPURLResponse)?.statusCode else { return false }
            failing = status == 200 ? nil : "HTTP \(status)"
            switch status {
            case 200:
                if let r = try? JSONDecoder().decode(Reply.self, from: reply) {
                    last = max(last, r.last ?? 0)
                } else if let p = points.last {
                    last = max(last, p.t)
                }
                sentAt = Date()
                if !more { return true }
            case 413:
                limit = max(60, limit / 2)  // smaller batches
            case 400, 401, 403:
                let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error
                refused = why ?? "refused (\(status))"
                return true
            default:
                return false  // 429, 5xx: next tick
            }
        }
    }

    private struct Reply: Decodable {
        var last: Int?
    }

    private struct Problem: Decodable {
        var error: String
    }
}
