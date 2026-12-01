import Foundation
import SwiftUI
import UIKit
import UserNotifications

enum CompanionClientError: LocalizedError {
    case message(String)
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .http(let status, let detail): detail ?? "The Mac answered with HTTP \(status)."
        }
    }
}

/// The app's side of the bridge: pairing, the recent list, the hand-off to the
/// watch, and — through `MacLink` — the event stream while the app is open.
///
/// iOS suspends an app soon after it leaves the screen, and a suspended app's
/// connection carries nothing. Background delivery is the Local Push
/// extension's job (see `LocalPushController`); this foreground stream keeps
/// working with or without it, and the shared event log makes sure an event
/// both receive is shown once.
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
    }

    @Published private(set) var paired: CompanionPairedMac?
    @Published private(set) var state: ConnectionState = .unpaired
    @Published private(set) var events: [CompanionEvent] = []
    @Published private(set) var attention: [CompanionAttentionItem] = []

    private let link = MacLink(clientKind: CompanionWire.clientApp)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)

        // Migrates the first version's pairing and token on first read.
        if let mac = PairingStore.load(), TokenStore.read() != nil {
            paired = mac
            state = .paused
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
        guard let base = MacLocator.baseURL(host: host, port: port) else {
            throw CompanionClientError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/pair"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(CompanionPairRequest(
            code: code.filter(\.isNumber),
            deviceName: UIDevice.current.name
        ))
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            throw CompanionClientError.http(status, detail.map { Self.pairingMessage(status: status, server: $0) })
        }
        let body = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: data)
        let macID = body.macID ?? (response as? HTTPURLResponse)?.value(forHTTPHeaderField: CompanionWire.macIDHeader)
        link.stop()
        TokenStore.save(body.token)
        let mac = CompanionPairedMac(
            macID: macID,
            deviceID: body.deviceID,
            macName: body.macName,
            serviceName: serviceName,
            lastHost: host,
            lastPort: port,
            localHostName: body.localHostName
        )
        PairingStore.save(mac)
        paired = mac
        state = .reconnecting
        await requestNotificationPermission()
        connect()
        LocalPushController.shared.pairingChanged()
    }

    private static func pairingMessage(status: Int, server: String) -> String {
        switch status {
        case 403: "Wrong code. Check the code shown on the Mac."
        case 409: "Pairing is not open on the Mac. Show a pairing code in Uncoil › Settings › Watch & iPhone."
        case 410: "The code expired. Show a new one on the Mac."
        case 429: "Too many tries. Wait a minute, then try again."
        default: server
        }
    }

    func unpair() {
        link.stop()
        TokenStore.delete()
        PairingStore.delete()
        paired = nil
        attention = []
        state = .unpaired
        WatchRelay.shared.sendState(self)
        LocalPushController.shared.pairingChanged()
    }

    func clearEvents() {
        SharedEventLog.clear()
        events = []
        WatchRelay.shared.sendState(self)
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
            if paired != nil, state != .connected { connect() }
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
        guard backgroundTask == .invalid, paired != nil else { return }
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
        if paired != nil, state != .unauthorized { state = .paused }
        endBackgroundTask()
    }

    // MARK: - Connection

    /// Starts the link, or makes a waiting one try again now. A revoked
    /// pairing stays revoked until the user pairs again.
    func connect() {
        guard paired != nil, state != .unauthorized else { return }
        link.start()
    }

    func reportPresence() {
        link.reportPresence()
    }

    private func linkStateChanged(_ linkState: MacLink.State) {
        switch linkState {
        case .idle:
            if paired != nil, state != .unauthorized { state = .paused }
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
        WatchRelay.shared.sendState(self)
    }

    private func reloadEvents() {
        let shared = SharedEventLog.load()
        if shared != events {
            events = shared
            WatchRelay.shared.sendState(self)
        }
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
        WatchRelay.shared.forward(event)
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
        }
    }
}
