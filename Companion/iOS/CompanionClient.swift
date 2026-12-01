import Foundation
import SwiftUI
import UIKit
import UserNotifications

typealias CompanionClientError = CompanionLinkError

/// The iPhone app's side of the bridge.
///
/// The iPhone is a setup helper now: the Apple Watch connects to the Mac
/// itself, and this app hands it the Mac's address (and, once this iPhone is
/// paired, a token of its own). Notifications on the iPhone are opt-in —
/// **Also notify on iPhone**, off by default, so nothing arrives twice — and
/// only then does it hold its own event stream through `CompanionLink`.
///
/// iOS suspends an app soon after it leaves the screen, and a suspended app's
/// connection carries nothing. Background delivery is the Local Push
/// extension's job (see `LocalPushController`, behind an entitlement this
/// build does not carry); the shared event log makes sure an event both
/// receive is shown once.
@MainActor
final class CompanionClient: ObservableObject {
    static let shared = CompanionClient()

    enum ConnectionState: Equatable {
        case unpaired
        case reconnecting
        case connected
        case retrying(seconds: Int, reason: String)
        case unauthorized
        case paused
        /// Paired, with "Also notify on iPhone" off: no stream of its own.
        case helperOnly
    }

    private static let notifyKey = "notifyOnIPhone"

    @Published private(set) var paired: CompanionPairedMac?
    @Published private(set) var state: ConnectionState = .unpaired
    @Published private(set) var events: [CompanionEvent] = []
    @Published private(set) var attention: [CompanionAttentionItem] = []
    /// "Also notify on iPhone". Off by default: the watch gets the events
    /// itself, and the phone would only double them.
    @Published private(set) var notifyOnIPhone: Bool

    private let link = CompanionLink(
        clientKind: CompanionWire.clientApp,
        storage: .appGroup,
        discovery: .bonjour(),
        monitor: NetworkPathMonitor()
    )
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let session = CompanionBridgeClient.makeSession()

    private init() {
        notifyOnIPhone = UserDefaults.standard.bool(forKey: Self.notifyKey)
        // Migrates the first version's pairing and token on first read.
        if let mac = PairingStore.load(), TokenStore.read() != nil {
            paired = mac
            state = notifyOnIPhone ? .paused : .helperOnly
        }
        migrateRecentEvents()
        events = SharedEventLog.load()

        link.onState = { [weak self] state in self?.linkStateChanged(state) }
        link.onEvent = { [weak self] event in self?.receive(event) }
        link.onStatus = { [weak self] status in
            guard let self else { return }
            attention = status.attention
            paired = PairingStore.load() ?? paired
        }
        link.presence = { WatchRelay.shared.presence(appState: Self.appState()) }
    }

    /// The first version kept the recent list in the app's own defaults.
    private func migrateRecentEvents() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: "recentEvents") else { return }
        if let saved = try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data) {
            for event in saved.reversed() { SharedEventLog.record(event) }
        }
        defaults.removeObject(forKey: "recentEvents")
    }

    // MARK: - Pairing

    func pair(host: String, port: UInt16, serviceName: String?, code: String) async throws {
        let body = try await CompanionBridgeClient.pair(
            host: host, port: port, code: code,
            deviceName: UIDevice.current.name, kind: .iphone, session: session
        )
        link.stop()
        TokenStore.save(body.token)
        let mac = CompanionPairedMac(
            macID: body.macID,
            deviceID: body.deviceID,
            macName: body.macName,
            serviceName: serviceName,
            lastHost: host,
            lastPort: port,
            localHostName: body.localHostName
        )
        PairingStore.save(mac)
        paired = mac
        state = notifyOnIPhone ? .reconnecting : .helperOnly
        if notifyOnIPhone {
            await requestNotificationPermission()
            connect()
        }
        LocalPushController.shared.pairingChanged()
    }

    /// Turns the iPhone's own notifications on or off.
    func setNotifyOnIPhone(_ on: Bool) {
        notifyOnIPhone = on
        UserDefaults.standard.set(on, forKey: Self.notifyKey)
        guard paired != nil, state != .unauthorized else { return }
        if on {
            Task { await requestNotificationPermission() }
            state = .reconnecting
            connect()
        } else {
            link.stop()
            state = .helperOnly
        }
    }

    // MARK: - Watch setup

    /// Hands a Mac's address to the watch, without a token: the watch then
    /// asks for the pairing code shown on the Mac.
    func sendAddressToWatch(host: String, port: UInt16, macID: String?, macName: String) throws {
        try WatchRelay.shared.send(CompanionWatchHandoff(
            macID: macID, macName: macName, host: host, port: port, localHostName: nil
        ))
    }

    /// With this iPhone paired: asks the Mac for a token of the watch's own
    /// and hands it over, so the watch connects without a code.
    func pairWatchFromIPhone() async throws {
        guard let mac = PairingStore.load(), let token = TokenStore.read() else {
            throw CompanionLinkError.message("Pair this iPhone first.")
        }
        guard let found = await link.findMac() else {
            throw CompanionLinkError.message("The Mac is not reachable. Is Uncoil running with the bridge on, on the same Wi-Fi?")
        }
        let answer: CompanionPairResponse
        do {
            answer = try await CompanionBridgeClient.requestWatchToken(
                host: found.host, port: found.port,
                credential: CompanionCredential(deviceID: mac.deviceID, token: token),
                deviceName: nil, session: session
            )
        } catch CompanionLinkError.unauthorized {
            state = .unauthorized
            link.stop()
            throw CompanionLinkError.unauthorized
        } catch CompanionLinkError.http(404, _), CompanionLinkError.http(405, _) {
            throw CompanionLinkError.message("Uncoil on this Mac is too old to pair the watch from here. Type the pairing code on the watch instead.")
        }
        try WatchRelay.shared.send(CompanionWatchHandoff(
            macID: answer.macID ?? mac.macID,
            macName: answer.macName,
            host: found.host,
            port: found.port,
            localHostName: answer.localHostName ?? mac.localHostName,
            token: answer.token,
            deviceID: answer.deviceID
        ))
    }

    func unpair() {
        link.stop()
        TokenStore.delete()
        PairingStore.delete()
        paired = nil
        attention = []
        state = .unpaired
        LocalPushController.shared.pairingChanged()
    }

    func clearEvents() {
        SharedEventLog.clear()
        events = []
    }

    private func requestNotificationPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    // MARK: - Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            endBackgroundTask()
            // What the Local Push extension received while the app was away.
            reloadEvents()
            if notifyOnIPhone, paired != nil, state != .connected { connect() }
            link.reportPresence()
            LocalPushController.shared.refresh()
        case .background:
            beginBackgroundTask()
            link.reportPresence()
        default:
            break
        }
    }

    /// A little more time to receive after the app leaves the screen. iOS
    /// decides how much; when it runs out the stream simply stops.
    private func beginBackgroundTask() {
        guard backgroundTask == .invalid, paired != nil, notifyOnIPhone else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "uncoil.stream") { [weak self] in
            Task { @MainActor in self?.pauseForSuspension() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func pauseForSuspension() {
        link.stop()
        if paired != nil, state != .unauthorized { state = notifyOnIPhone ? .paused : .helperOnly }
        endBackgroundTask()
    }

    // MARK: - Connection

    /// Starts the link, or makes a waiting one try again now. A revoked
    /// pairing stays revoked until the user pairs again.
    func connect() {
        guard paired != nil, state != .unauthorized, notifyOnIPhone else { return }
        link.start()
    }

    func reportPresence() {
        link.reportPresence()
    }

    private func linkStateChanged(_ linkState: CompanionLink.State) {
        switch linkState {
        case .idle:
            if paired != nil, state != .unauthorized { state = notifyOnIPhone ? .paused : .helperOnly }
        case .searching:
            state = .reconnecting
        case .connected:
            state = .connected
        case .waiting(let seconds, let reason):
            state = .retrying(seconds: seconds, reason: reason)
        case .revoked:
            state = .unauthorized
        case .unpaired:
            state = .unpaired
        }
    }

    private func reloadEvents() {
        let shared = SharedEventLog.load()
        if shared != events { events = shared }
    }

    private static func appState() -> CompanionAppState {
        switch UIApplication.shared.applicationState {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .unknown
        }
    }

    private func receive(_ event: CompanionEvent) {
        // Posts the notification only if the Local Push extension has not
        // already shown this event.
        EventNotifier.deliver(event)
        reloadEvents()
    }

    /// One line for the status header, shared with the watch.
    var stateText: String {
        switch state {
        case .unpaired: "Not paired"
        case .reconnecting: "Reconnecting…"
        case .connected: "Connected"
        case .retrying(let seconds, _): "Reconnecting… next try in \(seconds) s"
        case .unauthorized: "Pairing revoked on the Mac"
        case .paused: "Paused — open the app to reconnect"
        case .helperOnly: "iPhone notifications off"
        }
    }
}
