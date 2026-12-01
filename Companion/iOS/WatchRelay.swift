import Foundation
import WatchConnectivity

/// The iPhone's line to its Apple Watch, for setting the watch up.
///
/// The watch app connects to the Mac itself; nothing about events goes through
/// here any more. What the phone hands over is where the Mac is
/// (`CompanionWatchHandoff`), and — when this iPhone is paired and asked the
/// Mac for one — the watch's own token. The address goes in the application
/// context, so a watch app opened later still finds it; a token only ever
/// travels as a message or a user-info transfer, never in the context, which
/// persists.
@MainActor
final class WatchRelay: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchRelay()

    /// What the phone knows about its watch, for the setup screen. `nil`
    /// until WatchConnectivity has answered.
    @Published private(set) var watchPaired: Bool?
    @Published private(set) var watchAppInstalled: Bool?
    @Published private(set) var watchReachable = false

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    /// What this phone knows about its watch, for the Mac. Before the session
    /// is activated WatchConnectivity's answers mean nothing, so every watch
    /// field is left unknown rather than reported as "no watch".
    func presence(appState: CompanionAppState) -> CompanionPresence {
        guard let session, session.activationState == .activated else {
            return CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: appState)
        }
        return CompanionPresence(
            watchPaired: session.isPaired,
            watchAppInstalled: session.isPaired ? session.isWatchAppInstalled : nil,
            watchReachable: session.isPaired && session.isWatchAppInstalled ? session.isReachable : nil,
            appState: appState
        )
    }

    enum SendError: LocalizedError {
        case noWatch
        case appNotInstalled

        var errorDescription: String? {
            switch self {
            case .noWatch: "No Apple Watch is paired with this iPhone."
            case .appNotInstalled: "Uncoil is not installed on the watch yet. Install it from the Watch app on this iPhone (My Watch › Available Apps)."
            }
        }
    }

    /// Hands the Mac's address — and the watch's token, if there is one — to
    /// the watch. Delivered at once if the watch app is open, otherwise when
    /// it next opens.
    func send(_ handoff: CompanionWatchHandoff) throws {
        guard let session, session.activationState == .activated, session.isPaired else { throw SendError.noWatch }
        guard session.isWatchAppInstalled else { throw SendError.appNotInstalled }
        var endpointOnly = handoff
        endpointOnly.token = nil
        endpointOnly.deviceID = nil
        if let data = try? JSONEncoder().encode(endpointOnly) {
            try? session.updateApplicationContext([CompanionWatchHandoff.endpointKey: data])
        }
        guard handoff.token != nil, let data = try? JSONEncoder().encode(handoff) else { return }
        let payload: [String: Any] = [CompanionWatchHandoff.pairingKey: data]
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in
                // Became unreachable mid-send: queue it instead.
                session.transferUserInfo(payload)
            }
        } else {
            session.transferUserInfo(payload)
        }
    }

    private func refresh() {
        guard let session, session.activationState == .activated else {
            watchPaired = nil
            watchAppInstalled = nil
            watchReachable = false
            return
        }
        watchPaired = session.isPaired
        watchAppInstalled = session.isPaired ? session.isWatchAppInstalled : nil
        watchReachable = session.isReachable
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.refresh()
            CompanionClient.shared.reportPresence()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// After switching to another watch, activate again for the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refresh()
            CompanionClient.shared.reportPresence()
        }
    }

    /// The watch app opened or closed on the wrist.
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refresh()
            CompanionClient.shared.reportPresence()
        }
    }
}
