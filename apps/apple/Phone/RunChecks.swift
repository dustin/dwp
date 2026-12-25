import DwpFeed
import Foundation

/// What this phone computed of its runs, sent so the database can set it
/// beside what the import computed (dwp #195, POST /app/run-checks): once
/// per upload, rules version and build, kept until dwp-api acks it: not
/// while this phone isn't linked, nor before the upload reaches it (dwp
/// #200). Nothing on screen waits on it. Mirrors RunChecks.kt.
@MainActor
final class RunChecks {
    static let shared = RunChecks()
    static let api = AppAPI.app("run-checks")
    private static let keep = 200

    private struct Check: Codable, Equatable {
        var upload: String
        var rules: Int
        var app: String
        var stats: Stats

        /// The stats as JSON, kept as sent.
        struct Stats: Codable, Equatable {
            var json: Data
            init(_ json: Data) { self.json = json }
            init(from decoder: Decoder) throws {
                json = try JSONEncoder().encode(try decoder.singleValueContainer().decode(AnyJSON.self))
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(try JSONDecoder().decode(AnyJSON.self, from: json))
            }
        }
    }

    private let defaults = UserDefaults.standard
    private var sending = false

    /// The build, as "iphone/1.0.123".
    private let build: String = {
        let i = Bundle.main.infoDictionary
        return "iphone/\(i?["CFBundleShortVersionString"] as? String ?? "?").\(i?["CFBundleVersion"] as? String ?? "0")"
    }()

    private func key(_ upload: String, _ rules: Int) -> String { "\(upload)|\(rules)|\(build)" }

    private var sent: [String] {
        get { defaults.stringArray(forKey: "run-checks-sent") ?? [] }
        set { defaults.set(Array(newValue.suffix(Self.keep)), forKey: "run-checks-sent") }
    }

    private var pending: [Check] {
        get { defaults.data(forKey: "run-checks-pending").flatMap { try? JSONDecoder().decode([Check].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "run-checks-pending") }
    }

    /// One run's stats with rules version rules (≥ 1): queued unless already sent.
    func add(upload: String, rules: Int, stats: ImportStats.Stats) {
        guard rules >= 1, !sent.contains(key(upload, rules)),
              let json = try? JSONEncoder().encode(RunCheckStats(stats)) else { return }
        // the newest kept: one whose upload never arrives goes in time
        pending = Array((pending.filter { $0.upload != upload }
            + [Check(upload: upload, rules: rules, app: build, stats: .init(json))]).suffix(Self.keep))
        Task { await flush() }
    }

    /// Send what's waiting (when the app comes back: the last try may have had no signal).
    func kick() { Task { await flush() } }

    private struct Body: Encodable { var key: String; var checks: [Check] }
    private struct Reply: Decodable { var acked: [String] }

    private func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        // the newest, so ones still waiting for their upload don't hold up the rest
        let batch = Array(pending.suffix(50))
        // no key yet: kept, and sent with the next run's check
        guard !batch.isEmpty, let id = Identity.load(),
              let body = try? JSONEncoder().encode(Body(key: id.publicKey, checks: batch)),
              let sig = try? id.key.signature(for: body) else { return }
        var req = URLRequest(url: Self.api)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return }  // no answer: kept
        // 200: the uploads it acked (the rest wait: not linked, or the upload
        // not there yet); 400 refused, which it would be however often it's sent
        let done: [Check]
        switch status {
        case 200:
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return }
            let acked = Set(reply.acked.map { $0.lowercased() })
            done = batch.filter { acked.contains($0.upload.lowercased()) }
        case 400: done = batch
        default: return
        }
        sent += done.map { key($0.upload, $0.rules) }
        pending = pending.filter { !done.contains($0) }
    }
}

/// Any JSON value, to keep a check's stats as they were made.
private enum AnyJSON: Codable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([AnyJSON]), object([String: AnyJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([AnyJSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: AnyJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}
