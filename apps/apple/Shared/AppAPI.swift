import DwpFeed
import Foundation

/// dwp-api's addresses (live/API.md): /public for anyone, /app for this
/// device's signed calls. Every /app reply carries `state`, the device's
/// whole view of itself (account, mine, uploads, export), so nothing polls
/// for status: a client that wants it without a change of its own asks for
/// the plain refresh, an /app/events call with no events.
enum AppAPI {
    static let host = URL(string: "https://api.downwind.pro")!

    /// A signed device call: POST /app/<path>.
    static func app(_ path: String) -> URL { host.appendingPathComponent("app/\(path)") }

    /// Anyone's: GET /public/<path>.
    static func everyone(_ path: String) -> URL { host.appendingPathComponent("public/\(path)") }

    private struct Refresh: Encodable {
        var key: String
        var events: [String] = []
    }

    /// The device's state, decoded as S (only the parts a caller wants), or
    /// nil when dwp-api can't be reached or says no.
    static func state<S: Decodable>(_: S.Type) async -> S? {
        guard let id = Identity.load(),
              let body = try? JSONEncoder().encode(Refresh(key: id.publicKey)),
              let sig = try? id.key.signature(for: body) else { return nil }
        var req = URLRequest(url: app("events"))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Stated<S>.self, from: data))?.state
    }
}

/// A reply's `state`, as S.
struct Stated<S: Decodable>: Decodable {
    var state: S
}
