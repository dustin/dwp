import CryptoKit
import DwpFeed
import Foundation
import SwiftUI

// The admin view and changes (api/src/API/Admin.hs), shared by the phone's
// You → Admin (Phone/AdminViews.swift) and the watch's (App/AdminPages.swift).
//
// Never blocks (Dustin's rule for API calls): the last view is kept on disk
// and shown at once, the push switch flips before dwp-api answers (and flips
// back if it says no), and every change says it's sending until it's done.

/// What POST /app/admin answers.
struct AdminData: Codable, Equatable {
    struct Push: Codable, Equatable {
        var off: Bool
        var since: Double?
    }

    struct Device: Codable, Equatable, Identifiable {
        var device: String
        var rider: String?
        var claim: String?
        var claimed: String?
        var model: String?
        var os: String?
        var ver: String?
        var via: String?
        var kind: String?
        var seen: String?
        var last: String?
        var hidden: Int?
        var quiet: Int?
        var n: Int?
        var id: String { device }
        var short: String { String(device.prefix(8)) }
        var isQuiet: Bool { (quiet ?? 0) != 0 }
        var isHidden: Bool { (hidden ?? 0) != 0 }
        /// "iPhone17,1 · iOS 26.2 · app 1.0.58"
        var about: String {
            [model, os, ver.map { "app \($0)" }].compactMap { $0 }.joined(separator: " · ")
        }
    }

    struct Ban: Codable, Equatable, Identifiable {
        var who: String
        var until: Double
        var id: String { who }
    }

    struct Admin: Codable, Equatable, Identifiable {
        var rider: String
        var added_by: String?
        var added_at: Double?
        var id: String { rider }
    }

    /// A real crew and who is in it; each rider's own flags aren't here.
    struct Crew: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var riders: [String]
    }

    var push: Push
    var requests: [Device]
    var devices: [Device]
    var bans: [Ban]
    var admins: [Admin]
    /// Missing from a view kept by an older build.
    var crews: [Crew]?
}

@MainActor
final class AdminStore: ObservableObject {
    static let shared = AdminStore()

    /// The last view dwp-api sent, kept so the page has something at once.
    @Published private(set) var data: AdminData?
    /// The push switch as tapped, until dwp-api answers.
    @Published private(set) var pushTapped: Bool?
    /// Changes on their way: keys from [busyKey].
    @Published private(set) var busy = Set<String>()
    /// The last thing that went wrong, shown until the next change.
    @Published var problem: String?
    @Published var days = 7

    private let file: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = dir.appendingPathComponent("admin.json")
        data = try? JSONDecoder().decode(AdminData.self, from: Data(contentsOf: file))
    }

    var pushOff: Bool { pushTapped ?? data?.push.off ?? false }

    static func busyKey(_ op: String, _ target: String = "") -> String { op + ":" + target }

    func refresh() async {
        if let got = await post("admin", [:]) { take(got) }
    }

    /// One change (live/API.md POST /app/admin/change): true once done.
    /// [key] tells apart changes of one kind on different things (a crew's
    /// riders) without sending it, as [target] is sent.
    @discardableResult
    func change(_ op: String, target: String = "", key extra: String = "", _ fields: [String: Any] = [:]) async -> Bool {
        let key = Self.busyKey(op, target.isEmpty ? extra : target)
        guard !busy.contains(key) else { return false }
        busy.insert(key)
        problem = nil
        if op == "push", let off = fields["off"] as? Bool { pushTapped = off }
        defer {
            busy.remove(key)
            if op == "push" { pushTapped = nil }
        }
        var body = fields
        body["op"] = op
        if !target.isEmpty { body["target"] = target }
        guard let got = await post("admin/change", body) else { return false }
        take(got)
        return true
    }

    private func take(_ got: AdminData) {
        data = got
        try? JSONEncoder().encode(got).write(to: file, options: .atomic)
    }

    private struct Reply: Decodable {
        var state: State?
        struct State: Decodable { var admin: Bool? }
    }

    private struct Refusal: Decodable { var error: String }

    /// A signed POST; the view, or nil with [problem] saying why.
    private func post(_ path: String, _ fields: [String: Any]) async -> AdminData? {
        var all = fields
        all["days"] = days
        guard let id = Identity.load() else { problem = "This device has no key yet."; return nil }
        all["key"] = id.publicKey
        guard let body = try? JSONSerialization.data(withJSONObject: all),
              let sig = try? id.key.signature(for: body) else { problem = "Couldn't sign that."; return nil }
        var req = URLRequest(url: AppAPI.app(path))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        let got: Data, resp: URLResponse
        do {
            (got, resp) = try await URLSession.shared.data(for: req)
        } catch {
            // A page that went away (or a pull to refresh SwiftUI dropped)
            // isn't a problem to show on every admin page.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { return nil }
            problem = "Couldn't reach downwind.pro. Try again in a bit."
            return nil
        }
        guard let status = (resp as? HTTPURLResponse)?.statusCode else {
            problem = "Couldn't reach downwind.pro. Try again in a bit."
            return nil
        }
        switch status {
        case 200:
            if let admin = (try? JSONDecoder().decode(Reply.self, from: got))?.state?.admin {
                Runs.shared.heardAdmin(admin)
            }
            guard let d = try? JSONDecoder().decode(AdminData.self, from: got) else {
                problem = "downwind.pro answered with something this app doesn't understand."
                return nil
            }
            // it answered, so an earlier failure no longer stands (#256)
            problem = nil
            return d
        case 403:
            Runs.shared.heardAdmin(false)
            problem = "This device isn't an admin's any more."
        case 400:
            problem = (try? JSONDecoder().decode(Refusal.self, from: got))?.error ?? "downwind.pro said no."
        default:
            problem = "downwind.pro said \(status). Try again in a bit."
        }
        return nil
    }
}

/// Times as the admin views show them: 24-hour, the date only when it isn't today.
enum AdminTime {
    static func show(_ t: Double) -> String { show(Date(timeIntervalSince1970: t)) }

    static func show(iso: String?) -> String? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        return f.date(from: iso).map(show)
    }

    static func show(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDateInToday(d) ? Units.current.clockPattern : Units.current.dateTimePattern
        return f.string(from: d)
    }
}

/// How long a ban lasts: the bot's 30m, 2h, 1d, and a week.
struct BanChoices: View {
    let who: String

    var body: some View {
        ForEach([("30 minutes", 30), ("2 hours", 120), ("1 day", 1440), ("7 days", 10080)], id: \.1) { label, minutes in
            Button(label, role: .destructive) {
                Task { await AdminStore.shared.change("ban", ["who": who, "minutes": minutes]) }
            }
        }
    }
}
