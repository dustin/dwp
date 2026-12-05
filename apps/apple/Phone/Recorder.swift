import CoreLocation
import DwpFeed
import Foundation
import UIKit

/// Records a run on the phone, for riders without a watch or recording on
/// both. The same journal as the watch (DwpFeed/Recording.swift): every GPS
/// fix is appended as it arrives, so nothing is lost if the app dies.
///
/// Location comes from CLLocationUpdate.liveUpdates under a
/// CLBackgroundActivitySession, which keeps it going with the screen locked
/// or the phone in a bag; if iOS ends the app mid-run, it relaunches it in
/// the background and `resume()` (at launch) carries on with the same
/// journal. A run whose app stayed dead is saved from its journal as it
/// stands (finishOrphans). No heart rate: that's the watch's.
///
/// Named like the watch's Recorder so the shared code (LiveSender,
/// WhosOut) reads `Recorder.shared.record` and `.lastFix` on both.
@MainActor
final class Recorder: NSObject, ObservableObject {
    static let shared = Recorder()

    enum Phase: Equatable {
        case idle, running, saving
        /// Saved; the upload's id.
        case done(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stats = RunStats(started: 0)
    @Published private(set) var lastFix: Fix?
    /// Something the rider should know (no location permission).
    @Published private(set) var problem: String?
    /// Where the phone is before Start, for the spot.
    @Published private(set) var here: CLLocation?
    private(set) var record: RunRecord?

    /// Stops a run left running after this long without moving.
    static let idleStop: TimeInterval = 30 * 60

    private let location = CLLocationManager()
    private var background: CLBackgroundActivitySession?
    private var updates: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var journal: Journal?

    static var journals: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("journals", isDirectory: true)
    }

    static func journal(_ session: String) -> URL { journals.appendingPathComponent("\(session).jsonl") }

    /// The run being recorded, if any: survives the app dying.
    private static let currentKey = "recording"
    private var current: String? {
        get { UserDefaults.standard.string(forKey: Self.currentKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.currentKey) }
    }

    /// The watch recorded during this run (Pairing): the upload waits for
    /// the watch's copy.
    private static let sawWatchKey = "recording-saw-watch"
    private var sawWatch: Bool {
        get { UserDefaults.standard.bool(forKey: Self.sawWatchKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sawWatchKey) }
    }

    static var appVersion: String {
        "phone/" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?")
            + "." + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?")
    }

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
    }

    var live: Bool { record?.header.live ?? false }

    /// The spot the phone is at, if it's near one.
    var nearSpot: Spot? { here.flatMap { Spot.near(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) } }

    /// The start screen: ask for location once, and find the spot.
    func locate() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        if phase != .running { location.requestLocation() }
    }

    // MARK: - Start

    func start(spot: Spot?, foil: String?, board: String?, live: Bool, destination: Destination? = nil) {
        guard phase == .idle || isDone else { return }
        // Riding now, not escorting (#68): one live position per phone.
        if EscortSender.shared.on { Task { await EscortSender.shared.stop() } }
        var header = RunHeader(started: Date().timeIntervalSince1970, spot: spot ?? nearSpot, foil: foil,
                               board: board, live: live, app: Self.appVersion)
        header.destination = destination
        do {
            try FileManager.default.createDirectory(at: Self.journals, withIntermediateDirectories: true)
            journal = try Journal.create(at: Self.journal(header.session), header: header)
        } catch {
            problem = "Can't write the run to storage."
            return
        }
        current = header.session
        sawWatch = Pairing.watchRecordingNow
        record = RunRecord(header: header)
        stats = RunStats(started: header.started)
        lastFix = nil
        problem = nil
        phase = .running
        run()
    }

    private var isDone: Bool { if case .done = phase { return true } else { return false } }

    /// At launch: a run the app was ended in the middle of carries on (iOS
    /// relaunched it for its location), or, left for longer than a run
    /// sits still, is saved as it stands. Any journal that ended but never
    /// became an upload becomes one.
    func resume() {
        guard phase == .idle else { return }
        if let id = current, let data = try? Data(contentsOf: Self.journal(id)), let rec = RunRecord.read(data),
           rec.ended == nil, Date().timeIntervalSince1970 - rec.lastTime < Self.idleStop,
           let j = try? Journal.reopen(at: Self.journal(id)) {
            journal = j
            record = rec
            var st = RunStats(started: rec.header.started)
            for f in rec.fixes { st.add(f) }
            stats = st
            lastFix = rec.fixes.last
            phase = .running
            run()
            return
        }
        finishOrphans()
    }

    /// Journals are deleted once their run is saved as an upload, so any
    /// left here are runs still to save.
    private func finishOrphans() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.journals, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "jsonl" {
            let id = url.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: url), var rec = RunRecord.read(data) else {
                continue
            }
            if rec.ended == nil { rec.ended = rec.lastTime }
            if Uploads.shared.acceptRecorded(rec.trimmed(), sawWatch: id == current && sawWatch) {
                try? FileManager.default.removeItem(at: url)
            }
            if id == current { current = nil }
        }
    }

    /// GPS on, in the background too, plus the 30 s check.
    private func run() {
        if location.authorizationStatus == .denied || location.authorizationStatus == .restricted {
            problem = "Location is off for Downwind Pro: Settings → Privacy → Location Services."
        }
        background = CLBackgroundActivitySession()
        updates?.cancel()
        updates = Task { [weak self] in
            do {
                for try await u in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    if let l = u.location { self.take(l) }
                }
            } catch {
                self?.problem = "GPS stopped: \(error.localizedDescription)"
            }
        }
        tick()
        LiveSender.shared.begin()
    }

    /// The watch says it's recording (Pairing).
    func watchRecords() {
        if phase == .running { sawWatch = true }
    }

    /// Where they mean to finish (#62): kept in the journal, sent to followers at once.
    /// `remember`: the rider picked it, so the next run from this beach starts with it.
    func setDestination(_ d: Destination?, remember: Bool = true) {
        guard record != nil, record?.header.destination != d else { return }
        if remember, let s = DestinationMemory.start(record?.fixes.first) { DestinationMemory.set(d, for: s) }
        record?.header.destination = d
        try? journal?.destination(d)
        objectWillChange.send()
        LiveSender.shared.nudge()
    }

    /// The latest position: the run's last fix, else the last one seen.
    var position: (lat: Double, lon: Double)? {
        if let f = lastFix { return (f.lat, f.lon) }
        return here.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    func setLive(_ on: Bool) {
        record?.header.live = on
        objectWillChange.send()
    }

    // MARK: - While running

    private func take(_ loc: CLLocation) {
        guard loc.horizontalAccuracy >= 0 else { return }
        guard phase == .running else {
            here = loc
            return
        }
        let f = Fix(t: loc.timestamp.timeIntervalSince1970, lat: loc.coordinate.latitude,
                    lon: loc.coordinate.longitude, acc: loc.horizontalAccuracy,
                    spd: loc.speed >= 0 ? loc.speed : nil, crs: loc.course >= 0 ? loc.course : nil,
                    alt: loc.verticalAccuracy >= 0 ? loc.altitude : nil)
        guard f.valid else { return }
        if let last = lastFix, f.t <= last.t { return }  // replayed or out of order
        if problem?.hasPrefix("GPS ") == true { problem = nil }
        do { try journal?.append(f) } catch { problem = "Can't save points: \(error.localizedDescription). Still recording." }
        record?.fixes.append(f)
        stats.add(f)
        lastFix = f
        if record?.fixes.count == 1, record?.header.destination == nil,
           let s = DestinationMemory.start(f), let d = DestinationMemory.get(s) {
            setDestination(d, remember: false)  // the one last picked on runs from here
        }
        if record?.header.spot == nil, let s = Spot.near(lat: f.lat, lon: f.lon) {
            record?.header.spot = s
            try? journal?.spot(s)
        }
    }

    /// Every 30 s: flush the journal, stop a run left running.
    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.phase == .running else { return }
                self.journal?.sync(force: true)
                let moved = self.stats.lastMoved ?? self.stats.started
                if Date().timeIntervalSince1970 - moved > Self.idleStop {
                    await self.stop(auto: true)
                    return
                }
            }
        }
    }

    // MARK: - Stop

    /// Stop and save. `auto`: left running without moving; the run ends at
    /// the last movement.
    func stop(auto: Bool = false) async {
        guard phase == .running, var rec = record else { return }
        phase = .saving
        ticker?.cancel()
        updates?.cancel()
        updates = nil
        let now = Date().timeIntervalSince1970
        let end = auto ? min(now, (stats.lastMoved ?? stats.started) + 30) : now
        rec.ended = end
        try? journal?.end(at: end)
        journal?.close()
        journal = nil
        current = nil
        record = rec
        let id = rec.header.session
        // Saved as the upload's GPX (and iCloud Drive): the journal can go.
        // If that failed, the journal stays and the next launch tries again.
        if Uploads.shared.acceptRecorded(rec.trimmed(), sawWatch: sawWatch) {
            try? FileManager.default.removeItem(at: Self.journal(id))
        }
        phase = .done(id)
        await LiveSender.shared.finish()  // `ended` while the background session still keeps the app going
        background?.invalidate()
        background = nil
    }

    /// Back to the start screen after the summary.
    func dismiss() {
        if isDone { phase = .idle }
    }
}

extension Recorder: CLLocationManagerDelegate {
    // The manager is only for permission and the start screen's one fix;
    // the run's fixes come from liveUpdates.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { if let l = locations.last { take(l) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let s = manager.authorizationStatus
            if s == .denied || s == .restricted {
                problem = "Location is off for Downwind Pro: Settings → Privacy → Location Services."
            } else if s == .authorizedWhenInUse || s == .authorizedAlways {
                if problem?.contains("ocation") == true { problem = nil }
                if phase != .running { manager.requestLocation() }
            }
        }
    }
}

enum RecordedRuns {
    /// Like the watch's (RunUploads.trial): off since 2026-12-02 (Dustin),
    /// so recorded runs import like any other upload. true keeps them on the
    /// server for comparison only.
    static let trial = false
}
