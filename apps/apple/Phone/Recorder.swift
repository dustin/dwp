import AVFoundation
import CoreLocation
import DwpFeed
import Foundation
import UIKit
import UserNotifications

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
    /// Ashore at this beach after being out (#141): the run screen asks
    /// whether to stop. Cleared by Keep going or Stop.
    @Published private(set) var landAsk: String?
    /// The land at the beaches (runs/beach-land.json), the last copy fetched.
    private var beachLand: BeachLand?
    private var landAsker = LandAsk()
    static let landAskNote = "land-ask"
    /// The route the run picked up and where it is on it (#163).
    @Published private(set) var route: RouteNow?
    private var routes: Routes?
    private var routeTracker = RouteTracker()
    /// The destination's route last picked for routeTracker.
    private var pickedRoute: String?
    private let speech = AVSpeechSynthesizer()

    /// Stops a run left running after this long without moving.
    static let idleStop: TimeInterval = 30 * 60

    private let location = CLLocationManager()
    private var background: CLBackgroundActivitySession?
    private var updates: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var journal: Journal?
    /// When the 30 s check last ran: a longer wait means the app was suspended.
    private var lastTick = 0.0
    /// What liveUpdates last said about itself (stationary, unavailable…).
    private var lastFlags: String?
    private var observers: [NSObjectProtocol] = []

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
        fetchBeachLand()
        hearHints()
    }

    /// The beaches' land: the cached copy at once, a fresh one if it's a day old.
    /// Escort hints (#164): said aloud as route cues are (RunScreen.routeSpoken),
    /// and a tap when the watch isn't recording too (it taps).
    private func hearHints() {
        Nearby.shared.hinted = { [weak self] h in
            guard let self else { return }
            if !h.reminder { self.log("hint", "\(h.from): \(h.hint.title)") }
            if !self.sawWatch { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
            // the watch says it when it records (into its headphones, Dustin 2026-12-23)
            if RunScreenStore.shared.screen.routeSpoken, !self.sawWatch { self.say(h.spoken) }
        }
        // An escort's place on the guidance page (#160): as the course's cues; the watch does it when it records.
        Nearby.shared.placed = { [weak self] p in
            guard let self else { return }
            self.log("place", p.spoken)
            guard !self.sawWatch else { return }
            UINotificationFeedbackGenerator().notificationOccurred(p.cue == .inside ? .error : p.cue == .ahead || p.cue == .turn ? .warning : .success)
            if RunScreenStore.shared.screen.routeSpoken { self.say(p.spoken) }
        }
    }

    /// The run's course over ground while moving, for escort places (#160).
    var course: Double? {
        guard let f = lastFix, Date().timeIntervalSince1970 - f.t < 10 else { return nil }
        if let s = f.spd, s < RouteTracker.moving { return nil }
        return f.crs ?? routeTracker.course
    }

    private func fetchBeachLand() {
        if beachLand == nil { beachLand = BeachLand.cached() }
        if routes == nil { routes = Routes.cached() }
        Task { if let l = await BeachLand.load() { self.beachLand = l } }
        Task { if let r = await Routes.load() { self.routes = r } }
    }

    /// Route guidance (#163). The phone says the cues aloud (RunScreen.routeSpoken),
    /// into earbuds or from its speaker, over any music, unless the watch
    /// records too: then the watch taps, shows and says them (into its headphones).
    private func guideRoute(_ f: Fix) {
        let screen = RunScreenStore.shared.screen
        guard screen.guideRoute else { return }
        // Only the route picked with the destination (#160, Dustin 2026-12-23:
        // ask for it explicitly), from the first fix after it's picked.
        let want = record?.header.destination?.route
        var picked: RouteTracker.Cue?
        if want != pickedRoute {
            if want == nil { routeTracker.drop() }
            if let w = want, let r = routes?.routes.first(where: { $0.route == w }) {
                routeTracker.pick(r)
                picked = .picked(r.name)
                pickedRoute = w
            } else if want == nil {
                pickedRoute = nil
            }
        }
        let cue = routeTracker.take(t: f.t, lat: f.lat, lon: f.lon, accuracy: f.acc, speed: f.spd,
                                    course: f.crs, routes: nil) ?? picked
        route = routeTracker.route.map {
            RouteNow(name: $0.name, guidance: routeTracker.guidance, backAt: routeTracker.backAt, course: f.crs ?? routeTracker.course, backIn: routeTracker.backIn)
        }
        guard let cue else { return }
        switch cue {
        case .picked(let n): log("route", "picked up \(n)")
        case .finished(let n): log("route", "finished \(n)")
        case .off(let side): log("route", "off route, \(side.rawValue)")
        default: break
        }
        if !sawWatch {
            let h = UINotificationFeedbackGenerator()
            switch cue {
            case .off: h.notificationOccurred(.error)
            case .warn: h.notificationOccurred(.warning)
            default: h.notificationOccurred(.success)
            }
        }
        // the watch says it when it records (into its headphones, Dustin 2026-12-23)
        if screen.routeSpoken, !sawWatch { say(RouteNow.spoken(cue, routeTracker.guidance)) }
    }

    private func say(_ words: String) {
        // The audio session can block for a while: set it up off the main thread.
        Self.audio.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try? session.setActive(true)
            Task { @MainActor in Recorder.shared.speak(words) }
        }
    }

    private func speak(_ words: String) {
        if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
        speech.speak(AVSpeechUtterance(string: RouteNow.forVoice(words)))
    }

    nonisolated private static let audio = DispatchQueue(label: "pro.downwind.speech")

    /// "Keep going" on the ask: it asks again only after the run is back on the water.
    func keepGoing() {
        landAsk = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.landAskNote])
    }

    /// Ashore at a beach after being out: ask on the run screen and, with the
    /// phone in a pocket or a bag, as a notification. Not when the watch is
    /// recording too: the watch asks.
    private func askIfAshore(_ f: Fix) {
        guard RunScreenStore.shared.screen.askOnLand, !sawWatch, let land = beachLand,
              let beach = landAsker.take(t: f.t, accuracy: f.acc, place: land.place(lat: f.lat, lon: f.lon))
        else { return }
        landAsk = beach
        log("land-ask", beach)
        let c = UNMutableNotificationContent()
        c.title = "Landed at \(beach)?"
        c.body = "Still recording. Open Downwind Pro to stop."
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.landAskNote, content: c, trigger: nil))
    }

    // MARK: - Start

    /// gear: GearPicks.final's, one per kind the activity takes.
    func start(spot: Spot?, choice: ActivityChoice, gear: [String: String], live: Bool,
               destination: Destination? = nil) {
        guard phase == .idle || isDone else { return }
        // Riding now, not escorting (#68): one live position per phone.
        if EscortSender.shared.on { Task { await EscortSender.shared.stop() } }
        var header = RunHeader(started: Date().timeIntervalSince1970, spot: spot ?? nearSpot, foil: nil,
                               board: nil, live: live, app: Self.appVersion)
        header.set(choice, gear: gear)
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
        landAsker = LandAsk()
        landAsk = nil
        routeTracker = RouteTracker()
        pickedRoute = nil
        route = nil
        fetchBeachLand()
        hearHints()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        phase = .running
        log("start", Self.deviceInfo(location))
        run()
    }

    private var isDone: Bool { if case .done = phase { return true } else { return false } }

    /// At launch: a run the app was ended in the middle of carries on (iOS
    /// relaunched it for its location), or, left for longer than a run
    /// sits still, is saved as it stands. Any journal that ended but never
    /// became an upload becomes one.
    func resume() {
        guard phase == .idle else { return }
        let now = Date().timeIntervalSince1970
        if let id = current, let data = try? Data(contentsOf: Self.journal(id)), let rec = RunRecord.read(data),
           rec.ended == nil, now - rec.lastTime < Self.idleStop,
           let j = try? Journal.reopen(at: Self.journal(id)) {
            journal = j
            record = rec
            var st = RunStats(started: rec.header.started)
            for f in rec.fixes { st.add(f) }
            stats = st
            lastFix = rec.fixes.last
            landAsker = LandAsk()
            routeTracker = RouteTracker()
            pickedRoute = nil
            fetchBeachLand()
            hearHints()
            phase = .running
            log("relaunched", "the app was ended mid-run and iOS relaunched it; last record "
                + "\(Int((now - rec.lastAlive).rounded())) s before (\(UIApplication.shared.applicationState == .background ? "in the background" : "opened"))")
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
            if rec.ended == nil {
                rec.ended = rec.lastTime
                let now = Date().timeIntervalSince1970
                rec.events.append(RecorderEvent(t: now, e: "orphan",
                                           d: "the app was ended mid-run and not relaunched in time; saved at the next launch, "
                                               + "\(Int((now - rec.lastAlive).rounded())) s after the last record"))
            }
            if Uploads.shared.acceptRecorded(rec.trimmed()) {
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
        observeApp()
        updates?.cancel()
        lastFlags = nil
        updates = Task { [weak self] in
            do {
                for try await u in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    let flags = Self.flags(u)
                    if flags != self.lastFlags {
                        self.lastFlags = flags
                        self.log("gps", flags.isEmpty ? "updates normal" : flags)
                    }
                    if let l = u.location { self.take(l) }
                }
                if !Task.isCancelled { self?.log("gps-error", "location updates ended") }
            } catch {
                self?.problem = "GPS stopped: \(error.localizedDescription)"
                self?.log("gps-error", "location updates failed: \(error.localizedDescription)")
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

    /// An escort's message received during the run, pinned where the run was
    /// then (Dustin 2026-12-24), named for it, as the watch does.
    func pinMessage(_ name: String, at t: Double) {
        guard phase == .running, record != nil else { return }
        let p = Pin(t: t, name: name)
        record?.pins.append(p)
        try? journal?.pin(p)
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
        // A fix from before Start is the last one cached (from the start screen): it would
        // show as a GPS gap at the start of the run.
        if let h = record?.header, f.t < h.started { return }
        if let last = lastFix, f.t <= last.t { return }  // replayed or out of order
        if problem?.hasPrefix("GPS ") == true { problem = nil }
        do { try journal?.append(f) } catch { problem = "Can't save points: \(error.localizedDescription). Still recording." }
        record?.fixes.append(f)
        stats.add(f)
        lastFix = f
        askIfAshore(f)
        guideRoute(f)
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
        lastTick = Date().timeIntervalSince1970
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.phase == .running else { return }
                let now = Date().timeIntervalSince1970
                if now - self.lastTick > 75 {
                    self.log("suspended", "the app didn't run for \(Int((now - self.lastTick).rounded())) s")
                }
                self.lastTick = now
                self.journal?.sync(force: true)
                let moved = self.stats.lastMoved ?? self.stats.started
                if Date().timeIntervalSince1970 - moved > Self.idleStop {
                    await self.stop(auto: true)
                    return
                }
            }
        }
    }

    // MARK: - Why a recording has gaps

    /// Notes something that could explain a gap in the track (RecorderEvent):
    /// in the journal at once, then in the upload's GPX.
    func log(_ e: String, _ d: String? = nil) {
        guard phase == .running, record != nil else { return }
        let ev = RecorderEvent(t: Date().timeIntervalSince1970, e: e, d: d)
        record?.events.append(ev)
        do { try journal?.event(ev) } catch {}
    }

    /// The app going to the background and back, iOS running short of
    /// memory or ending the app, and the phone heating up.
    private func observeApp() {
        guard observers.isEmpty else { return }
        let watched: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "background"),
            (UIApplication.willEnterForegroundNotification, "foreground"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory"),
            (UIApplication.willTerminateNotification, "terminate"),
            (ProcessInfo.thermalStateDidChangeNotification, "thermal"),
        ]
        for (name, what) in watched {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    switch what {
                    case "thermal": self?.log("thermal", Self.thermal(ProcessInfo.processInfo.thermalState))
                    case "memory": self?.log("memory", "iOS is short of memory")
                    case "terminate": self?.log("terminate", "iOS is ending the app")
                    default: self?.log("app", what)
                    }
                }
            })
        }
    }

    /// What liveUpdates says about itself, in words; empty when all's well.
    static func flags(_ u: CLLocationUpdate) -> String {
        var out: [String] = []
        if #available(iOS 18.0, *) {
            if u.stationary { out.append("stationary, updates paused") }
            if u.locationUnavailable { out.append("location unavailable") }
            if u.authorizationDenied { out.append("location denied") }
            if u.authorizationDeniedGlobally { out.append("location services off") }
            if u.authorizationRestricted { out.append("location restricted") }
            if u.insufficientlyInUse { out.append("app not in use") }
            if u.accuracyLimited { out.append("approximate location only") }
            if u.serviceSessionRequired { out.append("service session required") }
        } else if u.isStationary {
            out.append("stationary, updates paused")
        }
        if u.location == nil, out.isEmpty { out.append("update with no location") }
        return out.joined(separator: ", ")
    }

    static func deviceInfo(_ location: CLLocationManager) -> String {
        let dev = UIDevice.current
        dev.isBatteryMonitoringEnabled = true
        let battery = dev.batteryLevel >= 0 ? "\(Int((dev.batteryLevel * 100).rounded()))%" : "?"
        let auth: String
        switch location.authorizationStatus {
        case .notDetermined: auth = "not asked"
        case .denied: auth = "denied"
        case .restricted: auth = "restricted"
        case .authorizedWhenInUse: auth = "when in use"
        case .authorizedAlways: auth = "always"
        @unknown default: auth = "?"
        }
        let precise = location.accuracyAuthorization == .fullAccuracy ? "precise" : "approximate"
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled ? ", Low Power Mode" : ""
        return "\(dev.model) iOS \(dev.systemVersion), battery \(battery)\(lowPower), location \(auth) \(precise)"
    }

    static func thermal(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "state \(s.rawValue)"
        }
    }

    // MARK: - Stop

    /// Stop and save. `auto`: left running without moving; the run ends at
    /// the last movement.
    func stop(auto: Bool = false) async {
        guard phase == .running, var rec = record else { return }
        phase = .saving
        if landAsk != nil { keepGoing() }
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
        if Uploads.shared.acceptRecorded(rec.trimmed()) {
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

