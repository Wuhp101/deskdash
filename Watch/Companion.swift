#if !WATCH_DEMO
import SwiftUI
import WatchConnectivity

final class WatchReceiver: NSObject, WCSessionDelegate, ObservableObject, @unchecked Sendable {
    @MainActor @Published private(set) var snapshot = WatchSnapshot.receive(nil)

    @MainActor func start() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated { read(session) }
        else { session.activate() }
    }

    @MainActor private func read(_ session: WCSession) {
        let current = session.receivedApplicationContext[WatchSnapshot.key] as? Data
        snapshot = WatchSnapshot.receive(current)
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if state == .activated { self.read(session) }
            else { self.snapshot = .receive(nil) }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.read(session) }
    }
}

@main
struct Companion: App {
    @StateObject private var receiver = WatchReceiver()
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                WatchOverview(snapshot: receiver.snapshot)
                    .navigationTitle(Words.t("Macs found"))
                    .onAppear { receiver.start() }
            }
        }
    }
}
#endif
