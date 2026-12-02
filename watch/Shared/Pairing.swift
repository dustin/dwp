import Foundation
import WatchConnectivity

/// The Apple Watch tells its iPhone its device id (WatchConnectivity's
/// application context, delivered whenever the phone app next runs); the
/// phone vouches for it with its next send to dwp-api, and from then on the
/// watch follows the phone's link: link the phone with the bot's !link and
/// the watch is that rider too. Nothing waits on either side.
final class Pairing: NSObject, WCSessionDelegate {
    static let shared = Pairing()

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                 error: Error?) {
        #if os(watchOS)
        guard state == .activated, let id = Identity.load()?.person else { return }
        try? session.updateApplicationContext(["device": id])
        #else
        if state == .activated { take(session.receivedApplicationContext) }
        #endif
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // a different watch was paired
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        take(context)
    }

    private func take(_ context: [String: Any]) {
        guard let device = context["device"] as? String else { return }
        Task { @MainActor in Runs.shared.vouch(device) }
    }
    #endif
}
