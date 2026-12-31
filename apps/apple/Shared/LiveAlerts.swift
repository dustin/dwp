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
/// a switch is on: help requests (urgent quick messages, "Need help") are on
/// in every crew unless turned off, so a new install asks once at launch. Tapping a notification opens the live map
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

    /// The five kinds a crew says something about. "Any registered user" and
    /// "unregistered users" are both of these: the device's own, one for a
    /// rider we know and one for a rider we don't. Help (Need help, and the
    /// message after one) is on unless turned off, in every crew.
    struct Flags: Codable, Equatable {
        var going = false
        var started = false
        var ended = false
        var messages = false
        var help = true
        /// Which runs it hears about (dwp #116): downwinds only (the default),
        /// or any run; and of those only these activity slugs, nil for any.
        /// Starts, finishes and messages go by them; a call for help never.
        var downwindOnly = true
        var activities: [String]? = nil

        /// Anything on.
        var on: Bool { going || started || ended || messages || help }

        // Spelled out, not left to the memberwise initializer's synthesis: an
        // explicit init that only declares its parameters takes them and keeps
        // nothing, so every Flags made here came out all off — which is how a
        // crew that had been told "notify" came back reading "ignore" while the
        // JSON in front of it said otherwise.
        init(going: Bool = false, started: Bool = false, ended: Bool = false, messages: Bool = false,
             help: Bool = true, downwindOnly: Bool = true, activities: [String]? = nil) {
            self.going = going
            self.started = started
            self.ended = ended
            self.messages = messages
            self.help = help
            self.downwindOnly = downwindOnly
            self.activities = activities
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            going = try c.decodeIfPresent(Bool.self, forKey: .going) ?? false
            started = try c.decodeIfPresent(Bool.self, forKey: .started) ?? false
            ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
            messages = try c.decodeIfPresent(Bool.self, forKey: .messages) ?? false
            help = try c.decodeIfPresent(Bool.self, forKey: .help) ?? true
            downwindOnly = try c.decodeIfPresent(Bool.self, forKey: .downwindOnly) ?? true
            activities = try c.decodeIfPresent([String].self, forKey: .activities)
        }

        enum CodingKeys: String, CodingKey {
            case going, started, ended, messages, help, activities
            case downwindOnly = "downwind_only"
        }

        /// "Downwinds", "Any run", or the activities picked.
        var runsSummary: String {
            if let activities, !activities.isEmpty {
                return (downwindOnly ? "Downwind " : "") + activities.joined(separator: ", ")
            }
            return downwindOnly ? "Downwinds" : "Any run"
        }
    }

    /// The conditions alert levels (dwp #139), as dwp-api names them, lowest first.
    static let conditionLevels: [(key: String, name: String, from: String)] = [
        ("consider", "Worth considering", "4/10+"), ("good", "Looking good", "7/10+"), ("really", "Really good", "10/10")]
    /// The two sides the run rating rates.
    static let conditionSides: [(key: String, name: String)] = [("kihei", "Kīhei"), ("ns", "North shore")]

    struct Prefs: Codable, Equatable {
        /// "Any registered user": what this device says for itself and for
        /// every rider known to it.
        var registered = Flags()
        /// "Unregistered users": the same four for a rider we don't know — a
        /// device that hasn't named itself, or one live under a made-up name.
        var unregistered = Flags()
        /// "Tell me when they're close" (#67, #75, #76): per rider, today or
        /// every run. Shared by this device's group (its phone and watches,
        /// or its rider's devices): the server's list, with changes not yet
        /// sent laid over it.
        var asks: [Ask] = []
        /// Conditions alerts (dwp #139): per side ("kihei", "ns"), the lowest
        /// level to hear ("consider", "good", "really"); a side not here is off.
        var conditions: [String: String] = [:]

        /// Anything to register for.
        var on: Bool { registered.on || unregistered.on || !asks.isEmpty || !conditions.isEmpty }
        /// Following riders (the Riders choice applies; asks name their own rider).
        var follows: Bool { registered.on || unregistered.on }

        init() {}

        // Settings saved before a field existed keep the rest. The four used
        // to sit at the top level and are now `registered`; a `guests` from
        // before the unregistered crew was a crew opens all four of those, so
        // an upgrade doesn't quietly stop telling anybody. The keys this app
        // no longer writes come from a container of their own, since they have
        // no property to write back to.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let once = try decoder.container(keyedBy: Once.self)
            let flat = Flags(going: try once.decodeIfPresent(Bool.self, forKey: .going) ?? false,
                             started: try once.decodeIfPresent(Bool.self, forKey: .started) ?? false,
                             ended: try once.decodeIfPresent(Bool.self, forKey: .ended) ?? false,
                             messages: try once.decodeIfPresent(Bool.self, forKey: .messages) ?? false)
            let guests = try once.decodeIfPresent(Bool.self, forKey: .guests) ?? false
            registered = (try? c.decodeIfPresent(Flags.self, forKey: .registered)) ?? flat
            unregistered = (try? c.decodeIfPresent(Flags.self, forKey: .unregistered))
                ?? Flags(going: guests, started: guests, ended: guests, messages: guests)
            asks = (try? c.decodeIfPresent([Ask].self, forKey: .asks)) ?? []  // older shapes: the server has them
            conditions = (try? c.decodeIfPresent([String: String].self, forKey: .conditions)) ?? [:]
            // Help used to be one switch of its own, for every rider: it is
            // each crew's now, and a phone that had it off keeps it off in both.
            if let help = try once.decodeIfPresent(Bool.self, forKey: .help) {
                registered.help = help
                unregistered.help = help
            }
        }

        enum CodingKeys: String, CodingKey { case registered, unregistered, asks, conditions }

        /// Read once, on the way up from a settings file this app used to write.
        enum Once: String, CodingKey { case going, started, ended, messages, guests, help }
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

    /// One crew as POST /app/crews shows it: the real ones and the two that
    /// cover everyone, each saying the same five kinds.
    struct Crew: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var riders: [String] = []
        /// Which of the two that cover everyone this is — "registered" or
        /// "unregistered" — or nil for a real one. dwp-api says so, so the app
        /// need not know the reserved ids.
        var virtual: String?
        var going: Bool?
        var started: Bool?
        var ended: Bool?
        var messages: Bool?
        /// Nil from a server from before help was a crew's: it was on then.
        var help: Bool?
        /// Which runs (dwp #116). Nil from an older server: it heard about every run.
        var downwindOnly: Bool?
        var activities: [String]?

        enum CodingKeys: String, CodingKey {
            case id, name, riders, virtual, going, started, ended, messages, help, activities
            case downwindOnly = "downwind_only"
        }

        /// What this crew says, or nil before the list arrives.
        var flags: Flags? {
            guard let going, let started, let ended, let messages else { return nil }
            return Flags(going: going, started: started, ended: ended, messages: messages, help: help ?? true,
                         downwindOnly: downwindOnly ?? false, activities: activities)
        }

        /// A set of riders the device is in, as opposed to one that covers
        /// everyone. Only these are changed through POST /app/crews/flags.
        var real: Bool { virtual == nil }

        /// What a virtual crew stands for, for the screen to say.
        var standsFor: String {
            virtual == "unregistered"
                ? "A rider who isn't linked, or is live under a made-up name."
                : "Every rider we know, in a crew or not. A crew can add to this, never take away."
        }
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

    /// Anything this device has to register for. Not [Prefs.on], which is only
    /// what this device says of its own two: a real crew's flags live on the
    /// membership, not in [Prefs]. A device that turned its own switches and
    /// help off and kept only a crew on would otherwise send `token: null`,
    /// and dwp-api takes the row it pushes to away with it — so the crew's
    /// news never arrives either.
    var something: Bool {
        prefs.on || crews.contains { $0.real && ($0.flags?.on ?? false) }
    }

    private init() {
        let d = UserDefaults.standard
        prefs = (d.data(forKey: "liveAlerts").flatMap { try? JSONDecoder().decode(Prefs.self, from: $0) }) ?? Prefs()
        riders = d.stringArray(forKey: "riders") ?? []
        token = d.string(forKey: "pushToken")
        pending = (d.data(forKey: "askChanges").flatMap { try? JSONDecoder().decode([Ask].self, from: $0) }) ?? []
        // The crews as of the last launch, so the You page is not an empty
        // list on every one of them. Stale by however long the phone has been
        // off, and loadCrews() replaces it as soon as dwp-api answers.
        crews = (d.data(forKey: "crews").flatMap { try? JSONDecoder().decode([Crew].self, from: $0) }) ?? []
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
        if something { ask() } else { kick() }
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
        guard something || sent?.token != nil || !pending.isEmpty else { return }
        if something {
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
        if something && status != "on" { status = "registering" }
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

    /// The riders worth asking about, from runs/riders.csv (#254): those with
    /// runs, never the anonymous rider or a test one. A file without a runs
    /// column keeps everyone named.
    static func ridersToAsk(_ csv: String) -> [String] {
        let lines = csv.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let header = lines.first else { return [] }
        let runs = header.firstIndex(of: "runs")
        return lines.dropFirst().compactMap { row in
            guard let name = row.first, !name.isEmpty, name != "anonymous",
                  !["test-user", "testrider", "test-rider"].contains(where: name.hasPrefix) else { return nil }
            if let runs, runs < row.count, (Int(row[runs]) ?? 0) == 0 { return nil }
            return name
        }
    }

    func loadRiders() {
        Task {
            var req = URLRequest(url: Self.ridersURL)
            req.timeoutInterval = FeedClient.timeout
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return }
            let names = Self.ridersToAsk(text)
            guard !names.isEmpty else { return }
            riders = names.sorted()
            UserDefaults.standard.set(riders, forKey: "riders")
        }
    }

    /// The crews this device is shown: its rider's, then the two that cover
    /// everyone. Only the real ones are changed from here — the two virtual
    /// ones are this device's own switches, which POST /app/push carries.
    /// Kept in UserDefaults, so the screen has them the moment it opens rather
    /// than an empty list and a spinner on every launch.
    @Published private(set) var crews: [Crew] = []

    /// Everyone in a real crew this device's rider is in, lowercased: whose
    /// going and went the run cards pick out (#95).
    var crewRiders: Set<String> {
        Set(crews.filter(\.real).flatMap(\.riders).map { $0.lowercased() })
    }

    /// Why the last crew request didn't work, for the crew's own page to say.
    /// A crew is made by hand and a device may only change one it is in, so
    /// this is where a refusal lands — and where it used to go unheard.
    @Published var crewNote: String?

    /// Bumped for every change to a real crew's flags; a change's list is
    /// taken only while it is still the newest. Flipping two toggles quickly
    /// sends two requests, and the first one's answer coming back last would
    /// put the screen back to what it was while dwp-api already holds the
    /// newer one.
    private var crewSeq = 0
    /// The newest change to each crew, by crew id: a change that failed puts
    /// its own crew back unless a newer change to that same crew went out.
    /// Kept apart from loadCrews(), so a list asked for while a change was in
    /// flight (going back to the list, offline on a beach) can't stop that
    /// change from putting its toggle back when it fails.
    private var crewLatest: [String: Int] = [:]
    /// Changes not answered yet. A list asked for meanwhile may predate them,
    /// so it isn't taken; the change's own answer carries the whole list.
    private var crewsInFlight = 0
    /// Bumped for every list asked for, so an older list can't replace a newer one.
    private var loadSeq = 0

    /// Which crews this device is in, then asked for again. An unlinked device
    /// is in no real crew and is shown only the two that cover everyone.
    func loadCrews() {
        loadSeq &+= 1
        let seq = loadSeq
        let changes = crewSeq
        guard let id = Identity.load() else {
            crewNote = "this phone has no key of its own yet"
            return
        }
        Task {
            let out = await crewList(AppAPI.app("crews"), body: CrewKey(key: id.publicKey))
            // answered after a newer list was asked for, or while a change to a
            // crew went out or is still in flight: that change's answer wins
            guard seq == loadSeq, changes == crewSeq, crewsInFlight == 0 else { return }
            if let found = out.crews {
                keep(found)
                crewNote = nil
            } else {
                crewNote = out.why
                log("crews: \(out.why ?? "no answer")")
            }
        }
    }

    /// Take a list of crews as what this device's crews are: on screen, and
    /// kept so the next launch has them without asking.
    private func keep(_ list: [Crew]) {
        crews = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "crews")
    }

    /// What one crew says right now, which is where its toggles read from and
    /// write to: for a crew that covers everyone, this device's own switches,
    /// which it owns; for a real one, dwp-api's.
    func flags(_ crew: Crew) -> Flags {
        switch crew.virtual {
        case "registered": return prefs.registered
        case "unregistered": return prefs.unregistered
        default: return crew.flags ?? Flags()
        }
    }

    /// Change what one crew says. The two that cover everyone are this
    /// device's own switches, so they change here and go with the next
    /// POST /app/push; a real crew's go to dwp-api, and change here at once
    /// too, so the toggle is right while the request is in flight. Refused
    /// for a crew the rider isn't in: a crew is made by hand, and this only
    /// changes what was already agreed.
    func setCrewFlags(_ crew: Crew, _ f: Flags) {
        switch crew.virtual {
        case "registered": prefs.registered = f
        case "unregistered": prefs.unregistered = f
        default:
            crewNote = nil
            // What it says now, to put back if dwp-api won't take the change —
            // a switch left lit over a crew that still says no is worse than
            // one that goes back on its own.
            let before = flags(crew)
            guard let id = Identity.load() else { crewNote = "can't sign without this phone's key"; return }
            crewSeq &+= 1
            let seq = crewSeq
            crewLatest[crew.id] = seq
            crewsInFlight += 1
            patch(crew.id, f)
            let body = CrewFlags(key: id.publicKey, crew: crew.id, going: f.going, started: f.started,
                                 ended: f.ended, messages: f.messages, help: f.help,
                                 downwindOnly: f.downwindOnly, activities: f.activities)
            Task {
                let out = await crewList(AppAPI.app("crews/flags"), body: body)
                crewsInFlight -= 1
                guard let found = out.crews else {
                    // Put this crew back, unless a newer change to it went out:
                    // that one's answer says what it is.
                    if crewLatest[crew.id] == seq {
                        crewNote = out.why
                        patch(crew.id, before)
                    }
                    log("setCrewFlags \(crew.name): \(out.why ?? "no answer")")
                    return
                }
                // An older answer, after a newer change went out: the newer
                // one's list is the one to keep.
                guard seq == crewSeq else { return }
                keep(found)
                // A crew may be the only thing this device has on, so the next
                // registration is due however the switches read, and it may
                // be the first thing to ask for permission or a token.
                refresh()
            }
        }
    }

    /// A real crew's flags, changed here at once: dwp-api's reply replaces
    /// them, and says whether it took.
    private func patch(_ id: String, _ f: Flags) {
        keep(crews.map { crew in
            guard crew.id == id else { return crew }
            var out = crew
            out.going = f.going
            out.started = f.started
            out.ended = f.ended
            out.messages = f.messages
            out.help = f.help
            out.downwindOnly = f.downwindOnly
            out.activities = f.activities
            return out
        })
    }

    /// A crew request's answer. `crews` is the list dwp-api gave; `why` says
    /// what went wrong when there isn't one — no key, no network, a refusal, a
    /// route that isn't there, or a reply that isn't a crew list. Every one of
    /// these used to look the same: a toggle that went back on its own.
    private struct CrewOut {
        var crews: [Crew]?
        var why: String?
    }

    /// POST /app/crews, or /app/crews/flags, and what came back.
    private func crewList(_ url: URL, body: some Encodable) async -> CrewOut {
        guard let id = Identity.load() else { return CrewOut(why: "can't sign without this phone's key") }
        guard let data = try? JSONEncoder().encode(body),
              let sig = try? id.key.signature(for: data) else { return CrewOut(why: "can't sign the request") }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = data
        r.timeoutInterval = FeedClient.timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        r.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: r) else {
            return CrewOut(why: "can't reach \(url.host ?? "api.downwind.pro")")
        }
        guard let code = (resp as? HTTPURLResponse)?.statusCode else { return CrewOut(why: "no answer") }
        guard code == 200 else {
            return CrewOut(why: "dwp-api said \(code): " + (String(data: data, encoding: .utf8) ?? ""))
        }
        guard let reply = try? JSONDecoder().decode(CrewReply.self, from: data) else {
            return CrewOut(why: "dwp-api said 200, but not a crew list: " + (String(data: data, encoding: .utf8) ?? ""))
        }
        return CrewOut(crews: reply.crews)
    }

    /// Riders to pick from for an ask: every rider (runs/riders.csv, cached),
    /// everyone across the crews this device is in, and whoever is already
    /// asked about. An ask names its own rider, so it isn't limited to crews:
    /// a guest, or a rider in no crew, would otherwise have nobody to pick.
    var askChoices: [String] {
        Array(Set(riders + crews.flatMap(\.riders) + prefs.asks.map(\.rider))).sorted()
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
        let want = Sent(prefs: switches, token: something ? token : nil)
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
                                   token: want.token, registered: prefs.registered,
                                   unregistered: prefs.unregistered, conditions: prefs.conditions, ask: changes)
        guard let body = try? JSONEncoder().encode(req), let sig = try? id.key.signature(for: body) else { return }
        var r = URLRequest(url: Self.api)
        r.httpMethod = "POST"
        r.httpBody = body
        r.timeoutInterval = FeedClient.timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        r.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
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

/// POST /app/push. There is no list of riders followed: the rider's crews
/// on the server say who a device hears about. The two crews that cover
/// everyone are this device's own, and go as the five flat switches each.
private struct PushRegistration: Encodable {
    var key: String
    var platform: String
    var app: String
    var token: String?
    var registered: LiveAlerts.Flags
    var unregistered: LiveAlerts.Flags
    var conditions: [String: String]
    var ask: [LiveAlerts.Ask]

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(platform, forKey: .platform)
        try c.encode(app, forKey: .app)
        try c.encode(token, forKey: .token)  // null unregisters
        try c.encode(registered.going, forKey: .going)
        try c.encode(registered.started, forKey: .started)
        try c.encode(registered.ended, forKey: .ended)
        try c.encode(registered.messages, forKey: .messages)
        try c.encode(unregistered.going, forKey: .unregisteredGoing)
        try c.encode(unregistered.started, forKey: .unregisteredStarted)
        try c.encode(unregistered.ended, forKey: .unregisteredEnded)
        try c.encode(unregistered.messages, forKey: .unregisteredMessages)
        try c.encode(registered.help, forKey: .help)
        try c.encode(unregistered.help, forKey: .unregisteredHelp)
        // which runs each of the two hears about (dwp #116); activities null: any
        try c.encode(registered.downwindOnly, forKey: .downwindOnly)
        try c.encode(registered.activities, forKey: .activities)
        try c.encode(unregistered.downwindOnly, forKey: .unregisteredDownwindOnly)
        try c.encode(unregistered.activities, forKey: .unregisteredActivities)
        // every side, off when not picked (dwp #139)
        var sides: [String: String] = [:]
        for side in LiveAlerts.conditionSides { sides[side.key] = conditions[side.key] ?? "off" }
        try c.encode(sides, forKey: .conditions)
        try c.encode(ask.map { AskChange(rider: $0.rider, minutes: $0.minutes, every: $0.every, day: $0.day) },
                     forKey: .ask)
    }

    enum CodingKeys: String, CodingKey {
        case key, platform, app, token, help, ask, activities, conditions
        case downwindOnly = "downwind_only"
        case unregisteredDownwindOnly = "unregistered_downwind_only"
        case unregisteredActivities = "unregistered_activities"
        case going, started, ended, messages
        case unregisteredGoing = "unregistered_going"
        case unregisteredStarted = "unregistered_started"
        case unregisteredEnded = "unregistered_ended"
        case unregisteredMessages = "unregistered_messages"
        case unregisteredHelp = "unregistered_help"
    }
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

/// POST /app/crews: {key}.
struct CrewKey: Encodable {
    var key: String
}

/// POST /app/crews/flags: {key, crew, going, started, ended, messages}. All
/// four, so a body that meant to turn one off doesn't turn the rest off with
/// it. The two virtual crews are not set here — they're this device's own
/// switches, which POST /app/push carries.
struct CrewFlags: Encodable {
    var key: String
    var crew: String
    var going: Bool
    var started: Bool
    var ended: Bool
    var messages: Bool
    var help: Bool
    /// Which runs (dwp #116); activities null: any.
    var downwindOnly: Bool
    var activities: [String]?

    enum CodingKeys: String, CodingKey {
        case key, crew, going, started, ended, messages, help, activities
        case downwindOnly = "downwind_only"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(crew, forKey: .crew)
        try c.encode(going, forKey: .going)
        try c.encode(started, forKey: .started)
        try c.encode(ended, forKey: .ended)
        try c.encode(messages, forKey: .messages)
        try c.encode(help, forKey: .help)
        try c.encode(downwindOnly, forKey: .downwindOnly)
        try c.encode(activities, forKey: .activities)  // null, not left out: any activity
    }
}

/// What POST /app/crews answers: the crews, and what the app keeps of them.
struct CrewReply: Decodable {
    var crews: [LiveAlerts.Crew]
}

/// One line about what a crew request did, in the console of a build run from
/// Xcode. Everything here used to fail in silence — a list that stayed empty,
/// a toggle that went back on its own — with nothing to say which it was.
private func log(_ message: String) {
    #if DEBUG
    print("LiveAlerts: \(message)")
    #endif
}
