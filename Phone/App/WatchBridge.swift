import WatchConnectivity

/// Only the most recent state matters. Activation and watch changes always re-read the
/// scoped cache so pending callbacks cannot restore a hidden Mac or a forgotten folder.
final class WatchBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchBridge()

    @MainActor
    func refresh(resend: Bool = false) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate == nil { session.delegate = self }
        guard session.activationState == .activated else {
            if session.activationState == .notActivated { session.activate() }
            return
        }
        guard session.isPaired, session.isWatchAppInstalled else { return }
        let saved = PhoneShared.readSnapshot()
        let now = Date()
        let snapshot = WatchSnapshot.reports(saved?.macs ?? [], from: saved?.scope, active: PhoneShared.scope,
                                             hidden: PhoneShared.settings.hidden, at: now)
        let data = snapshot.payload
        guard resend || (session.applicationContext[WatchSnapshot.key] as? Data) != data else { return }
        // An unavailable session retries at the next foreground or background refresh.
        try? session.updateApplicationContext([WatchSnapshot.key: data])
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { Task { @MainActor in self.refresh() } }
    }

    // A newly installed or re-paired watch may have no copy even when the phone
    // retains the same application context from an earlier installation.
    func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.refresh(resend: true) } }
    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { Task { @MainActor in self.refresh(resend: true) } }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
