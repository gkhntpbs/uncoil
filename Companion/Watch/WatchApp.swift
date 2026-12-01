import SwiftUI
import UserNotifications
import WatchConnectivity
import WatchKit

@main
struct UncoilCompanionWatchApp: App {
    @StateObject private var model = WatchModel.shared
    @StateObject private var autoPair = WatchAutoPairModel(model: WatchModel.shared)
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(model)
                .environmentObject(autoPair)
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}

/// The watch app: it connects to the Mac itself.
///
/// While the app is open — and with **Return to App** set for Uncoil in the
/// watch's settings it stays open — it holds the Mac's event stream over Wi-Fi
/// with plain URLSession, the only networking watchOS gives an ordinary app.
/// Every event plays a haptic, lands in the list, and is posted as a local
/// notification so it is still seen if the app went inactive. When the app
/// comes back to the front it reconnects at once, and the Mac replays what was
/// missed in the meantime (`Last-Event-ID`).
///
/// The iPhone is only a helper: it can hand over the Mac's address, or a
/// token of the watch's own, over WatchConnectivity. Without it, the address is
/// typed here and the pairing code entered on the keypad.
@MainActor
final class WatchModel: NSObject, ObservableObject, WCSessionDelegate, UNUserNotificationCenterDelegate {
    static let shared = WatchModel()

    enum Connection: Equatable {
        case unpaired
        case paused
        case searching
        case connected
        case waiting(seconds: Int, reason: String)
        case revoked
    }

    @Published private(set) var events: [CompanionEvent]
    @Published private(set) var connection: Connection = .unpaired
    @Published private(set) var paired: CompanionPairedMac?
    /// The Mac's address, from the iPhone or typed here — what pairing uses.
    @Published var endpoint: CompanionWatchHandoff?
    /// The one-time Return to App tip.
    @Published var showTip = false
    @Published private(set) var isActive = true
    /// The Mac's attention snapshot, as last read. Kept while disconnected
    /// and shown dimmed: the last known state, not the current one.
    @Published private(set) var status: CompanionStatus?
    /// Every account's usage, as the Mac last reported it. Kept across
    /// launches, so the figures are on screen before the link is back.
    @Published private(set) var usage: CompanionUsageReport?

    private let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: .watch)
    private let session = CompanionBridgeClient.makeSession()
    private var lastHaptic: Date?
    private var appState: CompanionAppState = .watchDirect
    private var statusRefresh: Task<Void, Never>?
    /// How often the attention counts are re-read while the app is on screen.
    /// Answering a request on the Mac sends no event, so without this the
    /// counts would only move with the next one.
    static let statusRefreshInterval: TimeInterval = 30

    override init() {
        events = WatchDefaults.loadEvents()
        endpoint = WatchDefaults.loadEndpoint()
        usage = WatchDefaults.loadUsage()
        super.init()
        if let mac = WatchPairingStore.load(), WatchTokenStore.read() != nil {
            paired = mac
            connection = .paused
        }
        link.onState = { [weak self] state in self?.linkStateChanged(state) }
        link.onEvent = { [weak self] event in self?.receive(event) }
        link.onStatus = { [weak self] status in
            self?.status = status
            self?.paired = WatchPairingStore.load() ?? self?.paired
        }
        link.onUsage = { [weak self] report in
            self?.usage = report
            WatchDefaults.saveUsage(report)
        }
        link.presence = { [weak self] in
            CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil,
                              appState: self?.appState ?? .watchDirect)
        }
        UNUserNotificationCenter.current().delegate = self
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        if paired != nil { link.start() }
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isActive = true
            appState = .watchDirect
            if paired != nil, connection != .revoked { link.wakeOrRefresh() }
            startStatusRefresh()
        case .inactive:
            isActive = false
            appState = .inactive
            // Return to App keeps an inactive app on screen, wrist down:
            // the counts there should still move, so keep refreshing.
        case .background:
            isActive = false
            appState = .background
            statusRefresh?.cancel()
            statusRefresh = nil
        @unknown default:
            break
        }
        link.reportPresence()
    }

    private func startStatusRefresh() {
        guard statusRefresh == nil else { return }
        statusRefresh = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.statusRefreshInterval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                if self.connection == .connected { await self.link.refreshStatus() }
            }
        }
    }

    /// What the attention tiles count, from the Mac's snapshot.
    var attention: WatchAttentionSummary? {
        status.map(WatchAttentionSummary.init)
    }

    /// The Reconnect button: start over now.
    func reconnect() {
        guard paired != nil, connection != .revoked else { return }
        if link.isConnected { link.restart() } else { link.wakeOrRefresh() }
    }

    private func linkStateChanged(_ state: CompanionLink.State) {
        switch state {
        case .idle: connection = paired == nil ? .unpaired : .paused
        case .searching: connection = .searching
        case .connected:
            connection = .connected
            if !WatchDefaults.tipShown { showTip = true }
        case .waiting(let seconds, let reason): connection = .waiting(seconds: seconds, reason: reason)
        case .revoked: connection = .revoked
        case .unpaired: connection = .unpaired
        }
    }

    func dismissTip() {
        WatchDefaults.tipShown = true
        showTip = false
    }

    // MARK: Pairing

    /// Pairs with the six-digit code shown on the Mac.
    func pair(code: String) async throws {
        guard let endpoint else { throw CompanionLinkError.message("Enter the Mac's address first.") }
        let answer = try await CompanionBridgeClient.pair(
            host: endpoint.host, port: endpoint.port, code: code,
            deviceName: WKInterfaceDevice.current().name, kind: .watch, session: session
        )
        adopt(token: answer.token, mac: CompanionPairedMac(
            macID: answer.macID ?? endpoint.macID,
            deviceID: answer.deviceID,
            macName: answer.macName,
            lastHost: endpoint.host,
            lastPort: endpoint.port,
            localHostName: answer.localHostName ?? endpoint.localHostName
        ))
    }

    /// A pairing the Mac allowed after the watch asked from Find Mac.
    func adoptApproval(_ answer: CompanionPairResponse, host: String, port: UInt16) {
        let endpoint = CompanionWatchHandoff(macID: answer.macID, macName: answer.macName, host: host, port: port,
                                             localHostName: answer.localHostName)
        self.endpoint = endpoint
        WatchDefaults.saveEndpoint(endpoint)
        adopt(token: answer.token, mac: CompanionPairedMac(
            macID: answer.macID,
            deviceID: answer.deviceID,
            macName: answer.macName,
            lastHost: host,
            lastPort: port,
            localHostName: answer.localHostName
        ))
    }

    /// An older Mac the scan found: remember its address, then pair with a code.
    func useFoundMac(_ mac: CompanionFoundMac) {
        endpoint = CompanionWatchHandoff(macID: mac.macID, macName: mac.macName, host: mac.host, port: mac.port, localHostName: nil)
        WatchDefaults.saveEndpoint(endpoint)
    }

    /// Addresses worth scanning first: where the Mac was last.
    var scanHints: [String] {
        [paired?.lastHost, endpoint?.host].compactMap { $0 }
    }

    /// A pairing the iPhone asked the Mac for on the watch's behalf.
    private func adopt(handoff: CompanionWatchHandoff) {
        guard let token = handoff.token, let deviceID = handoff.deviceID else { return }
        endpoint = handoff
        WatchDefaults.saveEndpoint(handoff)
        adopt(token: token, mac: CompanionPairedMac(
            macID: handoff.macID,
            deviceID: deviceID,
            macName: handoff.macName,
            lastHost: handoff.host,
            lastPort: handoff.port,
            localHostName: handoff.localHostName
        ))
    }

    private func adopt(token: String, mac: CompanionPairedMac) {
        link.stop()
        WatchTokenStore.save(token)
        WatchPairingStore.save(mac)
        paired = mac
        connection = .searching
        #if DEBUG
        // Simulator automation: no system prompt over the screenshots.
        let ask = !ProcessInfo.processInfo.arguments.contains("-uncoil-no-notification-prompt")
        #else
        let ask = true
        #endif
        if ask { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } }
        link.start()
    }

    func setManualEndpoint(host: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        endpoint = CompanionWatchHandoff(macID: nil, macName: trimmed, host: trimmed, port: port, localHostName: nil)
        WatchDefaults.saveEndpoint(endpoint)
    }

    func unpair() {
        link.stop()
        WatchTokenStore.delete()
        WatchPairingStore.delete()
        paired = nil
        connection = .unpaired
        status = nil
        usage = nil
        WatchDefaults.saveUsage(nil)
    }

    func clearEvents() {
        events = []
        WatchDefaults.saveEvents(events)
    }

    // MARK: Events

    private func receive(_ event: CompanionEvent) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.insert(event, at: 0)
        events.sort { $0.ts > $1.ts }
        if events.count > WatchDefaults.maxEvents { events.removeLast(events.count - WatchDefaults.maxEvents) }
        WatchDefaults.saveEvents(events)
        playHaptic(for: event.kind)
        postNotification(event)
    }

    /// One haptic per burst: a reconnect that replays several missed events
    /// taps once, not ten times.
    private func playHaptic(for kind: CompanionEventKind) {
        let now = Date()
        if let lastHaptic, now.timeIntervalSince(lastHaptic) < 2 { return }
        lastHaptic = now
        let type: WKHapticType
        switch kind {
        case .permission, .input, .problem, .test, .unknown: type = .notification
        case .turnDone: type = .success
        case .backgroundWait: type = .directionUp
        }
        WKInterfaceDevice.current().play(type)
    }

    /// A local notification from the watch itself, so an event is seen even
    /// when the app went inactive with the wrist down.
    private func postNotification(_ event: CompanionEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.kind.headline
        content.body = event.detailLine
        content.sound = .default
        content.threadIdentifier = event.projectName ?? "uncoil"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil))
    }

    // MARK: UNUserNotificationCenterDelegate

    /// While the app is on screen the haptic and the list already say it; the
    /// notification only goes to Notification Center. Otherwise it shows.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in
            completionHandler(self.isActive ? [.list] : [.banner, .sound, .list])
        }
    }

    // MARK: WCSessionDelegate

    private func apply(context: [String: Any]) {
        guard let data = context[CompanionWatchHandoff.endpointKey] as? Data,
              let handoff = try? JSONDecoder().decode(CompanionWatchHandoff.self, from: data) else { return }
        endpoint = handoff
        WatchDefaults.saveEndpoint(handoff)
    }

    nonisolated private static func pairing(from payload: [String: Any]) -> CompanionWatchHandoff? {
        guard let data = payload[CompanionWatchHandoff.pairingKey] as? Data else { return nil }
        return try? JSONDecoder().decode(CompanionWatchHandoff.self, from: data)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        Task { @MainActor in self.apply(context: context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(context: applicationContext) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let handoff = Self.pairing(from: message) else { return }
        Task { @MainActor in self.adopt(handoff: handoff) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let handoff = Self.pairing(from: userInfo) else { return }
        Task { @MainActor in self.adopt(handoff: handoff) }
    }

    // MARK: Text

    /// The one word the header shows next to the status dot; nil when all is
    /// well, so a healthy screen spends no space on it.
    var stateWord: String? {
        switch connection {
        case .connected: nil
        case .unpaired: "Unpaired"
        case .paused: "Paused"
        case .searching: "Connecting"
        case .waiting: "Offline"
        case .revoked: "Revoked"
        }
    }

    var stateText: String {
        switch connection {
        case .unpaired: "Not paired"
        case .paused: "Paused"
        case .searching: "Reconnecting…"
        case .connected: "Connected"
        case .waiting(let seconds, _): "Offline. Next try in \(seconds) s"
        case .revoked: "Pairing revoked on the Mac"
        }
    }
}

/// The attention tiles' counts, from `/v1/status`.
///
/// Three disjoint groups: a permission request waiting, a finished turn
/// nobody has looked at on the Mac yet ("done"), and the rest of the sessions
/// waiting for a message ("input"). A Mac that predates the done list leaves
/// `done` nil and every waiting session under input.
struct WatchAttentionSummary: Equatable {
    var permission: Int
    var input: Int
    var done: Int?
    var background: Int

    init(permission: Int, input: Int, done: Int?, background: Int) {
        self.permission = permission
        self.input = input
        self.done = done
        self.background = background
    }

    init(_ status: CompanionStatus) {
        let done = Set(status.doneSessionIDs ?? [])
        permission = status.attention.filter { $0.kind == .permission }.count
        input = status.attention.filter { $0.kind == .input && !done.contains($0.sessionID) }.count
        background = status.attention.filter { $0.kind == .backgroundWait }.count
        self.done = status.doneSessionIDs.map { _ in done.count }
    }

    var total: Int { permission + input + (done ?? 0) }
}
