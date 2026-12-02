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
    static let api = URL(string: "https://api.downwind.pro/v1/uploads")!
    static let refreshTask = "pro.downwind.app.uploads"
    /// A long run's GPX on a slow connection; nothing waits on it.
    static let sendTimeout: TimeInterval = 60

    @Published private(set) var log: UploadLog
    /// An upload a notification was tapped for: the app shows it.
    @Published var opened: String?

    private let file: URL
    private let dir: URL
    private var working = false
    private var later: Task<Void, Never>?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = base.appendingPathComponent("uploads.json")
        log = (try? JSONDecoder().decode(UploadLog.self, from: Data(contentsOf: file))) ?? UploadLog()
    }

    func gpx(_ id: String) -> Data? { try? Data(contentsOf: path(id)) }

    private func path(_ id: String) -> URL { dir.appendingPathComponent("\(id).gpx") }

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

    func kick() {
        Task { await step() }
    }

    /// One pass: send what's unsent, ask about what's waiting, say what's
    /// finished. Whatever's left goes again later.
    func step() async {
        guard !working else { return }
        working = true
        defer { working = false }
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "uploads") {
            UIApplication.shared.endBackgroundTask(bg)
        }
        defer { UIApplication.shared.endBackgroundTask(bg) }

        var failed = false
        for u in log.unsent {
            if !(await send(u)) { failed = true }
        }
        if !log.waiting.isEmpty, !(await ask()) {
            failed = true
        }
        tell()
        for id in log.prune() {
            try? FileManager.default.removeItem(at: path(id))
        }
        save()
        if !log.unsent.isEmpty || !log.waiting.isEmpty {
            again(after: failed ? 60 : 15)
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
        guard !log.unsent.isEmpty || !log.waiting.isEmpty else { return }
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
                        gpx: data.base64EncodedString())
        guard let (status, reply) = await post(Self.api, body, id, timeout: Self.sendTimeout) else { return false }
        switch status {
        case 200:
            if let s = try? JSONDecoder().decode(UploadStatus.self, from: reply) { log.heard(s) }
            if log[u.id]?.state == .done { try? FileManager.default.removeItem(at: path(u.id)) }
            return true
        case 400, 413:
            let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "The server refused it."
            log.refused(u.id, why: why.prefix(1).uppercased() + String(why.dropFirst()) + ".")
            return true
        default:
            return false
        }
    }

    private struct StatusAsk: Encodable {
        var key: String
        var ids: [String]
    }

    private struct StatusReply: Decodable {
        var uploads: [UploadStatus]
    }

    private func ask() async -> Bool {
        guard let id = Identity.load() else { return false }
        let body = StatusAsk(key: id.publicKey, ids: log.waiting.map(\.id))
        guard let (status, reply) = await post(Self.api.appendingPathComponent("status"), body, id,
                                                 timeout: FeedClient.timeout),
              status == 200,
              let got = try? JSONDecoder().decode(StatusReply.self, from: reply) else { return false }
        for s in got.uploads {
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
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return nil }
        return (status, data)
    }

    /// A notification for each upload that's finished.
    private func tell() {
        for u in log.untold {
            let content = UNMutableNotificationContent()
            content.title = u.state == .done ? "Run imported" : "Upload failed"
            content.body = u.state == .done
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

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["upload"] as? String else { return }
        await MainActor.run { Uploads.shared.opened = id }
    }
}

/// The rider's foils and boards, from their runs.csv on the site, kept on
/// the phone so the upload screen has them at once.
@MainActor
final class GearStore: ObservableObject {
    static let shared = GearStore()
    static let base = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/runs/")!

    @Published private(set) var gear: Gear?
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
        }
    }
}
