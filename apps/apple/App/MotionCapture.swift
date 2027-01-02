import CoreMotion
import DwpFeed
import Foundation
import WatchConnectivity

/// Raw motion during a run (dwp #235): a test capture, off unless the
/// phone's "Record watch motion" setting is on. Core Motion's batched
/// device motion (200 Hz, needs the run's workout session) goes to
/// `<session>.motion.csv.gz` beside the run's journal (DwpFeed/MotionLog.swift
/// has the format). At Stop the file goes to the phone, which saves it in
/// iCloud Drive/Downwind Pro/Runs/ next to the run's GPX; the watch deletes
/// it once the phone has it. The phone also sends it to the dwp database
/// when dwp-api takes it (Phone/MotionUploads.swift, dwp #265).
final class MotionCapture: @unchecked Sendable {
    static let shared = MotionCapture()
    static let key = "motion-capture"

    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Rows kept in memory before a gzip member is written: about 15 s.
    private static let flushBytes = 256 * 1024

    private let manager = CMBatchedSensorManager()
    private let lock = NSLock()
    private var task: Task<String, Never>?
    private var session: String?

    /// The same folder as Recorder.journals, which is main-actor isolated (start() isn't).
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("journals", isDirectory: true)

    static func url(_ session: String) -> URL {
        dir.appendingPathComponent("\(session).motion.csv.gz")
    }

    /// Start capturing for the run, once its workout session is running.
    /// Again for the same run does nothing; after a crash it appends to
    /// the run's file.
    func start(_ session: String) {
        guard Self.on else { return }
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        guard CMBatchedSensorManager.isDeviceMotionSupported else {
            Self.say("motion", "batched device motion isn't supported on this watch")
            return
        }
        let file: MotionFile
        do {
            file = try MotionFile(url: Self.url(session))
        } catch {
            Self.say("motion", "can't open the motion file: \(error.localizedDescription)")
            return
        }
        self.session = session
        let manager = manager
        // Core Motion stamps are seconds since boot.
        let offset = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        Self.say("motion", "capture on")
        task = Task.detached(priority: .utility) {
            var rows = ""
            var count = 0
            var failed: String?
            do {
                for try await batch in manager.deviceMotionUpdates() {
                    for m in batch {
                        let a = m.userAcceleration, g = m.gravity, r = m.rotationRate
                        rows += MotionLog.row(t: offset + m.timestamp, [a.x, a.y, a.z, g.x, g.y, g.z, r.x, r.y, r.z])
                    }
                    count += batch.count
                    if rows.utf8.count >= Self.flushBytes {
                        try file.append(rows)
                        rows = ""
                    }
                }
            } catch is CancellationError {
            } catch {
                failed = error.localizedDescription
            }
            do { try file.append(rows) } catch { failed = failed ?? error.localizedDescription }
            file.close()
            let mb = Double(file.bytes) / 1_048_576
            return failed.map { "capture stopped: \($0); \(count) samples" }
                ?? "capture off: \(count) samples, " + String(format: "%.1f MB", mb)
        }
    }

    /// Stop and write what's left; returns once the file is closed, with
    /// what to say in the run's events (nil: it wasn't capturing).
    func stop() async -> String? {
        lock.lock()
        let t = task
        task = nil
        session = nil
        lock.unlock()
        guard let t else { return nil }
        manager.stopDeviceMotionUpdates()
        t.cancel()
        return await t.value
    }

    /// A line in the run's journal events (and the upload's GPX diagnostics).
    private static func say(_ e: String, _ d: String) {
        Task { @MainActor in Recorder.shared.log(e, d) }
    }

    // MARK: - To the phone

    /// Every finished capture on the watch goes to the phone, named after
    /// its run's GPX when it's known. Called at Stop and when the app
    /// starts, so one that didn't go (no phone, app killed) goes later.
    @MainActor
    func handToPhone() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated else { return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)) ?? []
        let busy = { () -> String? in self.lock.lock(); defer { self.lock.unlock() }; return self.session }()
        for f in files where f.lastPathComponent.hasSuffix(".motion.csv.gz") {
            let id = String(f.lastPathComponent.dropLast(".motion.csv.gz".count))
            let recording = Recorder.shared.phase == .running && Recorder.shared.record?.header.session == id
            guard id != busy, !recording,
                  !s.outstandingFileTransfers.contains(where: { ($0.file.metadata?["motion"] as? String) == id })
            else { continue }
            s.transferFile(f, metadata: ["motion": id, "name": Self.name(id)])
        }
    }

    /// "<the run's GPX name> motion.csv.gz", or the session id's.
    @MainActor
    static func name(_ session: String) -> String {
        let gpx = RunUploads.shared.log.uploads.first { $0.id == session }?.fileName ?? "\(session).gpx"
        return gpx.replacingOccurrences(of: ".gpx", with: "") + " motion.csv.gz"
    }

    /// WatchConnectivity's word on a transfer: the phone has it, so it goes.
    @MainActor
    func transferred(_ session: String, ok: Bool) {
        if ok { try? FileManager.default.removeItem(at: Self.url(session)) }
    }
}
