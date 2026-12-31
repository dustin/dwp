import CoreLocation
import DwpFeed
import Foundation
import HealthKit
import UserNotifications
import WatchKit

/// Records a run: a HealthKit workout session (paddle sports, outdoor) keeps
/// the app running with the wrist down; every GPS fix (1 Hz) and heart rate
/// sample goes to the run's journal (DwpFeed/Recording.swift) as it arrives.
///
/// If the app dies mid-run, watchOS relaunches it and hands the session back
/// (AppDelegate.handleActiveWorkoutRecovery → recover): the same journal
/// carries on. If the session is gone too (reboot, dead battery), the
/// journal is saved as the run at the next launch (finishOrphans).
///
/// Live sending (LiveSender) and the upload (RunUploads) both read from the
/// journal's copy in memory, `record`.
@MainActor
final class Recorder: NSObject, ObservableObject {
    static let shared = Recorder()

    enum Phase: Equatable {
        case idle, running, saving
        /// Saved; the upload's id.
        case done(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// The Action button asked for the start screen.
    @Published var wantsStart = false
    @Published private(set) var stats = RunStats(started: 0)
    @Published private(set) var heartRate: Beat?
    @Published private(set) var lastFix: Fix?
    /// Something the rider should know (no GPS permission, low battery).
    @Published private(set) var problem: String?
    /// Health saved the workout (shown on the summary).
    @Published private(set) var savedToHealth = false
    private(set) var record: RunRecord?
    /// Location callbacks so far (for "No GPS yet" diagnostics).
    @Published private(set) var callbacks = 0
    var locationAuth: String {
        switch location.authorizationStatus {
        case .notDetermined: return "not asked"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorizedWhenInUse: return "when in use"
        case .authorizedAlways: return "always"
        @unknown default: return "?"
        }
    }
    /// Where the watch is before Start, for the start screen's spot.
    @Published private(set) var here: CLLocation?
    /// The lower edges of heart rate zones 2 and up (bpm), from Health's
    /// zones for the rider (watchOS 27), for the run screen's zone colors.
    @Published private(set) var hrZones: [Double]?
    /// Ashore at this beach after being out (#141): the run screen asks
    /// whether to stop. Cleared by Keep going or Stop.
    @Published private(set) var landAsk: String?
    /// The land at the beaches (runs/beach-land.json), the last copy fetched.
    private var beachLand: BeachLand?
    private var landAsker = LandAsk()
    /// The route the run picked up and where it is on it (#163): the
    /// Route field and the guidance screens.
    @Published private(set) var route: RouteNow?
    /// runs/routes.json, the last copy fetched.
    private var routes: Routes?
    private var routeTracker = RouteTracker()
    /// The destination's route last picked for routeTracker.
    private var pickedRoute: String?

    /// Stops a run left running after this long without moving.
    static let idleStop: TimeInterval = 30 * 60

    let health = HKHealthStore()
    private let location = CLLocationManager()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var journal: Journal?
    private var ticker: Task<Void, Never>?
    private var warnedBattery = false
    /// When the 10 s check last ran: a longer wait means the app was suspended.
    private var lastTick = 0.0
    /// The last GPS error logged, so a stall logs it once.
    private var lastGPSError: Int?
    private var observers: [NSObjectProtocol] = []
    /// Another workout app took the workout session: the watchdog leaves it
    /// be (fighting it every 10 s loses both recordings) until the rider
    /// opens this app again.
    private var takenAway = false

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

    static var appVersion: String {
        "watch/" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?")
            + "." + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?")
    }

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.distanceFilter = kCLDistanceFilterNone
        location.activityType = .other
    }

    // MARK: - Permissions

    private static var shareTypes: Set<HKSampleType> {
        [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.heartRate),
         HKQuantityType(.activeEnergyBurned)]
    }

    private static var readTypes: Set<HKObjectType> {
        [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKObjectType.workoutType()]
    }

    /// Ask for Health and location once, on the start screen, so Start
    /// itself never waits on a dialog.
    func askPermissions() async {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        try? await health.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
        // To say so if recording stops behind another app (tookOver).
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// One fix for the start screen's spot.
    func locate() {
        if phase != .running { location.requestLocation() }
        fetchBeachLand()  // on the start screen, while there's likely a signal
    }

    /// The beaches' land: the cached copy at once, a fresh one if it's a day old.
    /// Escort hints (#164): a long tap when an escort's hint or a crew message comes.
    private func hearHints() {
        Nearby.shared.hinted = { [weak self] h in
            if !h.repeated { self?.log("hint", "\(h.from): \(h.hint.title)") }
            // waiting for an acknowledgement: a stronger tap, every few seconds
            WKInterfaceDevice.current().play(h.hint.needsAck ? .retry : .notification)
            WatchSpeech.shared.say(h.spoken, .of(h))
        }
        // An escort's place on the guidance page (#160): tapped and said as the course's cues are.
        Nearby.shared.placed = { [weak self] p in
            self?.log("place", p.spoken)
            let device = WKInterfaceDevice.current()
            switch p.cue {
            case .inside?: device.play(.failure)
            case .ahead?, .turn?: device.play(.retry)
            default: device.play(.success)
            }
            WatchSpeech.shared.say(p.spoken, .of(p))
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

    /// "Keep going" on the ask: it asks again only after the run is back on the water.
    func keepGoing() {
        landAsk = nil
    }

    /// The spot the watch is at, if it's near one.
    var nearSpot: Spot? { here.flatMap { Spot.near(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) } }

    // MARK: - Start

    /// gear: GearPicks.final's, one per kind the activity takes.
    func start(spot: Spot?, choice: ActivityChoice, activity: Activity, gear: [String: String], live: Bool,
               destination: Destination? = nil) async {
        guard phase == .idle || isDone else { return }
        let now = Date()
        var header = RunHeader(started: now.timeIntervalSince1970, spot: spot ?? nearSpot, foil: nil, board: nil,
                               live: live, app: Self.appVersion)
        header.set(choice, gear: gear)
        header.destination = destination
        workoutType = activity.workoutType
        do {
            journal = try Journal.create(at: Self.journal(header.session), header: header)
        } catch {
            problem = "Can't write the run to storage."
            return
        }
        current = header.session
        record = RunRecord(header: header)
        stats = RunStats(started: header.started)
        maxTold = 0
        landAsker = LandAsk()
        landAsk = nil
        routeTracker = RouteTracker()
        pickedRoute = nil
        route = nil
        fetchBeachLand()
        hearHints()
        heartRate = nil
        hrZones = nil
        Task { await loadZones() }
        savedToHealth = false
        problem = nil
        warnedBattery = false
        takenAway = false
        phase = .running
        log("start", Self.deviceInfo(location))
        observeApp()
        wantsStart = false  // the start screen is done with
        // Water Lock only takes once the workout session is running, which
        // is after this; workoutSession(_:didChangeTo:) turns it on then.
        WKInterfaceDevice.current().play(.start)
        switch location.authorizationStatus {
        case .notDetermined:
            problem = "Allow location for Downwind Pro"
            location.requestWhenInUseAuthorization() // updates start once it's allowed
        case .denied, .restricted:
            problem = "Location is off for Downwind Pro: Settings → Privacy → Location Services."
        default: break
        }
        location.startUpdatingLocation()
        startWorkout(at: now)
        Submersion.shared.start()  // times under water (#237)
        tick()
        LiveSender.shared.begin()
        Pairing.shared.tellPhone()  // the phone leaves live and the upload to this run
    }

    private var isDone: Bool { if case .done = phase { return true } else { return false } }

    /// The Health workout the run is saved as: the activity's (#100).
    private var workoutType: HKWorkoutActivityType = .paddleSports

    private func startWorkout(at start: Date) {
        let config = HKWorkoutConfiguration()
        config.activityType = workoutType
        config.locationType = .outdoor
        do {
            let s = try HKWorkoutSession(healthStore: health, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: config)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            s.startActivity(with: start)
            Task {
                do {
                    try await b.beginCollection(at: start)
                    await PinIntent.donate()  // the Action button drops a pin from here on
                } catch {
                    self.problem = "Heart rate is off: \(error.localizedDescription)"
                    self.log("session-failed", "heart rate collection: \(error.localizedDescription)")
                }
            }
        } catch {
            // Still records GPS while the app is on screen; say why it may stop.
            problem = "No workout session: \(error.localizedDescription)"
            log("session-failed", "no workout session, GPS stops when the app is suspended: \(error.localizedDescription)")
        }
    }

    /// Back from a crash: watchOS relaunched the app with the workout still
    /// running. Same journal, same session id.
    func recover(_ s: HKWorkoutSession) {
        guard phase != .running else { return }
        let now = Date().timeIntervalSince1970
        if let id = current, let data = try? Data(contentsOf: Self.journal(id)), let rec = RunRecord.read(data),
           let j = try? Journal.reopen(at: Self.journal(id)) {
            journal = j
            record = rec
        } else {
            // The journal never got its first line: start one from the session.
            let header = RunHeader(started: (s.startDate ?? Date()).timeIntervalSince1970, spot: nil, foil: nil,
                                   board: nil, live: true, app: Self.appVersion)
            journal = try? Journal.create(at: Self.journal(header.session), header: header)
            current = header.session
            record = RunRecord(header: header)
        }
        var st = RunStats(started: record!.header.started)
        for f in record!.fixes { st.add(f) }
        stats = st
        MotionCapture.shared.start(record!.header.session)  // appends to the run's capture (#235)
        Submersion.shared.start()
        lastFix = record!.fixes.last
        heartRate = record!.beats.last
        landAsker = LandAsk()
        landAsk = nil
        routeTracker = RouteTracker()
        pickedRoute = nil
        route = nil
        fetchBeachLand()
        hearHints()
        session = s
        s.delegate = self
        let b = s.associatedWorkoutBuilder()
        b.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: s.workoutConfiguration)
        b.delegate = self
        builder = b
        phase = .running
        log("relaunched", "the app died and watchOS relaunched it with the workout still \(Self.name(s.state)); "
            + "last record \(Int((now - record!.lastAlive).rounded())) s before")
        observeApp()
        location.startUpdatingLocation()
        WKInterfaceDevice.current().enableWaterLock()
        tick()
        LiveSender.shared.begin()
        Pairing.shared.tellPhone()  // the phone leaves live and the upload to this run
        Task { await PinIntent.donate() }
    }

    // MARK: - Pins

    /// Pins dropped this run, for the run screen.
    var pinCount: Int { record?.pins.count ?? 0 }
    /// When the last pin was dropped, so the run screen can say it took.
    @Published private(set) var lastPin: Double?

    /// Marks this moment as interesting (the Action button, PinIntent): a
    /// timestamped pin in the journal at once, placed on the track at the
    /// fix nearest it when the GPX is made. A tap says it took.
    func dropPin() {
        guard phase == .running, record != nil else { return }
        let p = Pin(t: Date().timeIntervalSince1970)
        record?.pins.append(p)
        note { try journal?.pin(p) }
        lastPin = p.t
        WKInterfaceDevice.current().play(.click)
        LiveSender.shared.nudge()  // followers see it on the live map now (dwp #194)
    }

    /// An escort's message received during the run, pinned where the run was
    /// then (Dustin 2026-12-24), named for it; no tap, the message has its own.
    func pinMessage(_ name: String, at t: Double) {
        guard phase == .running, record != nil else { return }
        let p = Pin(t: t, name: name)
        record?.pins.append(p)
        note { try journal?.pin(p) }
    }

    /// At launch: a run whose app and session both died (reboot, dead
    /// battery) is saved from its journal as it stands, and any journal
    /// that ended but never became an upload becomes one.
    func finishOrphans() {
        guard phase == .idle else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.journals, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "jsonl" {
            let id = url.deletingPathExtension().lastPathComponent
            guard RunUploads.shared.log[id] == nil, !RunUploads.shared.forgotten(id),
                  let data = try? Data(contentsOf: url), var rec = RunRecord.read(data) else { continue }
            if rec.ended == nil {
                // Written to in the last 10 minutes: its workout may still come back.
                let now = Date().timeIntervalSince1970
                if now - rec.lastAlive < 600 { continue }
                rec.ended = rec.lastTime
                rec.events.append(RecorderEvent(t: now, e: "orphan",
                                           d: "the app and its workout both ended without Stop (crash, reboot or dead battery); "
                                               + "saved at the next launch, \(Int((now - rec.lastAlive).rounded())) s after the last record"))
            }
            _ = RunUploads.shared.accept(rec.trimmed())
            if id == current { current = nil }
        }
    }

    // MARK: - While running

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
        Pairing.shared.tellPhone()
    }

    var live: Bool { record?.header.live ?? false }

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
        if let last = record?.fixes.last, f.t <= last.t { return } // replayed or out of order
        if problem?.hasPrefix("GPS ") == true { problem = nil } // a fix: whatever it was is over
        lastGPSError = nil
        note { try journal?.append(f) }
        record?.fixes.append(f)
        stats.add(f)
        lastFix = f
        if record?.fixes.count == 1, record?.header.destination == nil,
           let s = DestinationMemory.start(f), let d = DestinationMemory.get(s) {
            setDestination(d, remember: false)  // the one last picked on runs from here
        }
        maxHaptic(at: f.t)
        askIfAshore(f)
        guideRoute(f)
        if record?.header.spot == nil, let s = Spot.near(lat: f.lat, lon: f.lon) {
            record?.header.spot = s
            note { try journal?.spot(s) }
        }
    }

    /// A journal write that fails (storage full) is said on screen; the
    /// points stay in memory, so live and the upload still have them.
    private func note(_ write: () throws -> Void) {
        do { try write() } catch {
            if problem == nil || problem?.hasPrefix("GPS") == true {
                problem = "Can't save to storage: \(error.localizedDescription)"
            }
        }
    }

    /// The 5-minute max told so far; a tap for each new one, if asked for.
    private var maxTold = 0.0

    private func maxHaptic(at t: Double) {
        guard WatchPrefs.shared.screen.maxHaptic, let m = stats.max5(now: t) else { return }
        if m > maxTold + 0.2, stats.speed(now: t) == m {
            WKInterfaceDevice.current().play(.directionUp)
            maxTold = m
        } else if m < maxTold {
            maxTold = m
        }
    }

    private func askIfAshore(_ f: Fix) {
        guard WatchPrefs.shared.screen.askOnLand, let land = beachLand else { return }
        if let beach = landAsker.take(t: f.t, accuracy: f.acc, place: land.place(lat: f.lat, lon: f.lon)) {
            landAsk = beach
            log("land-ask", beach)
            WKInterfaceDevice.current().play(.notification)
        }
    }

    /// Route guidance (#163): a tap when a route is picked up, two when near
    /// an edge, a strong one past it (again every 10 s), one when back; said
    /// aloud too into headphones paired to the watch (WatchSpeech).
    private func guideRoute(_ f: Fix) {
        guard WatchPrefs.shared.screen.guideRoute else { return }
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
        let device = WKInterfaceDevice.current()
        switch cue {
        case .picked(let n):
            log("route", "picked up \(n)")
            device.play(.click)
        case .finished(let n):
            log("route", "finished \(n)")
            device.play(.notification)
        case .warn:
            device.play(.retry)
        case .off(let side):
            log("route", "off route, \(side.rawValue)")
            device.play(.failure)
        case .returning:
            device.play(.directionUp)
        case .back:
            device.play(.success)
        }
        WatchSpeech.shared.say(RouteNow.spoken(cue, routeTracker.guidance), .of(cue))
    }

    private func take(bpm: Double, at date: Date) {
        guard phase == .running else { return }
        let b = Beat(t: date.timeIntervalSince1970, bpm: bpm)
        if let last = record?.beats.last, b.t <= last.t { return }
        note { try journal?.append(b) }
        record?.beats.append(b)
        heartRate = b
    }

    /// Every 10 s: stop a run left running, warn about the battery.
    private func tick() {
        ticker?.cancel()
        lastTick = Date().timeIntervalSince1970
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.phase == .running else { return }
                let now = Date().timeIntervalSince1970
                if now - self.lastTick > 25 {
                    self.log("suspended", "the app didn't run for \(Int((now - self.lastTick).rounded())) s; "
                             + "workout \(self.session.map { Self.name($0.state) } ?? "none")")
                }
                self.lastTick = now
                self.journal?.sync(force: true)
                self.watchdog()
                let moved = self.stats.lastMoved ?? self.stats.started
                if Date().timeIntervalSince1970 - moved > Self.idleStop {
                    await self.stop(auto: true)
                    return
                }
                let dev = WKInterfaceDevice.current()
                dev.isBatteryMonitoringEnabled = true
                if !self.warnedBattery, dev.batteryLevel >= 0, dev.batteryLevel <= 0.10 {
                    self.warnedBattery = true
                    self.problem = "Battery 10%. Still recording."
                    self.log("battery", "10%")
                    dev.play(.notification)
                }
            }
        }
    }

    /// Things that would quietly stop a recording, checked every 10 s:
    /// - no fix for 30 s: restart location updates (CoreLocation can stall);
    /// - the workout session gone (ended by the system): start a new one, or
    ///   the app is suspended with the wrist down. One another workout app
    ///   took is left to it until the rider opens this app (`retake`).
    private var lastKick = 0.0

    private func watchdog() {
        if takenAway {
            guard WKApplication.shared().applicationState == .active else { return }
            retake()
        }
        let now = Date().timeIntervalSince1970
        let lastT = lastFix?.t ?? stats.started
        if now - lastT > 30, now - lastKick > 30 {
            lastKick = now
            log("gps-restart", "no fix for \(Int((now - lastT).rounded())) s; restarting location updates")
            location.stopUpdatingLocation()
            location.startUpdatingLocation()
        }
        if let s = session, s.state == .ended || s.state == .stopped {
            log("session", "workout \(Self.name(s.state)) mid-run")
            dropSession()
        }
        if session == nil {
            log("session-restart", "no workout session: starting a new one")
            startWorkout(at: Date())
        }
    }

    /// A session that ended mid-run: its piece of workout is thrown away,
    /// not left in Health as a workout of its own (the run's is the one
    /// running at Stop).
    private func dropSession() {
        builder?.discardWorkout()
        session = nil
        builder = nil
    }

    /// Another workout app started its own workout, which ended ours: say
    /// so, and record nothing until the rider opens this app again.
    private func tookOver() {
        guard phase == .running, !takenAway else { return }
        takenAway = true
        log("session-taken", "another workout app started a workout, which ended ours; waiting for the rider to open Downwind Pro")
        dropSession()
        problem = "Another workout app took over. Not recording: open Downwind Pro to carry on."
        WKInterfaceDevice.current().play(.failure)
        // The other app is in front, so the screen above isn't seen: a notification is.
        let note = UNMutableNotificationContent()
        note.title = "Downwind Pro stopped recording"
        note.body = "Another workout app took over. Open Downwind Pro to carry on."
        note.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "session-taken", content: note, trigger: nil))
    }

    /// The rider opened this app after another took the workout: take it back.
    private func retake() {
        guard takenAway, phase == .running else { return }
        takenAway = false
        if problem?.hasPrefix("Another workout app") == true { problem = nil }
        log("session-restart", "the rider opened Downwind Pro: taking the workout back")
        if session == nil { startWorkout(at: Date()) }
        location.startUpdatingLocation()
    }

    // MARK: - Why a recording has gaps

    /// Notes something that could explain a gap in the track (RecorderEvent):
    /// in the journal at once, then in the upload's GPX.
    func log(_ e: String, _ d: String? = nil) {
        guard phase == .running, record != nil else { return }
        let ev = RecorderEvent(t: Date().timeIntervalSince1970, e: e, d: d)
        record?.events.append(ev)
        note { try journal?.event(ev) }
    }

    /// The app going to the background and back, and the watch heating up.
    /// (Active/inactive is every wrist raise, so it's left out.)
    private func observeApp() {
        guard observers.isEmpty else { return }
        let watched: [(Notification.Name, String)] = [
            (WKApplication.didBecomeActiveNotification, "active"),
            (WKApplication.didEnterBackgroundNotification, "background"),
            (WKApplication.willEnterForegroundNotification, "foreground"),
            (ProcessInfo.thermalStateDidChangeNotification, "thermal"),
        ]
        for (name, what) in watched {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    switch what {
                    case "thermal": self?.log("thermal", Self.thermal(ProcessInfo.processInfo.thermalState))
                    case "active": self?.retake()  // every wrist raise: not logged
                    default: self?.log("app", what)
                    }
                }
            })
        }
    }

    static func deviceInfo(_ location: CLLocationManager) -> String {
        let dev = WKInterfaceDevice.current()
        dev.isBatteryMonitoringEnabled = true
        let battery = dev.batteryLevel >= 0 ? "\(Int((dev.batteryLevel * 100).rounded()))%" : "?"
        let precise = location.accuracyAuthorization == .fullAccuracy ? "precise" : "approximate"
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled ? ", Low Power Mode" : ""
        return "\(dev.model) watchOS \(dev.systemVersion), battery \(battery)\(lowPower), location \(authName(location.authorizationStatus)) \(precise)"
    }

    static func authName(_ s: CLAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "not asked"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorizedWhenInUse: return "when in use"
        case .authorizedAlways: return "always"
        @unknown default: return "?"
        }
    }

    nonisolated static func name(_ s: HKWorkoutSessionState) -> String {
        switch s {
        case .notStarted: return "not started"
        case .running: return "running"
        case .ended: return "ended"
        case .paused: return "paused"
        case .prepared: return "prepared"
        case .stopped: return "stopped"
        @unknown default: return "state \(s.rawValue)"
        }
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
        guard phase == .running, record != nil else { return }
        phase = .saving
        landAsk = nil
        ticker?.cancel()
        location.stopUpdatingLocation()
        // Their last words go in the run before it's copied and closed.
        var last = Submersion.shared.stop()
        if let m = await MotionCapture.shared.stop() { last.append(("motion", m)) }
        for (e, d) in last {
            let ev = RecorderEvent(t: Date().timeIntervalSince1970, e: e, d: d)
            record?.events.append(ev)
            note { try journal?.event(ev) }
        }
        guard var rec = record else { return }
        let now = Date().timeIntervalSince1970
        let end = auto ? min(now, (stats.lastMoved ?? stats.started) + 30) : now
        rec.ended = end
        try? journal?.end(at: end)
        journal?.close()
        journal = nil
        current = nil
        record = rec
        WKInterfaceDevice.current().play(.stop)

        let trimmed = rec.trimmed()
        let id = RunUploads.shared.accept(trimmed)
        phase = .done(id)
        Pairing.shared.tellPhone()
        MotionCapture.shared.handToPhone()
        await LiveSender.shared.finish()  // before the workout ends and the app may be suspended
        await saveWorkout(trimmed)
    }

    /// End the workout and save it, with its route, to Health.
    private func saveWorkout(_ rec: RunRecord) async {
        guard let session, let builder else { return }
        let end = Date(timeIntervalSince1970: rec.ended ?? rec.lastTime)
        session.end()
        defer {
            if self.session === session { // not a run started since
                self.session = nil
                self.builder = nil
            }
        }
        do {
            try await builder.endCollection(at: end)
            guard let workout = try await builder.finishWorkout() else { return }
            let route = HKWorkoutRouteBuilder(healthStore: health, device: nil)
            let locs = rec.fixes.map { f in
                CLLocation(coordinate: CLLocationCoordinate2D(latitude: f.lat, longitude: f.lon),
                           altitude: f.alt ?? 0, horizontalAccuracy: f.acc ?? 10, verticalAccuracy: f.alt == nil ? -1 : 10,
                           course: f.crs ?? -1, speed: f.spd ?? -1,
                           timestamp: Date(timeIntervalSince1970: f.t))
            }
            var i = 0
            while i < locs.count {
                try await route.insertRouteData(Array(locs[i..<min(i + 500, locs.count)]))
                i += 500
            }
            if !locs.isEmpty { _ = try await route.finishRoute(with: workout, metadata: nil) }
            savedToHealth = true
        } catch {
            problem = "Health didn't save it: \(error.localizedDescription). The run itself is safe."
        }
    }

    /// Back to the start screen after the summary.
    func dismiss() {
        if isDone { phase = .idle }
    }
}

extension Recorder: CLLocationManagerDelegate {
    // CLLocationManager calls back on the thread it was made on: main.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            callbacks += 1
            for l in locations { take(l) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            guard phase == .running else { return }
            let code = (error as? CLError)?.code.rawValue ?? (error as NSError).code
            let what = [0: "no fix yet", 1: "location denied", 2: "network"][code] ?? "error"
            problem = "GPS \(what) (CL \(code))"
            if lastGPSError != code {
                lastGPSError = code
                log("gps-error", "CL \(code) \(what): \(error.localizedDescription)")
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let s = manager.authorizationStatus
            if s == .denied || s == .restricted {
                problem = "Location is off for Downwind Pro: Settings → Privacy → Location Services."
            } else if s == .authorizedWhenInUse || s == .authorizedAlways {
                if problem?.contains("ocation") == true { problem = nil }
                if phase == .running { manager.startUpdatingLocation() }
            }
        }
    }
}

extension Recorder: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState,
                                    from: HKWorkoutSessionState, date: Date) {
        let what = "\(Self.name(from)) → \(Self.name(to))"
        Task { @MainActor in
            self.log("session", what)
            // watchOS ignores enableWaterLock() until the app's workout session
            // is running, so Start's lock goes on here: splashes can't tap
            // anything from here on.
            if to == .running, s === self.session, self.phase == .running {
                WKInterfaceDevice.current().enableWaterLock()
                // Batched motion needs the workout session running (#235).
                if let id = self.record?.header.session { MotionCapture.shared.start(id) }
            }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        let what = error.localizedDescription
        let taken = (error as? HKError)?.code == .errorAnotherWorkoutSessionStarted
        Task { @MainActor in
            self.log("session-failed", what)
            if taken, s === self.session {
                self.tookOver()
            } else {
                self.problem = "Workout session: \(what)"
            }
        }
    }
}

extension Recorder {
    /// Health's heart rate zones for the rider: theirs from Health
    /// settings, or the ones it works out. The live updates (below) replace
    /// them with the workout's own.
    func loadZones() async {
        #if !NO_HEALTH_ZONES  // CI's Xcode has no watchOS 27 SDK yet
        guard #available(watchOS 27.0, *) else { return }
        if let c = try? await health.preferredWorkoutZoneConfiguration(for: HKQuantityType(.heartRate)) {
            hrZones = Self.lowers(c)
        }
        #endif
    }

    #if !NO_HEALTH_ZONES
    @available(watchOS 27.0, *)
    nonisolated static func lowers(_ c: HKWorkoutZoneConfiguration) -> [Double]? {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let l = c.zones.sorted { $0.index < $1.index }.dropFirst().compactMap { $0.minimum?.doubleValue(for: bpm) }
        return l.isEmpty ? nil : l
    }
    #endif
}

extension Recorder: HKLiveWorkoutBuilderDelegate {
    #if !NO_HEALTH_ZONES
    @available(watchOS 27.0, *)
    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didUpdateWorkoutZone u: HKLiveWorkoutZoneUpdate) {
        guard let c = u.zoneGroup?.configuration, c.quantityType == HKQuantityType(.heartRate),
              let l = Self.lowers(c) else { return }
        Task { @MainActor in self.hrZones = l }
    }
    #endif

    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let hr = HKQuantityType(.heartRate)
        guard types.contains(hr), let stat = b.statistics(for: hr),
              let q = stat.mostRecentQuantity() else { return }
        let bpm = q.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let at = stat.mostRecentQuantityDateInterval()?.end ?? Date()
        Task { @MainActor in self.take(bpm: bpm, at: at) }
    }
}
