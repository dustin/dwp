import DwpFeed
import Foundation

/// Live position for followers: every 10 s while a run records, the points
/// since the server's `last` go to POST /v1/live (live/app_live.py), signed
/// like run events. Anything that doesn't get through stays in the journal
/// and goes with the next batch, oldest first, so the trail fills in. The
/// last batch says `ended`. Nothing on screen waits on it.
///
/// Shared by the watch and the phone: each app has its own `Recorder` with
/// `record`. On the phone it holds off while the paired watch records with
/// live on (Pairing.watchLive), so followers see one track per rider.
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

    /// The run stopped: send what's left with `ended` now, while the workout
    /// still keeps the app running (followers see the run end at once), then
    /// retry for a while if that didn't get through. The upload carries the
    /// whole track anyway.
    func finish() async {
        loop?.cancel()
        loop = nil
        if await send(ended: true) { return }
        loop = Task { [weak self] in
            for i in 0..<40 {
                try? await Task.sleep(for: .seconds(i == 0 ? 3 : 30))
                let done = await self?.send(ended: true) ?? true
                if done { return }
            }
        }
    }

    /// The next batch, signed, built from the recorder's points and nothing
    /// kept: holding the run across a network wait would make the recorder
    /// copy every point on its next fix.
    private func batch(ended: Bool) -> (body: Data, sig: String, last: Int?, more: Bool)?? {
        guard refused == nil, let rec = Recorder.shared.record, rec.header.session == session,
              rec.header.live else { return .some(nil) }
        #if os(iOS)
        if Pairing.watchLive && (!ended || last == 0) { return .some(nil) }  // the watch is the live one
        #endif
        let points = Live.points(rec, after: last, limit: limit)
        let more = points.count == limit
        if points.isEmpty && !ended { return .some(nil) }
        guard let id = Identity.load() else { return nil }
        let body = LiveBody(key: id.publicKey, session: rec.header.session, spot: rec.header.spot,
                            started: rec.header.started, points: points, ended: ended && !more)
        guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else {
            return nil
        }
        return (data, sig.base64EncodedString(), points.last?.t, more)
    }

    /// true: nothing more to send.
    @discardableResult
    private func send(ended: Bool) async -> Bool {
        guard !sending else { return false }
        sending = true
        defer { sending = false }
        while true {
            guard let made = batch(ended: ended) else { return false }  // no key yet: later
            guard let b = made else { return true }                      // nothing to send
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = b.body
            req.timeoutInterval = Self.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(b.sig, forHTTPHeaderField: "X-Signature")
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
                if let r = try? JSONDecoder().decode(Reply.self, from: reply), let l = r.last {
                    last = max(last, Int(l))
                } else if let t = b.last {
                    last = max(last, t)
                }
                sentAt = Date()
                if !b.more { return true }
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
        var last: Double?  // the server stores REAL
    }

    private struct Problem: Decodable {
        var error: String
    }
}
