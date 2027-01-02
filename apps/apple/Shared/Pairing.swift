import DwpFeed
import Foundation
import WatchConnectivity

/// The watch and the phone talking (WatchConnectivity). Nothing waits on
/// either side; everything is queued until they're in range.
///
/// - The watch tells the phone its device id (application context); the
///   phone vouches for it with its next send to dwp-api, and from then on
///   the watch follows the phone's link.
/// - The phone tells the watch the rider's gear, the run screen setup, the
///   quick messages list and the live run notification settings (application context the other
///   way); the watch registers its own push token with those.
/// - The watch sends each recorded run's GPX to the phone (a file
///   transfer); the phone adds it to its uploads and the iCloud Drive copy.
/// - The watch tells the phone while it records (application context
///   "recording", "live", "since"): the phone, recording the same run,
///   leaves live to the watch and holds its own copy back until the
///   watch's run arrives (Uploads.acceptRecorded).
final class Pairing: NSObject, WCSessionDelegate {
    static let shared = Pairing()

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                 error: Error?) {
        guard state == .activated else { return }
        #if os(watchOS)
        let context = session.receivedApplicationContext
        Task { @MainActor in
            Pairing.shared.tellPhone()
            WatchPrefs.shared.take(context)
            RunUploads.shared.kick() // hand over any runs waiting for the phone
        }
        #else
        take(session.receivedApplicationContext)
        Task { @MainActor in Pairing.shared.sendToWatch() }
        #endif
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        #if os(watchOS)
        Task { @MainActor in WatchPrefs.shared.take(context) }
        #else
        take(context)
        #endif
    }

    #if os(watchOS)
    /// This watch's id, and whether it's recording. Each update replaces the
    /// whole context, so it always carries both. Recorder calls it at start,
    /// recovery, stop and when Live changes.
    @MainActor
    func tellPhone() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated else { return }
        var ctx: [String: Any] = [:]
        if let id = Identity.load()?.device { ctx["device"] = id }
        if Recorder.shared.phase == .running, let h = Recorder.shared.record?.header {
            ctx["recording"] = h.session
            ctx["live"] = h.live
            ctx["since"] = h.started
        }
        try? s.updateApplicationContext(ctx)
    }

    func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        if let m = transfer.file.metadata?["motion"] as? String {
            Task { @MainActor in MotionCapture.shared.transferred(m, ok: error == nil) }
            return
        }
        guard let id = transfer.file.metadata?["upload"] as? String else { return }
        Task { @MainActor in RunUploads.shared.transferred(id, ok: error == nil) }
    }
    #endif

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // a different watch was paired
    }

    /// The paired watch is recording now (its run's session id), and with
    /// live on. A context left saying so by a watch that died stops
    /// counting after 8 hours.
    @MainActor static private(set) var watchRecording: String?
    @MainActor static private(set) var watchLiveOn = false
    @MainActor static private var watchSince = 0.0

    @MainActor static var watchRecordingNow: Bool {
        watchRecording != nil && Date().timeIntervalSince1970 - watchSince < 8 * 3600
    }

    @MainActor static var watchLive: Bool { watchRecordingNow && watchLiveOn }

    private func take(_ context: [String: Any]) {
        let device = context["device"] as? String
        let rec = context["recording"] as? String
        let live = context["live"] as? Bool ?? false
        let since = context["since"] as? Double ?? 0
        Task { @MainActor in
            if let device { Runs.shared.vouch(device) }
            Pairing.watchRecording = rec
            Pairing.watchLiveOn = live
            Pairing.watchSince = since
            if Pairing.watchRecordingNow { Recorder.shared.watchRecords() }
        }
    }

    /// A run recorded on the watch. The file goes away when this returns,
    /// so it's read here.
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // A watch motion capture (#235): kept in iCloud Drive.
        if let meta = file.metadata, let upload = meta["motion"] as? String, let name = meta["name"] as? String,
           let data = try? Data(contentsOf: file.fileURL) {
            ICloudRuns.save(data, name: name)
            // and to the dwp database, if dwp-api takes it (dwp #265)
            Task { @MainActor in MotionUploads.shared.accept(data, upload: upload) }
            return
        }
        guard let meta = file.metadata, let id = meta["upload"] as? String,
              let data = try? Data(contentsOf: file.fileURL) else { return }
        let run = WatchRun(id: id, name: meta["name"] as? String ?? "\(id).gpx",
                           foil: meta["foil"] as? String ?? GearName.unspecified, board: meta["board"] as? String,
                           source: meta["source"] as? String ?? "watch", trial: meta["trial"] as? Bool ?? false,
                           created: (meta["created"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date())
        Task { @MainActor in Uploads.shared.acceptWatchRun(run, gpx: data) }
    }

    /// The gear and the run screen, for the watch's start screen and run
    /// pages. Sent whenever either changes; the latest wins.
    @MainActor
    func sendToWatch() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else {
            return
        }
        var ctx: [String: Any] = [:]
        if let g = GearStore.shared.gear {
            ctx["foils"] = g.foils
            ctx["boards"] = g.boards
            if let t = g.trips, let data = try? JSONEncoder().encode(t) { ctx["trips"] = data }
            if let h = g.habits, let data = try? JSONEncoder().encode(h) { ctx["habits"] = data }
        }
        let choices = RunChoiceStore.shared
        if let a = try? JSONEncoder().encode(choices.activities) { ctx["activities"] = a }
        if !choices.gear.isEmpty, let g = try? JSONEncoder().encode(choices.gear) { ctx["gear"] = g }
        if let screen = try? JSONEncoder().encode(RunScreenStore.shared.screen) { ctx["screen"] = screen }
        if let alerts = try? JSONEncoder().encode(LiveAlerts.shared.prefs) { ctx["liveAlerts"] = alerts }
        if let msgs = try? JSONEncoder().encode(QuickMessagesStore.shared.list) { ctx["messages"] = msgs }
        ctx["riderColors"] = RiderColorsStore.shared.raw
        ctx["mapEmoji"] = UserDefaults.standard.string(forKey: MapEmoji.key) ?? ""
        ctx["motionCapture"] = UserDefaults.standard.bool(forKey: "motion-capture")
        try? s.updateApplicationContext(ctx)
    }
    #endif
}

#if os(iOS)
/// A run file from the watch and what it says about itself.
struct WatchRun {
    var id: String
    var name: String
    var foil: String
    var board: String?
    var source: String
    var trial: Bool
    var created: Date
}
#endif
