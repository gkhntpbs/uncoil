import Foundation
import WatchConnectivity

/// Hands events and the connection state to the watch app.
///
/// `sendMessage` while the watch app is reachable (open on the wrist), and
/// `transferUserInfo` otherwise, which the system queues and delivers when it
/// can. The application context carries the latest state and the recent list,
/// so a watch app opened later starts from where the phone is.
@MainActor
final class WatchRelay: NSObject, WCSessionDelegate {
    static let shared = WatchRelay()

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    private var canSend: Bool {
        guard let session, session.activationState == .activated else { return false }
        return session.isPaired && session.isWatchAppInstalled
    }

    func forward(_ event: CompanionEvent) {
        guard canSend, let session,
              let data = try? CompanionWire.makeEncoder().encode(event) else { return }
        let payload: [String: Any] = ["event": data]
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in
                // Became unreachable mid-send: queue it instead.
                session.transferUserInfo(payload)
            }
        } else {
            session.transferUserInfo(payload)
        }
    }

    func sendState(_ client: CompanionClient) {
        guard canSend, let session else { return }
        var context: [String: Any] = [
            "state": client.stateText,
            "connected": client.state == .connected,
            "mac": client.paired?.macName ?? "",
        ]
        if let recent = try? CompanionWire.makeEncoder().encode(Array(client.events.prefix(20))) {
            context["recent"] = recent
        }
        try? session.updateApplicationContext(context)
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.sendState(CompanionClient.shared) }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// After switching to another watch, activate again for the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.sendState(CompanionClient.shared) }
    }
}
