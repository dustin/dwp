import DwpFeed
import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#else
import WatchKit
#endif

/// Live run notifications (dwp #41, #46): when someone starts or finishes a
/// live run, dwp-api (live/app_push.py) sends an APNs alert to the devices
/// that asked for it. The settings live here and on the You page; they go
/// to POST /app/push signed with the device's key (Runs' Identity), in the
/// background and retried, never in anyone's way. Permission is asked when
/// a switch is on: "Help requests from other riders" (urgent quick
/// messages, from anyone) is on unless turned off, so a new install asks
/// once at launch. Tapping a notification opens the live map
/// on that rider (`opened`).
///
/// The watch (dwp #47) registers its own token with the same settings,
/// which the phone sends it (Pairing): a cellular watch out without the
/// phone still hears. Both get each alert; the system shows it once, on
/// whichever is in use.
@MainActor
final class LiveAlerts: ObservableObject {
    static let shared = LiveAlerts()
    static let api = AppAPI.app("push")
    static let ridersURL = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/runs/riders.csv")!

    struct Prefs: Codable, Equatable {
        var started = false
        var ended = false
        var everyone = true
        var riders: [String] = []
        /// Replays (dwp-live-replay) notify too: off unless asked for.
        var replays = false
        /// Unknown riders (devices not linked, live under a made-up name) notify too: off unless asked for.
        var guests = false
        /// "Tell me when they're close" (#67, #75, #76): per rider, today or
        /// every run. Shared by this device's group (its phone and watches,
        /// or its rider's devices): the server's list, with changes not yet
        /// sent laid over it.
        var asks: [Ask] = []
        /// Quick messages from the riders followed.
        var messages = false
        /// Urgent quick messages ("Need help") from anyone: on unless turned off.
        var help = true
        /// Riders saying they're going to a run (and moving or taking it back).
        var going = false

        /// Anything to register for.
        var on: Bool { started || ended || messages || help || going || !asks.isEmpty }
        /// Following riders (the Riders choice applies; asks name their own rider).
        var follows: Bool { started || ended || messages || going }

        init() {}

        // Settings saved before a field existed keep the rest.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            started = try c.decodeIfPresent(Bool.self, forKey: .started) ?? false
            ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
            everyone = try c.decodeIfPresent(Bool.self, forKey: .everyone) ?? true
            riders = try c.decodeIfPresent([String].self, forKey: .riders) ?? []
            replays = try c.decodeIfPresent(Bool.self, forKey: .replays) ?? false
            guests = try c.decodeIfPresent(Bool.self, forKey: .guests) ?? false
            asks = (try? c.decodeIfPresent([Ask].self, forKey: .asks)) ?? []  // older shapes: the server has them
            messages = try c.decodeIfPresent(Bool.self, forKey: .messages) ?? false
            help = try c.decodeIfPresent(Bool.self, forKey: .help) ?? true
            going = try c.decodeIfPresent(Bool.self, forKey: .going) ?? false
        }
    }

    /// One rider the group wants to hear is nearly there, at each of these
    /// minutes out (largest first): `day` (HST YYYY-MM-DD) for today only,
    /// each time at most once; nil for every run. As a change, no minutes
    /// stops asking about the rider.
    struct Ask: Codable, Equatable {
        var rider: String
        var minutes: [Int]
        var day: String?
        var every: Bool { day == nil }
        /// "20 · 10 min"
        var times: String { minutes.map(String.init).joined(separator: " · ") + " min" }
    }

    static let minuteChoices = [5, 10, 15, 20, 30]

    static var today: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// The standing ask about a rider: every run, or today's.
    func ask(_ rider: String) -> Ask? {
        prefs.asks.first { $0.rider == rider && ($0.every || $0.day == Self.today) }
    }

    /// Ask about a rider (or change the ask); no minutes stops it. Shown at
    /// once, sent in the background, the same from the phone or the watch.
    func setAsk(_ rider: String, minutes: [Int], every: Bool) {
        let change = Ask(rider: rider, minutes: Array(Set(minutes)).sorted(by: >), day: every ? nil : Self.today)
        pending = pending.filter { $0.rider != rider } + [change]
        prefs.asks = Self.applying([change], to: prefs.asks)
        kick()
    }

    /// Changes laid over a list: each replaces what was asked about its rider.
    static func applying(_ changes: [Ask], to asks: [Ask]) -> [Ask] {
        var out = asks
        for c in changes {
            out.removeAll { $0.rider == c.rider }
            if !c.minutes.isEmpty { out.append(c) }
        }
        return out.sorted { $0.rider < $1.rider }
    }

    /// What dwp-api last took: resend only when it changes. The asks aren't
    /// in it: they go as changes (`pending`) and come back as the group's.
    private struct Sent: Codable, Equatable {
        var prefs: Prefs
        var token: String?
    }

    /// Ask changes not yet taken by dwp-api, oldest first.
    private var pending: [Ask] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: "askChanges") }
    }
    /// Ask dwp-api for the group's list even if nothing changed here.
    private var fetch = false

    @Published var prefs: Prefs { didSet { if prefs != oldValue { changed() } } }
    /// Notifications are turned off for the app in Settings.
    @Published private(set) var denied = false
    /// Where registering stands, shown on the You pages: says why a device
    /// isn't getting alerts.
    @Published private(set) var status = "off"
    /// Riders to pick from (runs/riders.csv), cached.
    @Published private(set) var riders: [String]
    /// The rider a tapped notification is about: the live map opens on them.
    @Published var opened: String?

    private var token: String? { didSet { UserDefaults.standard.set(token, forKey: "pushToken") } }
    private var sending = false
    private var retry: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        prefs = (d.data(forKey: "liveAlerts").flatMap { try? JSONDecoder().decode(Prefs.self, from: $0) }) ?? Prefs()
        riders = d.stringArray(forKey: "riders") ?? []
        token = d.string(forKey: "pushToken")
        pending = (d.data(forKey: "askChanges").flatMap { try? JSONDecoder().decode([Ask].self, from: $0) }) ?? []
    }

    private var sent: Sent? {
        get { UserDefaults.standard.data(forKey: "pushSent").flatMap { try? JSONDecoder().decode(Sent.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "pushSent") }
    }

    private func changed() {
        UserDefaults.standard.set(try? JSONEncoder().encode(prefs), forKey: "liveAlerts")
        #if os(iOS)
        Pairing.shared.sendToWatch()  // the watch registers with the same settings
        #endif
        if prefs.on { ask() } else { kick() }
    }

    #if os(watchOS)
    /// The phone's settings (Pairing's application context). The asks the
    /// watch keeps itself: it hears the group's from dwp-api, so one made
    /// on the watch away from the phone isn't undone.
    func mirror(_ data: Data) {
        guard var p = try? JSONDecoder().decode(Prefs.self, from: data) else { return }
        p.asks = prefs.asks
        if p != prefs { prefs = p }
    }
    #endif

    private func registerForRemote() {
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        WKApplication.shared().registerForRemoteNotifications()
        #endif
    }

    /// The app came to the screen: a token can change, and an earlier send
    /// may still be waiting. Asks nothing of the person.
    func refresh() {
        let current = prefs.asks.filter { $0.every || $0.day == Self.today }  // yesterday's are done
        if current != prefs.asks { prefs.asks = current }
        fetch = sent?.token != nil || !prefs.asks.isEmpty  // asks the phone or watch made since
        guard prefs.on || sent?.token != nil || !pending.isEmpty else { return }
        if prefs.on {
            Task {
                let s = await UNUserNotificationCenter.current().notificationSettings()
                denied = s.authorizationStatus == .denied
                if denied { status = "notifications not allowed" }
                if s.authorizationStatus == .authorized || s.authorizationStatus == .provisional {
                    registerForRemote()
                } else if s.authorizationStatus == .notDetermined {
                    ask()  // the watch, with settings from the phone it never asked about
                }
            }
        }
        kick()
    }

    private func ask() {
        Task {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            denied = !ok
            status = ok ? (token == nil ? "waiting for a push token" : status) : "notifications not allowed"
            if ok { registerForRemote() }
            kick()
        }
    }

    /// From the app delegate.
    func got(token data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        if hex != token { token = hex }
        if prefs.on && status != "on" { status = "registering" }
        kick()
    }

    /// From the app delegate: no token (no push entitlement, no network).
    func noToken(_ error: Error) {
        status = "no push token: \(error.localizedDescription)"
    }

    #if os(iOS)
    static var platform: String {
        #if DEBUG
        "apns-sandbox"  // a build from Xcode gets sandbox tokens
        #else
        "apns"
        #endif
    }

    /// Where a one-off notification (a data export being ready) can go:
    /// asks for permission if it never has, and waits a few seconds at
    /// most for a token. nil: no notification, which is fine.
    func pushTarget() async -> (platform: String, app: String, token: String)? {
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        guard ok else { return nil }
        if token == nil {
            registerForRemote()
            for _ in 0..<20 where token == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let token else { return nil }
        return (Self.platform, Bundle.main.bundleIdentifier ?? "", token)
    }
    #endif

    func loadRiders() {
        Task {
            var req = URLRequest(url: Self.ridersURL)
            req.timeoutInterval = FeedClient.timeout
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return }
            let names = text.split(whereSeparator: \.isNewline).dropFirst()
                .compactMap { $0.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) }
                .filter { !$0.isEmpty }
            guard !names.isEmpty else { return }
            riders = names.sorted()
            UserDefaults.standard.set(riders, forKey: "riders")
        }
    }

    func kick() {
        Task { await flush() }
    }

    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.retry = nil
            await self?.flush()
        }
    }

    /// Tell dwp-api what this device wants, if that changed since it last
    /// heard. Off (or no token yet) is sent as token null, once.
    private func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        var switches = prefs
        switches.asks = []
        let want = Sent(prefs: switches, token: prefs.on ? token : nil)
        let changes = pending
        let fetching = fetch
        guard want != sent || !changes.isEmpty || fetching else {
            if sent?.token != nil { status = "on" } else if !prefs.on { status = "off" }
            return
        }
        if want.token == nil && sent?.token == nil && changes.isEmpty && !fetching {
            return  // nothing registered, nothing to take back; a token will come
        }
        guard let id = Identity.load() else { return }
        #if DEBUG
        let platform = "apns-sandbox"  // a build from Xcode gets sandbox tokens
        #else
        let platform = "apns"
        #endif
        let req = PushRegistration(key: id.publicKey, platform: platform, app: Bundle.main.bundleIdentifier ?? "",
                                   token: want.token, riders: prefs.everyone ? nil : prefs.riders,
                                   started: prefs.started, ended: prefs.ended, messages: prefs.messages,
                                   help: prefs.help, replays: prefs.replays, guests: prefs.guests, ask: changes,
                                   going: prefs.going)
        guard let body = try? JSONEncoder().encode(req), let sig = try? id.key.signature(for: body) else { return }
        var r = URLRequest(url: Self.api)
        r.httpMethod = "POST"
        r.httpBody = body
        r.timeoutInterval = FeedClient.timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              let code = (resp as? HTTPURLResponse)?.statusCode else {
            status = "can't reach the server, retrying"
            return retryLater()
        }
        switch code {
        case 200:
            sent = want
            if fetching { fetch = false }
            pending.removeAll { changes.contains($0) }
            if let group = (try? JSONDecoder().decode(PushReply.self, from: data))?.arriving {
                let asks = Self.applying(pending, to: group)
                if asks != prefs.asks { prefs.asks = asks }
            }
            status = want.token == nil ? "off" : "on"
        case 400:
            sent = want  // wrong in itself, resending won't help
            pending.removeAll { changes.contains($0) }
            status = "refused: " + (String(data: data, encoding: .utf8) ?? "400")
        default:
            status = "server said \(code), retrying"
            retryLater()
        }
    }
}

/// POST /app/push. riders null: everyone.
private struct PushRegistration: Encodable {
    var key: String
    var platform: String
    var app: String
    var token: String?
    var riders: [String]?
    var started: Bool
    var ended: Bool
    var messages: Bool
    var help: Bool
    var replays: Bool
    var guests: Bool
    var ask: [LiveAlerts.Ask]
    var going: Bool

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(platform, forKey: .platform)
        try c.encode(app, forKey: .app)
        try c.encode(token, forKey: .token)  // null unregisters
        if let riders { try c.encode(riders, forKey: .riders) } else { try c.encode("all", forKey: .riders) }
        try c.encode(started, forKey: .started)
        try c.encode(ended, forKey: .ended)
        try c.encode(messages, forKey: .messages)
        try c.encode(help, forKey: .help)
        try c.encode(replays, forKey: .replays)
        try c.encode(guests, forKey: .guests)
        try c.encode(ask.map { AskChange(rider: $0.rider, minutes: $0.minutes, every: $0.every, day: $0.day) },
                     forKey: .ask)
        try c.encode(going, forKey: .going)
    }

    enum CodingKeys: String, CodingKey { case key, platform, app, token, riders, started, ended, messages, help, replays, guests, ask, going }
}

/// One of POST /app/push's ask changes: {rider, minutes, every, day}.
private struct AskChange: Encodable {
    var rider: String
    var minutes: [Int]
    var every: Bool
    var day: String?
}

/// What POST /app/push answers that the app keeps: the group's asks.
private struct PushReply: Decodable {
    var arriving: [LiveAlerts.Ask]?
}
