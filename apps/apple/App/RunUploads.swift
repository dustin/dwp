import DwpFeed
import Foundation
import WatchConnectivity
import WatchKit

/// Recorded runs on their way to downwind.pro (DwpFeed/Uploads.swift has the
/// states). At Stop the run's GPX is saved on the watch and then goes two
/// ways, with the same id:
///
/// - straight to POST /v1/uploads from the watch (Wi-Fi, cellular or the
///   phone's connection), in a background URL session so it carries on
///   with the app off screen;
/// - to the phone over WatchConnectivity (queued until they're in range),
///   which keeps it in its uploads list, writes the iCloud Drive copy and
///   sends it too if the server doesn't have it yet.
///
/// dwp-api takes the same id from any device of the rider as one upload.
/// The journal and the GPX stay on the watch until the server has the run,
/// plus 7 days.
@MainActor
final class RunUploads: NSObject, ObservableObject {
    static let shared = RunUploads()
    static let api = URL(string: "https://api.downwind.pro/v1/uploads")!
    static let sessionId = "pro.downwind.app.watch.uploads"
    /// Off since 2026-12-02 (Dustin): recorded runs import like any other
    /// upload (and replace a run already there). true keeps them on the
    /// server for comparison only, never imported.
    static let trial = false
    static let keepDays = 7.0

    @Published private(set) var log: UploadLog
    private let file: URL
    private let dir: URL
    /// Bodies for the background session: one signed file per upload.
    private let bodies: URL
    private var replies: [Int: Data] = [:]
    private var asking = false
    /// The server said this watch isn't linked: leave sending to the phone.
    @Published private(set) var notLinkedUntil: Date?
    /// Handed to the phone (it has its own copy).
    func atPhone(_ id: String) -> Bool { handed.contains(id) }
    /// The system's call to say background URL events are handled.
    var backgroundDone: (() -> Void)?

    private lazy var bg: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("runs", isDirectory: true)
        bodies = base.appendingPathComponent("run-bodies", isDirectory: true)
        for d in [dir, bodies] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        file = base.appendingPathComponent("run-uploads.json")
        log = (try? JSONDecoder().decode(UploadLog.self, from: Data(contentsOf: file))) ?? UploadLog()
        super.init()
        NotificationCenter.default.addObserver(forName: Runs.linked, object: nil, queue: .main) { _ in
            Task { @MainActor in RunUploads.shared.linked() }
        }
    }

    /// The name was just linked: what waited on it goes now.
    func linked() {
        notLinkedUntil = nil
        log.linked()
        save()
        kick()
    }

    func gpxURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).gpx") }

    /// Pruned from the log long ago: its journal is only waiting to go.
    func forgotten(_ id: String) -> Bool { forgottenIds.contains(id) }

    private var forgottenIds: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "run-uploads-forgotten") ?? [])
    }

    /// Save the finished run as an upload; returns its id (the session's).
    func accept(_ rec: RunRecord) -> String {
        let id = rec.header.session
        let data = rec.gpx()
        try? data.write(to: gpxURL(id), options: .atomic)
        let u = Upload(watchRun: id, fileName: rec.fileName, foil: rec.header.foil ?? GearName.unspecified,
                       board: rec.header.board, summary: GPXSummary.read(data),
                       source: rec.header.app, trial: Self.trial,
                       created: Date(timeIntervalSince1970: rec.header.started))
        log.accept(u)
        save()
        kick()
        return id
    }

    /// Send what's unsent, hand runs to the phone, ask about what's waiting.
    func kick() {
        Task { await step() }
    }

    func step() async {
        for u in log.uploads { handToPhone(u) }
        let running = await bg.allTasks.compactMap(\.taskDescription)
        if (notLinkedUntil ?? .distantPast) < Date() {
            for u in log.unsent where !running.contains(u.id) { send(u) }
        }
        if !log.waiting.isEmpty || !log.unsent.isEmpty || !log.trials.isEmpty { await ask() }
        prune()
        save()
    }

    // MARK: - Straight from the watch

    private struct Body: Encodable {
        var key: String
        var id: String
        var name: String
        var foil: String
        var board: String?
        var gpx: String
        var source: String?
        var trial: Bool?
    }

    private func send(_ u: Upload) {
        guard let id = Identity.load(), let gpx = try? Data(contentsOf: gpxURL(u.id)) else { return }
        let body = Body(key: id.publicKey, id: u.id, name: u.fileName, foil: u.foil, board: u.board,
                        gpx: gpx.base64EncodedString(), source: u.source, trial: u.trial)
        guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else { return }
        let bodyFile = bodies.appendingPathComponent("\(u.id).json")
        guard (try? data.write(to: bodyFile, options: .atomic)) != nil else { return }
        var req = URLRequest(url: Self.api)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        let task = bg.uploadTask(with: req, fromFile: bodyFile)
        task.taskDescription = u.id
        task.resume()
    }

    private func finished(_ uid: String, status: Int?, reply: Data) {
        try? FileManager.default.removeItem(at: bodies.appendingPathComponent("\(uid).json"))
        switch status {
        case 200:
            if let s = try? JSONDecoder().decode(UploadStatus.self, from: reply) { log.heard(s) }
        case 400, 413:
            struct Problem: Decodable { var error: String }
            let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? ""
            if why.contains("linked") {
                // This watch isn't linked yet (the phone vouches for it with
                // its next send); the phone's copy goes meanwhile.
                notLinkedUntil = Date().addingTimeInterval(3600)
            } else if status == 413 || why.isEmpty {
                retryLater() // too big for the front door today: the phone's copy may get there
            } else {
                log.refused(uid, why: why.prefix(1).uppercased() + String(why.dropFirst()) + ".")
            }
        default:
            retryLater()
        }
        save()
    }

    private var later: Task<Void, Never>?

    private func retryLater() {
        guard later == nil else { return }
        later = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            self?.later = nil
            await self?.step()
        }
    }

    // MARK: - Asking how it went

    private struct StatusAsk: Encodable {
        var key: String
        var ids: [String]
    }

    private struct StatusReply: Decodable {
        var uploads: [UploadStatus]
    }

    /// The server's word on everything not settled (it may have the run
    /// already, from the phone).
    private func ask() async {
        guard !asking, let id = Identity.load() else { return }
        asking = true
        defer { asking = false }
        let ids = (log.unsent + log.waiting + log.trials).map(\.id)
        guard !ids.isEmpty, let body = try? JSONEncoder().encode(StatusAsk(key: id.publicKey, ids: ids)),
              let sig = try? id.key.signature(for: body) else { return }
        var req = URLRequest(url: Self.api.appendingPathComponent("status"))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let got = try? JSONDecoder().decode(StatusReply.self, from: data) else { return }
        for s in got.uploads { log.heard(s) }
        if !log.waiting.isEmpty { retryLater() }
    }

    // MARK: - To the phone

    private var handed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "runs-handed") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "runs-handed") }
    }

    private func handToPhone(_ u: Upload) {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, !handed.contains(u.id),
              !s.outstandingFileTransfers.contains(where: { ($0.file.metadata?["upload"] as? String) == u.id }),
              FileManager.default.fileExists(atPath: gpxURL(u.id).path) else { return }
        var meta: [String: Any] = ["upload": u.id, "name": u.fileName, "foil": u.foil,
                                   "created": u.created.timeIntervalSince1970]
        if let b = u.board { meta["board"] = b }
        if let s = u.source { meta["source"] = s }
        if let t = u.trial { meta["trial"] = t }
        s.transferFile(gpxURL(u.id), metadata: meta)
    }

    /// WatchConnectivity's word on a transfer (Pairing passes it on).
    func transferred(_ id: String, ok: Bool) {
        if ok { handed.insert(id) } else { retryLater() }
    }

    // MARK: - Keeping

    /// Settled runs keep their files 7 days, then go; the log keeps the
    /// last 10. A run the server never got is never deleted.
    private func prune() {
        let cutoff = Date().addingTimeInterval(-Self.keepDays * 86_400)
        for u in log.uploads where u.state.settled && u.state != .failed && (u.finished ?? .distantFuture) < cutoff
            && handed.contains(u.id) {
            try? FileManager.default.removeItem(at: gpxURL(u.id))
            try? FileManager.default.removeItem(at: Recorder.journal(u.id))
        }
        let dropped = log.prune()
        for id in dropped where handed.contains(id) {
            try? FileManager.default.removeItem(at: gpxURL(id))
            try? FileManager.default.removeItem(at: Recorder.journal(id))
        }
        if !dropped.isEmpty {
            UserDefaults.standard.set(Array(forgottenIds.union(dropped)), forKey: "run-uploads-forgotten")
        }
    }

    private func save() {
        try? JSONEncoder().encode(log).write(to: file, options: .atomic)
    }
}

extension RunUploads: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated { replies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            let reply = replies.removeValue(forKey: task.taskIdentifier) ?? Data()
            guard let uid = task.taskDescription else { return }
            let status = error == nil ? (task.response as? HTTPURLResponse)?.statusCode : nil
            finished(uid, status: status, reply: reply)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundDone?()
            backgroundDone = nil
        }
    }
}
