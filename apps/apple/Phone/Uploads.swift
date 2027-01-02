import BackgroundTasks
import CryptoKit
import DwpFeed
import Foundation
import UIKit
import UserNotifications

/// GPX files shared to the app (DwpFeed/Uploads.swift has the states). An
/// upload is accepted the moment it's saved on the phone; sending it and
/// hearing how the import went happen afterwards, on their own, and a
/// notification says when it's done. Nothing on screen waits on the network.
@MainActor
final class Uploads: ObservableObject {
    static let shared = Uploads()
    static let api = AppAPI.app("uploads")
    static let refreshTask = "pro.downwind.app.uploads"
    /// A long run's GPX on a slow connection; nothing waits on it.
    static let sendTimeout: TimeInterval = 60

    @Published private(set) var log: UploadLog
    /// An upload a notification was tapped for: the app shows it.
    @Published var opened: String?
    /// The server said this phone isn't linked to a rider yet: runs wait
    /// (never fail) and go again after this, or as soon as the name is linked.
    @Published private(set) var notLinkedUntil: Date?
    var waitingForName: Bool { (notLinkedUntil ?? .distantPast) > Date() }

    private let file: URL
    private let dir: URL
    private var working = false
    private var later: Task<Void, Never>?

    init() {
        // The navigation walk keeps its uploads apart and throws them away,
        // so a later normal launch never sends them.
        let base = Walk.on ? Walk.storage : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = base.appendingPathComponent("uploads.json")
        var l = (try? JSONDecoder().decode(UploadLog.self, from: Data(contentsOf: file))) ?? UploadLog()
        // A new version sends again what the server never took (dwp #84).
        let d = dir
        l.revive(version: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") {
            FileManager.default.fileExists(atPath: d.appendingPathComponent("\($0).gpx").path)
        }
        log = l
        NotificationCenter.default.addObserver(forName: Runs.linked, object: nil, queue: .main) { _ in
            Task { @MainActor in Uploads.shared.linked() }
        }
        save()
    }

    /// "Try again" on a failed upload: the server tries the same one again
    /// (dwp #84), sent in the background.
    func retry(_ id: String) {
        log.askRetry(id)
        save()
        kick()
    }

    /// The name was just linked: what waited on it goes now.
    func linked() {
        notLinkedUntil = nil
        log.linked()
        save()
        kick()
    }

    func gpx(_ id: String) -> Data? { try? Data(contentsOf: path(id)) }

    private func path(_ id: String) -> URL { dir.appendingPathComponent("\(id).gpx") }

    /// The navigation walk only (Walk.start): one upload in the list, so a
    /// row can be opened. Never sent (dwp-api is refused, and the list lives
    /// in Walk.storage) and asks for no notification permission.
    func seedForWalk(_ data: Data) {
        guard Walk.on, log.uploads.isEmpty else { return }
        let u = Upload(fileName: "walk.gpx", foil: "unspecified", board: nil, summary: GPXSummary.read(data))
        guard (try? data.write(to: path(u.id), options: .atomic)) != nil else { return }
        log.accept(u)
        save()
    }

    /// Save the file and the picks; returns the new upload's id.
    func accept(_ data: Data, fileName: String, foil: String, board: String?) -> String? {
        let u = Upload(fileName: fileName, foil: foil, board: board, summary: GPXSummary.read(data))
        guard (try? data.write(to: path(u.id), options: .atomic)) != nil else { return nil }
        log.accept(u)
        save()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        kick()
        return u.id
    }

    /// A run recorded on the watch (Pairing): into the list, same id, and
    /// a copy in iCloud Drive. The watch sends it too; whichever gets there
    /// first, the server keeps one.
    func acceptWatchRun(_ run: WatchRun, gpx data: Data) {
        ICloudRuns.save(data, name: run.name)
        guard log[run.id] == nil else { return }
        let u = Upload(watchRun: run.id, fileName: run.name, foil: run.foil, board: run.board,
                       summary: GPXSummary.read(data), source: run.source, trial: false, created: run.created)
        guard (try? data.write(to: path(u.id), options: .atomic)) != nil else { return }
        log.accept(u)
        // the phone's own copy of this run goes too: the server merges them (dwp #149)
        save()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        kick()
    }

    /// A run recorded on the phone (Recorder): into the list and iCloud
    /// Drive, and sent. If the watch recorded the same run, its copy goes
    /// too and the server makes one run of both (dwp #149): the rider's
    /// preferred device's positions, the watch's heart rate, and each
    /// filling the other's gaps. false: it couldn't be saved (the journal
    /// stays for the next try).
    func acceptRecorded(_ rec: RunRecord) -> Bool {
        let id = rec.header.session
        guard log[id] == nil else { return true }
        let data = rec.gpx()
        ICloudRuns.save(data, name: rec.fileName.replacingOccurrences(of: ".gpx", with: " phone.gpx"))
        let u = Upload(watchRun: id, fileName: rec.fileName, foil: rec.header.foil ?? GearName.unspecified,
                       board: rec.header.board, summary: GPXSummary.read(data), source: rec.header.app,
                       trial: false, created: Date(timeIntervalSince1970: rec.header.started))
        guard (try? data.write(to: path(id), options: .atomic)) != nil else { return false }
        log.accept(u)
        save()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        kick()
        return true
    }

    /// Change a run's foil and board (the You page), whatever state it's in:
    /// saved at once, sent on in the background.
    func setGear(_ id: String, foil: String, board: String?) {
        log.setGear(id, foil: foil, board: board)
        save()
        kick()
    }

    func kick() {
        Task { await step() }
        MotionUploads.shared.kick()  // watch motion captures waiting to go (dwp #265)
    }

    /// One pass: send what's unsent, ask about what's waiting, say what's
    /// finished. Whatever's left goes again later.
    func step() async {
        guard !working else { return }
        working = true
        defer { working = false }
        let bg = BackgroundTime("uploads")
        defer { bg.end() }

        log.release()  // phone runs an older version held for the watch's copy
        var failed = false
        // The watch may have sent its runs already: ask before sending again.
        let fromWatch = log.unsent.filter(\.fromWatch).map(\.id)
        if !fromWatch.isEmpty, !(await ask(fromWatch)) {
            failed = true
        }
        for u in log.unsent where !waitingForName {
            if !(await send(u)) { failed = true }
        }
        for u in log.gearUnsent {
            if !(await sendGear(u)) { failed = true }
        }
        for u in log.retryUnsent {
            if !(await sendRetry(u)) { failed = true }
        }
        // Failures too: the server tries them again itself (dwp #84).
        let asked = Array(Set((log.waiting + log.failedOnServer).map(\.id)))
        if !asked.isEmpty, !(await ask(asked)) {
            failed = true
        }
        tell()
        for id in log.prune() {
            try? FileManager.default.removeItem(at: path(id))
        }
        save()
        if let until = notLinkedUntil, waitingForName, !log.unsent.isEmpty, log.waiting.isEmpty {
            again(after: until.timeIntervalSinceNow + 1)
            scheduleRefresh()
        } else if !log.unsent.isEmpty || !log.waiting.isEmpty || !log.gearUnsent.isEmpty || !log.retryUnsent.isEmpty {
            again(after: failed ? 60 : 15)
            scheduleRefresh()
        } else if !log.held.isEmpty {
            scheduleRefresh()
        }
    }

    private func again(after seconds: Double) {
        guard later == nil else { return }
        later = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.later = nil
            await self?.step()
        }
    }

    /// Ask iOS to wake the app to carry on while it's in the background.
    func scheduleRefresh() {
        guard !log.unsent.isEmpty || !log.waiting.isEmpty || !log.held.isEmpty || !log.gearUnsent.isEmpty
                || !log.retryUnsent.isEmpty else { return }
        let req = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    private struct Body: Encodable {
        var key: String
        var id: String
        var name: String
        var foil: String
        var board: String?
        var gpx: String
        var source: String?
    }

    private struct Problem: Decodable {
        var error: String
    }

    /// false: try again later.
    private func send(_ u: Upload) async -> Bool {
        guard let id = Identity.load() else { return false }
        guard let data = gpx(u.id) else {
            log.refused(u.id, why: "The file is gone from the phone.")
            return true
        }
        let body = Body(key: id.publicKey, id: u.id, name: u.fileName, foil: u.foil, board: u.board,
                        gpx: data.base64EncodedString(), source: u.source)
        guard let (status, reply) = await post(Self.api, body, id, timeout: Self.sendTimeout) else { return false }
        switch status {
        case 200:
            log.sentWith(u.id, foil: u.foil, board: u.board)
            if let r = try? JSONDecoder().decode(Reply.self, from: reply) { log.heard(r.upload) }
            if log[u.id]?.state == .done { try? FileManager.default.removeItem(at: path(u.id)) }
            return true
        case 400, 413:
            let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "The server refused it."
            if why.contains("linked") {
                // Not linked to a rider yet: the run waits for the name.
                notLinkedUntil = Date().addingTimeInterval(3600)
                return true
            }
            log.refused(u.id, why: why.prefix(1).uppercased() + String(why.dropFirst()) + ".")
            return true
        default:
            return false
        }
    }

    private struct RetryBody: Encodable {
        var key: String
        var id: String
        var gpx: String?
    }

    /// "Try again" to the server: the same upload, queued at once, with
    /// this phone's GPX in case the server has none. A server that doesn't
    /// know it never took it, so it's sent again. false: try again later.
    private func sendRetry(_ u: Upload) async -> Bool {
        guard let id = Identity.load() else { return false }
        let body = RetryBody(key: id.publicKey, id: u.id, gpx: gpx(u.id)?.base64EncodedString())
        guard let (status, reply) = await post(Self.api.appendingPathComponent("retry"), body, id,
                                                 timeout: Self.sendTimeout) else { return false }
        switch status {
        case 200:
            guard let r = try? JSONDecoder().decode(Reply.self, from: reply) else { return false }
            log.retrySent(r.upload)
            return true
        case 400:
            log.retryUnknown(u.id)
            return true
        default:
            return false
        }
    }

    private struct GearBody: Encodable {
        var key: String
        var id: String
        var foil: String
        var board: String?
    }

    /// false: try again later.
    private func sendGear(_ u: Upload) async -> Bool {
        guard let id = Identity.load() else { return false }
        let body = GearBody(key: id.publicKey, id: u.id, foil: u.foil, board: u.board)
        guard let (status, reply) = await post(Self.api.appendingPathComponent("gear"), body, id,
                                                 timeout: FeedClient.timeout) else { return false }
        switch status {
        case 200:
            if let r = try? JSONDecoder().decode(Reply.self, from: reply) {
                log.gearSent(r.upload, foil: u.foil, board: u.board)
            }
            return true
        case 400:  // the server doesn't know it (an old upload): keep it here
            let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "The server refused it."
            log.gearSent(UploadStatus(id: u.id, state: u.state, gearPending: false,
                                      gearError: why.prefix(1).uppercased() + String(why.dropFirst()) + "."),
                         foil: u.foil, board: u.board)
            return true
        default:
            return false
        }
    }

    /// POST /app/uploads' and /app/uploads/gear's reply (its `state` is
    /// the device's, unused here).
    private struct Reply: Decodable {
        var upload: UploadStatus
    }

    private struct Mine: Decodable {
        var uploads: [UploadStatus]
    }

    /// The server's word on these, from the uploads in the device's state
    /// (the rider's latest). false: try again later.
    private func ask(_ ids: [String]) async -> Bool {
        guard let got = await AppAPI.state(Mine.self) else { return false }
        for s in got.uploads where ids.contains(s.id) {
            log.heard(s)
            if s.state == .done { try? FileManager.default.removeItem(at: path(s.id)) }
        }
        return true
    }

    private func post(_ url: URL, _ obj: some Encodable, _ id: Identity,
                      timeout: TimeInterval) async -> (Int, Data)? {
        guard let body = try? JSONEncoder().encode(obj),
              let sig = try? id.key.signature(for: body) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return nil }
        return (status, data)
    }

    /// A notification for each upload that's finished.
    private func tell() {
        for u in log.untold where u.state != .backup {
            let content = UNMutableNotificationContent()
            content.title = u.state == .done ? "Run imported"
                : u.state == .trial ? "Run kept for comparison" : "Upload failed"
            content.body = u.state != .failed
                ? (u.report?.text?.components(separatedBy: "\n").first ?? u.fileName)
                : (u.report?.why ?? u.fileName)
            content.sound = .default
            content.userInfo = ["upload": u.id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: u.id, content: content,
                                                                         trigger: nil))
            log.told(u.id)
        }
    }

    private func save() {
        try? JSONEncoder().encode(log).write(to: file, options: .atomic)
    }
}

/// Shows notifications while the app is open too, and opens the upload a
/// tapped one is about.
final class NotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRelay()

    // The completion-handler forms, called back on the main thread: the
    // async forms' completion ran off it, and tapping a notification
    // crashed ("Call must be made on main thread").
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let kind = notification.request.content.userInfo["kind"] as? String
        let export = kind == "export"
        // a live run started or ended (not a plan): the Live tab's badge
        let live = kind != nil && !["export", "going", "not-going", "moved"].contains(kind!)
            && notification.request.content.userInfo["rider"] != nil
        DispatchQueue.main.async {
            if export { MainActor.assumeIsolated { DataExport.shared.refresh() } }  // the link, on the You page
            if live { Task { @MainActor in await WhosOut.shared.count() } }
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String
        // a live run (LiveAlerts); a plan (going) has no live map, so it just opens the app
        let rider = kind != nil && kind != "going" && kind != "not-going" ? info["rider"] as? String : nil
        let upload = info["upload"] as? String
        let export = info["kind"] as? String == "export"
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if export {
                    DataExport.shared.refresh()
                    DataExport.shared.opened = true  // the link is on the You page
                } else if let rider {
                    LiveAlerts.shared.opened = rider
                } else if let upload {
                    Uploads.shared.opened = upload
                }
            }
            completionHandler()
        }
    }
}

/// The rider's foils and boards, from their runs.csv on the site, kept on
/// the phone so the upload screen has them at once.
/// Time to finish in the background, given back once: when the work is
/// done or when iOS says time's up, whichever comes first.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor
final class GearStore: ObservableObject {
    static let shared = GearStore()
    static let base = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/runs/")!

    @Published private(set) var gear: Gear? {
        didSet {
            DestinationMemory.setHistory(gear?.trips)  // where runs from each beach last went (#62)
            RunHabits.setHistory(gear?.habits)  // what they usually ride from each
        }
    }
    private var rider: String?

    private func cache(_ rider: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("gear-\(rider).json")
    }

    /// The cached gear at once, then a fresh copy in the background.
    func load(rider: String) {
        if rider != self.rider {
            self.rider = rider
            gear = try? JSONDecoder().decode(Gear.self, from: Data(contentsOf: cache(rider)))
        }
        Task {
            let url = Self.base.appendingPathComponent("rider=\(rider)").appendingPathComponent("runs.csv")
            var req = URLRequest(url: url)
            req.timeoutInterval = 10  // ~100 kB; the screen has the cached copy meanwhile
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return }
            let fresh = Gear.from(csv: text)
            guard self.rider == rider, !fresh.foils.isEmpty || !fresh.boards.isEmpty else { return }
            gear = fresh
            try? JSONEncoder().encode(fresh).write(to: cache(rider), options: .atomic)
            Pairing.shared.sendToWatch() // the watch's start screen picks from it
        }
        Task { await loadChoices(rider: rider) }
    }

    /// The start screen's lists (#100): the activities and the rider's gear
    /// of every kind. Until the phone has gear.csv once, the foils and
    /// boards from runs.csv stand in.
    private func loadChoices(rider: String) async {
        let store = RunChoiceStore.shared
        if let text = await Self.fetch(Self.base.appendingPathComponent("activities.csv")) {
            store.setActivities(Activity.from(csv: text))
        }
        let url = Self.base.appendingPathComponent("rider=\(rider)").appendingPathComponent("gear.csv")
        if let text = await Self.fetch(url) {
            let list = GearList.from(csv: text)
            if self.rider == rider, !list.isEmpty { store.setGear(GearEdits.shared.shown(list)) }  // this phone's changes on top (#107)
        } else if self.rider == rider, store.gear.isEmpty, let g = gear {
            // Only with no list yet: a fetch that fails (no signal) mustn't
            // swap a kept gear.csv list for runs.csv's foils and boards,
            // which leaves the pickers without tails, wings and the rest.
            store.setGear(GearList.from(gear: g))
        }
        Pairing.shared.sendToWatch()
    }

    private static func fetch(_ url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10  // the start screen has the kept copy meanwhile
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Each run from the watch is also saved as a GPX in the app's iCloud Drive
/// folder, iCloud Drive/Downwind Pro/Runs/, which shows in Files and Finder.
/// No iCloud (signed out, turned off): skipped, the run still uploads.
enum ICloudRuns {
    static let container = "iCloud.pro.downwind.app"

    static func save(_ data: Data, name: String) {
        DispatchQueue.global(qos: .utility).async {
            guard let root = FileManager.default.url(forUbiquityContainerIdentifier: container) else { return }
            let dir = root.appendingPathComponent("Documents/Runs", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name)
            var err: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &err) { u in
                try? data.write(to: u, options: .atomic)
            }
        }
    }
}
