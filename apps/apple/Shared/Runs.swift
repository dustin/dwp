import CryptoKit
import Darwin
import DwpFeed
import Foundation
import Security

/// Going / went / ratings (DwpFeed/Runs.swift): the taps change local state
/// at once and go out later; each ack brings back what all my devices said. The outbox is a file, sent after each change,
/// when the app comes to the screen and in the watch's background refresh;
/// an event leaves it only once dwp-api says it's stored.
///
/// No sign-in: the device makes an Ed25519 key on first use and keeps it,
/// with its seq counter, in the Keychain; dwp-api knows it by a hash of the
/// public key.
@MainActor
final class Runs: ObservableObject {
    static let shared = Runs()
    static let api = AppAPI.app("events")
    /// Posted when this device's name turns linked: uploads held for it go.
    static let linked = Notification.Name("pro.downwind.linked")

    @Published private(set) var log: RunLog
    /// This device is linked to an admin rider (the state's `admin`): the
    /// You page shows the admin controls. Kept, so they show at once.
    @Published private(set) var isAdmin = UserDefaults.standard.bool(forKey: "isAdmin")
    /// How numbers read for this person (dwp #255): kept, so the first draw
    /// has them; dwp-api's (any reply's state.units) once heard, so all their
    /// devices agree. A change made here waits under "unitsUnsent" until
    /// dwp-api has it, and wins over what a reply says until then.
    @Published private(set) var units: Units = Runs.keptUnits()
    private var sending = false
    private let file: URL

    init() {
        let dir = Walk.on ? Walk.storage : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("runs.json")
        log = (try? JSONDecoder().decode(RunLog.self, from: Data(contentsOf: file))) ?? RunLog()
        Units.current = units
    }

    nonisolated private static func keptUnits() -> Units {
        let m = UserDefaults.standard.dictionary(forKey: "units") as? [String: String] ?? [:]
        return Units.from(m)
    }

    private func keepUnits(_ u: Units) {
        Units.current = u
        guard u != units else { return }
        units = u
        UserDefaults.standard.set(u.asMap, forKey: "units")
    }

    /// What a reply's state says, unless a change of mine hasn't reached dwp-api yet.
    func heardUnits(_ m: [String: String]) {
        guard UserDefaults.standard.dictionary(forKey: "unitsUnsent") == nil else { return }
        keepUnits(Units.from(m))
    }

    /// The person picked new units: kept at once, sent in the background.
    func setUnits(_ u: Units) {
        keepUnits(u)
        UserDefaults.standard.set(u.asMap, forKey: "unitsUnsent")
        Task { await sendUnits() }
    }

    private struct UnitsBody: Encodable {
        var key: String
        var units: [String: String]
    }

    /// The unsent change, if any: kept until dwp-api answers (or refuses it).
    private func sendUnits() async {
        guard let unsent = UserDefaults.standard.dictionary(forKey: "unitsUnsent") as? [String: String],
              let id = Identity.load(),
              let body = try? JSONEncoder().encode(UnitsBody(key: id.publicKey, units: Units.from(unsent).asMap)),
              let sig = try? id.key.signature(for: body) else { return }
        var req = URLRequest(url: AppAPI.app("units"))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let got = try? await URLSession.shared.data(for: req),
              let status = (got.1 as? HTTPURLResponse)?.statusCode, status == 200 || status == 400 else { return }
        // only if no newer change came while this one was on its way
        if UserDefaults.standard.dictionary(forKey: "unitsUnsent") as? [String: String] == unsent {
            UserDefaults.standard.removeObject(forKey: "unitsUnsent")
        }
    }

    /// The navigation walk only (Walk.start): show the app as `rider`'s
    /// without asking dwp-api. Its log lives in Walk.storage, thrown away.
    func pretendLinked(_ rider: String) {
        guard Walk.on else { return }
        log.account = Account(name: rider, status: "linked")
        save()
    }

    func mine(spot: Spot, now: Date) -> [MyRun] { log.mine(spot: spot, day: RunClock.day(now)) }

    /// Ask to be known as `name`, saying how I heard about downwind.pro (a
    /// room admin links it to that rider).
    func claim(_ name: String, via heard: String? = nil) {
        log.claimName(name, via: heard)
        save()
        kick()
    }

    /// The paired watch's id (Pairing): vouch for it with the next send, so
    /// it follows this phone's link.
    func vouch(_ device: String) {
        guard device != deviceId, device != log.vouch, !vouched.contains(device) else { return }
        log.vouch = device
        save()
        kick()
    }

    /// Watches already vouched for, so a repeat context doesn't resend.
    private var vouched: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "vouched") ?? [])
    }

    /// This device's id as the bot's !people shows it.
    var deviceId: String? { Identity.load()?.device }

    /// Going at `at` today. Moving to another hour moves the run, so the
    /// old one gets a not-going.
    func going(_ spot: Spot, at: String, from old: MyRun?, now: Date = Date()) {
        let run = RunClock.run(day: RunClock.day(now), spot: spot, at: at)
        if let old, old.run != run, old.at != nil { record(.notGoing, run: old.run, now: now) }
        record(.going, run: run, at: at, now: now)
    }

    /// A recording ended (#71): a run long enough at a spot is the run to
    /// rate, the one I said I'd go to. Returns it for the end screen's
    /// rating, or nil when there's nothing to rate. The went itself is the
    /// server's, from the live session; it comes back in mine.
    @discardableResult
    func recorded(spot: Spot?, start: Date, end: Date) -> String? {
        guard let spot, end.timeIntervalSince(start) >= Self.wentAfter else { return nil }
        return log.run(spot: spot, start: start)
    }

    /// As the server's WENT_AFTER (live/run_events.py).
    static let wentAfter: TimeInterval = 10 * 60

    func record(_ cmd: RunCmd, run: String, at: String? = nil, score: Int? = nil, now: Date = Date()) {
        guard var id = Identity.load() else { return }
        id.seq += 1
        guard id.save() else { return }
        log.record(cmd, run: run, at: at, score: score, seq: id.seq, now: now)
        save()
        kick()
    }

    /// Send what's waiting without anyone waiting on it.
    func kick() {
        Task { await flush() }
    }

    private var retry: Task<Void, Never>?

    /// A failed send tries again in a minute (while the app runs) until the
    /// outbox is empty; app returns and background refreshes also send.
    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.retry = nil
            await self?.flush()
        }
    }

    /// Only something to deliver is worth a retry; a check for what my other
    /// devices said waits for the next flush.
    private func retryIfWaiting() {
        if !log.pending.isEmpty || log.wantsWord { retryLater() }
    }

    /// Send what's waiting, a batch at a time. Failures keep it for later.
    func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        await sendUnits() // a units change that didn't get there before
        log.prune(now: Date())
        save()
        var asked = false // one send per flush even with nothing to say: the name, and mine (#75)
        while !log.pending.isEmpty || !asked, var id = Identity.load() {
            asked = true
            let batch = log.batch
            // what this app is travels with a claim, and not without one
            let asking = log.claim != nil
            guard let body = try? JSONEncoder().encode(RunBatch(key: id.publicKey, events: batch, claim: log.claim,
                                                                devices: log.devices, via: log.via,
                                                                model: asking ? DeviceAbout.model : nil,
                                                                os: asking ? DeviceAbout.os : nil,
                                                                ver: asking ? DeviceAbout.ver : nil)),
                  let sig = try? id.key.signature(for: body) else { return }
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = body
            req.timeoutInterval = FeedClient.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
            req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
            guard let got = try? await URLSession.shared.data(for: req),
                  let status = (got.1 as? HTTPURLResponse)?.statusCode else { return retryIfWaiting() }
            let data = got.0
            switch status {
            case 200:
                guard let ack = try? JSONDecoder().decode(Ack.self, from: data) else { return }
                let wasLinked = log.account?.status == "linked"
                log.heard(ack.state.account)
                if let admin = ack.state.admin { heardAdmin(admin) }
                if let units = ack.state.units { heardUnits(units) }
                if !wasLinked, log.account?.status == "linked" {
                    NotificationCenter.default.post(name: Self.linked, object: nil)
                }
                if let sent = log.vouch {
                    UserDefaults.standard.set(Array(vouched.union([sent])), forKey: "vouched")
                    log.vouched(sent)
                }
                let issued = log.acked(ack.acked, issued: id.seq)
                if issued != id.seq {
                    id.seq = issued
                    _ = id.save()
                }
                log.synced(ack.state.mine)
            case 400, 413:
                log.refused(batch) // wrong in itself: resending won't help
            default:
                return retryIfWaiting() // 429, 5xx, nginx down: later
            }
            save()
        }
    }

    private func save() {
        try? JSONEncoder().encode(log).write(to: file, options: .atomic)
    }

    /// Whether dwp-api says this device is an admin, from any reply's state.
    func heardAdmin(_ admin: Bool) {
        guard admin != isAdmin else { return }
        isAdmin = admin
        UserDefaults.standard.set(admin, forKey: "isAdmin")
    }

    private struct Ack: Decodable {
        var acked: Int
        var state: Mine

        struct Mine: Decodable {
            var account: Account?
            var mine: [RunState]?
            var admin: Bool?
            var units: [String: String]?
        }
    }
}

/// What this app says about itself with a claim, so a room admin can see who
/// is turning up and on what. dwp-api keeps it with the name asked for.
enum DeviceAbout {
    /// The hardware as Apple's own tools name it ("iPhone18,1", "Watch7,1").
    /// There's no public API for the name on the back of the device.
    static var model: String? {
        var sys = utsname()
        guard uname(&sys) == 0 else { return nil }
        let letters = withUnsafeBytes(of: &sys.machine) { Array($0) }
        let end = letters.firstIndex(of: 0) ?? letters.count
        guard end > 0 else { return nil }
        return String(bytes: letters[..<end], encoding: .utf8)
    }

    /// "watchOS 11.2" or "iOS 18.1".
    static var os: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(watchOS)
        let kind = "watchOS"
        #elseif os(iOS)
        let kind = "iOS"
        #elseif os(macOS)
        let kind = "macOS"
        #else
        let kind = "Darwin"
        #endif
        return "\(kind) \(v.majorVersion).\(v.minorVersion)"
    }

    /// The User-Agent on every dwp-api call: "DownwindPro-phone/1.0.57 (iOS 18.1; iPhone18,1)",
    /// so the bot's !people shows which build each device runs now. iOS's own
    /// default carries only the build number.
    static let agent: String = {
        #if os(watchOS)
        let app = "watch"
        #else
        let app = "phone"
        #endif
        return "DownwindPro-\(app)/\(ver) (\(os); \(model ?? "?"))"
    }()

    /// The app's version, as the store shows it, with its build number.
    static var ver: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short).\(build)"
    }
}

/// The device's signing key and seq counter, one Keychain item.
struct Identity {
    var key: Curve25519.Signing.PrivateKey
    var seq: Int

    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    /// dwp-api's name for this key: sha256 of it, hex, first 32.
    var device: String {
        String(SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined().prefix(32))
    }

    private struct Stored: Codable {
        var key: Data
        var seq: Int
    }

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "pro.downwind.runs",
        kSecAttrAccount as String: "identity",
    ]

    /// The saved identity, or a new one (saved) on first use.
    static func load() -> Identity? {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecSuccess,
           let data = out as? Data,
           let s = try? JSONDecoder().decode(Stored.self, from: data),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: s.key) {
            return Identity(key: key, seq: s.seq)
        }
        // Only a key that isn't there gets made. Any other failure (the
        // keychain not readable yet, say in a background launch) must not
        // replace this device's key with a new one: try again later.
        guard status == errSecItemNotFound else { return nil }
        let id = Identity(key: Curve25519.Signing.PrivateKey(), seq: 0)
        return id.save() ? id : nil
    }

    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(Stored(key: key.rawRepresentation, seq: seq)) else { return false }
        let update = SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = Self.query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
