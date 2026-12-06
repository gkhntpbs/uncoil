import SwiftUI
import UserNotifications
import WatchConnectivity
import WatchKit
import WidgetKit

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
                .onOpenURL { model.open($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
        .backgroundTask(.appRefresh) { _ in
            await WatchModel.shared.backgroundRefresh()
        }
    }
}

/// The watch app: it connects to the Mac itself.
///
/// It talks to the Mac over Wi-Fi with plain URLSession, the only networking
/// watchOS gives an ordinary app: an event stream while the app is on screen,
/// one short poll at a time otherwise (`CompanionTransportPlanner`). With
/// **In Background: Smart** (the default) an extended runtime session keeps
/// it polling with the wrist down while agents work on the Mac
/// (`WatchBackgroundRuntime`); a background refresh task checks about every
/// 15 minutes otherwise.
///
/// An event that arrives with the app on screen comes up as a full-screen
/// card (`alerts`); one that arrives with the app in the background is a
/// local notification, which watchOS shows as its own full notification.
/// When the app comes back to the front it reconnects at once if needed, and
/// the Mac replays what was missed in the meantime (`Last-Event-ID`).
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
    /// The Return to App tip, on screen. Shown by itself once ever — at the
    /// first connection after install — and from Settings whenever asked.
    @Published var showTip = false
    /// A usage refresh asked for from the Limits page.
    @Published private(set) var usageRefresh = CompanionRefreshProgress()
    /// What became of the last answer or reply, per session.
    @Published private(set) var feedback: [String: CompanionActionFeedback] = [:]
    /// A permission request whose notification's Allow was tapped: the app
    /// opened, and asks once more before allowing — that request, by its
    /// handle, never whatever is pending in the session by then.
    @Published var confirmAllow: CompanionPermissionTarget?
    @Published private(set) var isActive = true
    /// Events waiting to be shown full screen.
    @Published private(set) var alerts = CompanionAlertQueue()
    /// The permission request each alert's event was about, bound once, when
    /// it arrived — the card's Allow and Deny answer that one and no other.
    @Published private(set) var alertTargets: [String: CompanionPermissionTarget] = [:]
    /// A page the home screen should turn to (an alert's Open).
    @Published var requestedPage: WatchHomeView.Page?
    /// Settings › Home Screen.
    @Published private(set) var homeLayout: CompanionWatchHomeLayout
    /// Settings › Connection Log — its own object, so a log line redraws
    /// the log screen and nothing else.
    let logStore = WatchLogStore()
    /// Settings › In Background.
    @Published private(set) var backgroundMode: CompanionBackgroundMode
    /// Settings › Complications › Hide Names.
    @Published private(set) var hideNamesInWidgets: Bool
    private var widgetPolicy = WatchDefaults.loadWidgetPolicy()
    private var widgetWritten: CompanionWidgetSnapshot?
    /// Until when watchOS keeps the app running in the background; nil when
    /// no session runs.
    @Published private(set) var backgroundUntil: Date?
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
    private var phase: ScenePhase = .active
    private let background = WatchBackgroundRuntime()
    private var statusRefresh: Task<Void, Never>?
    private var refreshTicker: Task<Void, Never>?
    private var batterySampler: Task<Void, Never>?
    /// Settings › Send Log to Mac: what became of the last upload.
    @Published private(set) var logUpload: String?
    /// How often the attention counts are re-read while the app is on screen.
    /// Answering a request on the Mac sends no event, so without this the
    /// counts would only move with the next one.
    static let statusRefreshInterval: TimeInterval = 30
    /// Events older than this when they arrive play no haptic.
    static let hapticFreshness: TimeInterval = 2 * 60

    override init() {
        events = WatchDefaults.loadEvents()
        endpoint = WatchDefaults.loadEndpoint()
        usage = WatchDefaults.loadUsage()
        homeLayout = WatchDefaults.homeLayout.load()
        backgroundMode = WatchDefaults.backgroundMode
        hideNamesInWidgets = WatchDefaults.hideNamesInWidgets
        super.init()
        link.onLog = { [weak self] line in self?.log(line) }
        link.diagnosticsContext = { [weak self] in self?.diagnosticsLine() }
        // No Bonjour on the watch: it reads its own subnet, and when no
        // remembered address answers it asks the subnet for the Mac's id.
        link.currentNetwork = { CompanionInterfaces.networkKey() }
        link.rescan = { macID in await Self.scan(for: macID) }
        // A stream only while the app is on screen; polls otherwise, one
        // request each. Presence rides on the polls.
        link.adaptiveTransport = true
        link.presenceRepeats = false
        link.lowPower = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        background.onLog = { [weak self] line in self?.log(line) }
        background.onChange = { [weak self] in
            guard let self else { return }
            self.backgroundUntil = self.background.expiresAt
        }
        log("app launched")
        if let mac = WatchPairingStore.load(), WatchTokenStore.read() != nil {
            paired = mac
            connection = .paused
        }
        link.onState = { [weak self] state in self?.linkStateChanged(state) }
        link.onEvent = { [weak self] event in self?.receive(event) }
        link.onStatus = { [weak self] status in
            guard let self else { return }
            self.noteActivity(status)
            // Every read carries a new clock; only a snapshot that would
            // show differently is published, so nothing redraws for nothing.
            if self.status?.shownPart != status.shownPart { self.status = status }
            let pairing = WatchPairingStore.load() ?? self.paired
            if pairing != self.paired { self.paired = pairing }
            self.updateWidget()
        }
        link.onUsage = { [weak self] report in
            guard let self else { return }
            let changed = self.usage.map(CompanionUsageProjection.init) != CompanionUsageProjection(report)
            self.usage = report
            self.pruneLayout(report)
            self.usageRefresh.received(report)
            // Written to the watch's storage only when it would show
            // differently.
            if changed { WatchDefaults.saveUsage(report) }
            self.updateWidget()
        }
        link.presence = { [weak self] in
            CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil,
                              appState: self?.appState ?? .watchDirect)
        }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories([Self.permissionCategory])
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        if paired != nil { link.start() }
        startBatterySampler()
        #if DEBUG
        if let hidden = WatchAutomation.hiddenAccounts {
            homeLayout.hiddenAccountIDs = Set(hidden)
            WatchDefaults.homeLayout.save(homeLayout)
        }
        if WatchAutomation.alertDemo {
            let now = Date()
            alerts.push(CompanionEvent(id: "demo-done", ts: now.addingTimeInterval(-90), kind: .turnDone,
                                       projectName: "api", sessionTitle: "Tests", sessionID: "demo-1"))
            alerts.push(CompanionEvent(id: "demo-input", ts: now.addingTimeInterval(-40), kind: .input,
                                       projectName: "uncoil", sessionTitle: "Watch", sessionID: "demo-2"))
            alerts.push(CompanionEvent(id: "demo-permission", ts: now, kind: .permission, projectName: "uncoil",
                                       sessionTitle: "Release notes for the next edge build", sessionID: "demo-3"))
        }
        #endif
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase != self.phase { log("app \(Self.describe(phase))") }
        logStore.save()
        defer { updateWidget() }
        self.phase = phase
        switch phase {
        case .active:
            isActive = true
            appState = .watchDirect
            link.setTransportState(.active)
            if paired != nil, connection != .revoked { link.wakeOrRefresh() }
            startStatusRefresh()
            updateBackgroundRuntime()
        case .inactive:
            isActive = false
            appState = .inactive
            // Return to App keeps an inactive app on screen, wrist down:
            // polls keep the counts moving without a stream to hold.
            link.setTransportState(.inactive)
        case .background:
            isActive = false
            appState = .background
            link.setTransportState(.background)
            scheduleBackgroundRefresh()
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
                // A Mac that sends status frames, or answers polls, keeps
                // the counts current itself: nothing to re-read.
                let caps = self.link.capabilities
                if caps.contains(CompanionWire.capabilityStatusFrames) || caps.contains(CompanionWire.capabilityPoll) {
                    self.statusRefresh = nil
                    return
                }
                if self.connection == .connected { await self.link.refreshStatus() }
            }
        }
    }

    private static func describe(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive (screen dimmed or covered)"
        case .background: "in the background"
        @unknown default: "in an unknown state"
        }
    }

    // MARK: Background time

    /// Starts, renews or ends the background session for the current state.
    private func updateBackgroundRuntime() {
        background.update(mode: backgroundMode, paired: paired != nil && connection != .revoked,
                          active: phase == .active, macBusyAt: macBusyAt,
                          unreachableSince: connection == .connected ? nil : unreachableSince)
        backgroundUntil = background.expiresAt
    }

    func setBackgroundMode(_ mode: CompanionBackgroundMode) {
        backgroundMode = mode
        WatchDefaults.backgroundMode = mode
        log("in background: \(mode.title)")
        updateBackgroundRuntime()
    }

    /// When the Mac was last busy: agents working or a permission waiting,
    /// as the latest snapshot says, or as the Mac itself remembers.
    private var macBusyAt: Date?
    /// When the Mac stopped answering; nil while connected.
    private var unreachableSince: Date?

    private func noteActivity(_ status: CompanionStatus) {
        let wasBusy = macBusyAt.map { Date().timeIntervalSince($0) < CompanionBackgroundRuntimePlanner.busyWindow } ?? false
        if (status.activity?.runningSessions ?? 0) > 0 || status.pendingPermissions > 0 {
            macBusyAt = Date()
        } else if let reported = status.activity?.lastActiveAt {
            // The Mac's clock: close enough for a ten-minute window.
            macBusyAt = max(macBusyAt ?? reported, reported)
        }
        let isBusy = macBusyAt.map { Date().timeIntervalSince($0) < CompanionBackgroundRuntimePlanner.busyWindow } ?? false
        if isBusy != wasBusy { updateBackgroundRuntime() }
    }

    // MARK: Background refresh

    /// One poll from a background refresh task (about every 15 minutes,
    /// more often with a complication on the face): new events become
    /// notifications, the counts and the complication catch up.
    func backgroundRefresh() async {
        log("background refresh")
        if paired != nil, connection != .revoked {
            if connection == .connected { link.wake() } else { await link.pollNow() }
        }
        updateBackgroundRuntime()
        updateWidget()
        scheduleBackgroundRefresh()
    }

    // MARK: Complications

    func setHideNamesInWidgets(_ on: Bool) {
        hideNamesInWidgets = on
        WatchDefaults.hideNamesInWidgets = on
        updateWidget()
    }

    /// Writes what the complications show into the App Group and reloads
    /// them when `CompanionWidgetReloadPolicy` allows. Nothing is written
    /// for an unpaired watch, and hidden accounts never reach the file.
    func updateWidget(now: Date = Date()) {
        guard let file = CompanionWidgetSnapshot.containerFile() else { return }
        guard paired != nil else {
            if widgetWritten != nil || FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.removeItem(at: file)
                widgetWritten = nil
                WidgetCenter.shared.reloadTimelines(ofKind: CompanionWidgetSnapshot.widgetKind)
            }
            return
        }
        let snapshot = CompanionWidgetSnapshotBuilder.build(
            usage: usage, status: status, layout: homeLayout, hideNames: hideNamesInWidgets,
            macReachable: connection == .connected, now: now
        )
        // Only the figures' age moved: no need to rewrite more than every
        // five minutes.
        if let written = widgetWritten, written.rendered == snapshot.rendered,
           now.timeIntervalSince(written.generatedAt) < 5 * 60 { return }
        do {
            try snapshot.write(to: file)
            widgetWritten = snapshot
        } catch {
            return log("complication: could not write the snapshot: \(error.localizedDescription)")
        }
        if widgetPolicy.shouldReload(snapshot, appActive: phase == .active, now: now) {
            WatchDefaults.saveWidgetPolicy(widgetPolicy)
            WidgetCenter.shared.reloadTimelines(ofKind: CompanionWidgetSnapshot.widgetKind)
        }
    }

    /// A complication was tapped: `uncoil-watch://limits` or `://events`.
    func open(_ url: URL) {
        switch url.host {
        case "events": requestedPage = .events
        case "limits": requestedPage = .usage
        default: break
        }
    }

    /// Asks watchOS for the next refresh, about 15 minutes out.
    func scheduleBackgroundRefresh() {
        guard paired != nil else { return }
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: Date().addingTimeInterval(Self.refreshInterval), userInfo: nil
        ) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.log("background refresh not scheduled: \(error.localizedDescription)") }
        }
    }

    static let refreshInterval: TimeInterval = 15 * 60

    // MARK: Connection log

    func log(_ line: String) {
        logStore.append(line)
    }

    /// "inactive, Wi-Fi yes, battery 71%" — appended to a disconnect line.
    func diagnosticsLine() -> String {
        let wifi = CompanionInterfaces.ipv4().contains { $0.name == "en0" }
        return "\(Self.shortName(phase)), Wi-Fi \(wifi ? "yes" : "no"), \(batteryText())"
    }

    private func batteryText() -> String {
        let level = WKInterfaceDevice.current().batteryLevel
        return level < 0 ? "battery unknown" : "battery \(Int((level * 100).rounded()))%"
    }

    private static func shortName(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    /// One battery line every ten minutes while the process runs — what a
    /// battery comparison between builds is read from.
    private func startBatterySampler() {
        batterySampler?.cancel()
        batterySampler = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.log("sample: \(self.diagnosticsLine())")
                try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
            }
        }
    }

    /// Settings › Send Log to Mac: uploads this log to the Mac, which
    /// appends it to `companion-watch.log`. Only on the user's tap.
    func sendLogToMac() {
        guard offers(CompanionWire.capabilityDiagnostics) else {
            logUpload = "This Mac cannot receive logs. Update Uncoil on the Mac."
            return
        }
        logUpload = "Sending…"
        let formatter = ISO8601DateFormatter()
        let text = logStore.log.entries.map { "\(formatter.string(from: $0.at)) \($0.text)" }.joined(separator: "\n")
        Task {
            do {
                let outcome = try await link.perform { host, port, credential, session in
                    try await CompanionBridgeClient.sendDiagnostics(String(text.suffix(40_000)), host: host, port: port,
                                                                   credential: credential, session: session)
                }
                switch outcome {
                case .accepted: logUpload = "Sent. On the Mac: Logs › companion-watch.log"
                case .refused(_, let message, _): logUpload = message
                }
            } catch {
                logUpload = CompanionBridgeClient.describe(error)
            }
        }
    }

    func clearConnectionLog() {
        logStore.clear()
    }

    // MARK: Home layout

    func setAccountVisible(_ id: String, _ visible: Bool) {
        homeLayout.setVisible(id, visible)
        WatchDefaults.homeLayout.save(homeLayout)
        updateWidget()
    }

    func setShowAttention(_ on: Bool) {
        homeLayout.showAttention = on
        WatchDefaults.homeLayout.save(homeLayout)
    }

    func setShowLatestEvent(_ on: Bool) {
        homeLayout.showLatestEvent = on
        WatchDefaults.homeLayout.save(homeLayout)
    }

    private func pruneLayout(_ report: CompanionUsageReport) {
        var next = homeLayout
        next.prune(keeping: report.accounts)
        guard next != homeLayout else { return }
        homeLayout = next
        WatchDefaults.homeLayout.save(next)
    }

    // MARK: Alerts

    func dismissAlert() {
        alerts.dismissCurrent()
        trimAlertTargets()
    }

    func dismissAllAlerts() {
        alerts.removeAll()
        trimAlertTargets()
    }

    private func trimAlertTargets() {
        let queued = Set(alerts.events.map(\.id))
        alertTargets = alertTargets.filter { queued.contains($0.key) }
    }

    /// An alert's Open: the events page, where what is waiting is listed.
    func openFromAlert() {
        alerts.removeAll()
        trimAlertTargets()
        requestedPage = .events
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
        defer { updateWidget() }
        switch state {
        case .idle: connection = paired == nil ? .unpaired : .paused
        case .searching: connection = .searching
        case .connected:
            connection = .connected
            unreachableSince = nil
            updateBackgroundRuntime()
            // Claimed — and saved — before it is shown: however the sheet is
            // then closed, it does not come back on the next connection.
            if WatchDefaults.returnTip.claim() { showTip = true }
        case .waiting(let seconds, let reason):
            connection = .waiting(seconds: seconds, reason: reason)
            if unreachableSince == nil { unreachableSince = Date() }
            updateBackgroundRuntime()
        case .revoked:
            connection = .revoked
            // Nothing left to stay connected to.
            updateBackgroundRuntime()
        case .unpaired: connection = .unpaired
        }
    }

    func dismissTip() {
        showTip = false
    }

    /// Settings › How to keep Uncoil on screen.
    func openTip() {
        showTip = true
    }

    // MARK: Actions

    /// The Mac lists what this watch may do in `/v1/status`.
    func offers(_ capability: String) -> Bool {
        status?.capabilities.contains(capability) == true
    }

    /// Limits › Refresh: asks the Mac to read every account again. The
    /// figures arrive on the stream; until then the page shows progress.
    func refreshUsageNow() {
        guard !usageRefresh.isBusy, connection == .connected else { return }
        usageRefresh.requested()
        startRefreshTicker()
        Task {
            do {
                let outcome = try await link.perform { host, port, credential, session in
                    try await CompanionBridgeClient.refreshUsage(host: host, port: port, credential: credential, session: session)
                }
                usageRefresh.answered(outcome, now: Date())
            } catch {
                usageRefresh.failed(CompanionBridgeClient.describe(error), now: Date())
            }
        }
    }

    private func startRefreshTicker() {
        refreshTicker?.cancel()
        refreshTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.usageRefresh.tick(now: Date())
                if self.usageRefresh.phase == .idle { return }
            }
        }
    }

    /// The attention item for a session, as the Mac last listed it.
    func pending(_ sessionID: String) -> CompanionAttentionItem? {
        status?.attention.first { $0.sessionID == sessionID }
    }

    /// Allows or denies exactly the request that was shown, by the handle
    /// it was shown with. If that request was answered at the Mac or
    /// withdrawn, the Mac says so (404) and nothing is answered — even when
    /// the same session has asked something new since.
    func answer(_ target: CompanionPermissionTarget, decision: CompanionPermissionDecision) async {
        let sessionID = target.sessionID
        feedback[sessionID] = .working
        do {
            let outcome = try await link.perform { host, port, credential, session in
                try await CompanionBridgeClient.answerPermission(
                    requestID: target.requestID, decision: decision, host: host, port: port,
                    credential: credential, session: session)
            }
            feedback[sessionID] = .permission(outcome, decision: decision)
            if case .accepted = outcome { WKInterfaceDevice.current().play(.success) }
        } catch {
            feedback[sessionID] = .failed(CompanionBridgeClient.describe(error))
        }
        await link.refreshStatus()
    }

    /// Sends one of the Mac's preset replies to a session waiting for input.
    func reply(sessionID: String, preset: CompanionQuickReplyPreset) async {
        feedback[sessionID] = .working
        do {
            let outcome = try await link.perform { host, port, credential, session in
                try await CompanionBridgeClient.sendReply(
                    sessionID: sessionID, presetID: preset.id, host: host, port: port,
                    credential: credential, session: session)
            }
            feedback[sessionID] = .reply(outcome, text: preset.text)
            if case .accepted = outcome { WKInterfaceDevice.current().play(.success) }
        } catch {
            feedback[sessionID] = .failed(CompanionBridgeClient.describe(error))
        }
        await link.refreshStatus()
    }

    func clearFeedback(_ sessionID: String) {
        feedback[sessionID] = nil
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
        [paired?.lastHost, endpoint?.host].compactMap { $0 } + (paired?.knownHosts ?? [])
    }

    /// Asks the subnet for the paired Mac and stops at the first answer
    /// with its id.
    private static func scan(for macID: String) async -> (host: String, port: UInt16)? {
        let mac = WatchPairingStore.load()
        let hints = ([mac?.lastHost].compactMap { $0 } + (mac?.knownHosts ?? []))
        let plan = CompanionScanPlan.forInterfaces(CompanionInterfaces.ipv4().filter { $0.name == "en0" }, hints: hints)
        guard !plan.hosts.isEmpty else { return nil }
        let session = CompanionScanner.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let scanner = CompanionScanner.live(plan: plan, session: session)
        scanner.stopWhen = { $0.macID == macID }
        let found = await scanner.run()
        return found.first { $0.macID == macID }.map { ($0.host, $0.port) }
    }

    /// Settings › Find Mac Again: try every address now, then the subnet.
    func findMacAgain() {
        guard paired != nil, connection != .revoked else { return }
        log("find Mac again")
        link.rescanNow()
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
        log("paired with \(mac.macName)")
        link.start()
        updateBackgroundRuntime()
    }

    func setManualEndpoint(host: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        endpoint = CompanionWatchHandoff(macID: nil, macName: trimmed, host: trimmed, port: port, localHostName: nil)
        WatchDefaults.saveEndpoint(endpoint)
    }

    func unpair() {
        log("unpaired")
        link.stop()
        WatchTokenStore.delete()
        WatchPairingStore.delete()
        paired = nil
        connection = .unpaired
        status = nil
        usage = nil
        alerts.removeAll()
        WatchDefaults.saveUsage(nil)
        updateBackgroundRuntime()
        updateWidget()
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
        // Replayed after a gap, an old event is listed and notified, but
        // does not tap the wrist as if it had just happened.
        if Date().timeIntervalSince(event.ts) < Self.hapticFreshness { playHaptic(for: event.kind) }
        // On screen (even dimmed, with Return to App): a full-screen card.
        // In the background the notification below is what is seen.
        if phase != .background { alerts.push(event) }
        guard event.kind == .permission, let sessionID = event.sessionID else {
            return postNotification(event, target: nil)
        }
        // Bound at display time: the handle the Mac lists for this session
        // right after the event, carried by the notification itself.
        Task { [weak self] in
            guard let self else { return }
            await self.link.refreshStatus()
            let target = self.offers(CompanionWire.capabilityPermissions)
                ? self.pending(sessionID).flatMap(CompanionPermissionTarget.init(item:))
                : nil
            // The card answers the same request the notification does.
            if let target { self.alertTargets[event.id] = target }
            self.postNotification(event, target: target)
        }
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
    private func postNotification(_ event: CompanionEvent, target: CompanionPermissionTarget?) {
        let content = UNMutableNotificationContent()
        content.title = event.kind.headline
        content.body = event.detailLine
        content.sound = .default
        content.threadIdentifier = event.projectName ?? "uncoil"
        if let target {
            content.userInfo = target.userInfo
        } else if let sessionID = event.sessionID {
            content.userInfo = [CompanionPermissionTarget.sessionKey: sessionID]
        }
        // Allow and Deny on the notification only for a request this watch
        // may answer, bound to its handle; the Mac checks again when an
        // answer comes.
        if target != nil {
            content.categoryIdentifier = Self.permissionCategory.identifier
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil))
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Asked only while the app is in the foreground. The full-screen card
    /// already shows the event there, so the system's small banner is never
    /// added on top: active, the card and the haptic say it; inactive (wrist
    /// down with Return to App), the sound and haptic do, and the card is
    /// there when the wrist comes up. In the background watchOS shows the
    /// notification itself, full screen, without asking.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in
            completionHandler(Self.presentation(for: self.phase))
        }
    }

    static func presentation(for phase: ScenePhase) -> UNNotificationPresentationOptions {
        switch phase {
        case .active: [.list]
        case .inactive: [.sound, .list]
        default: [.banner, .sound, .list]
        }
    }

    static let allowAction = "uncoil.allow"
    static let denyAction = "uncoil.deny"

    /// Allow opens the app and asks once more there; Deny answers at once.
    static let permissionCategory = UNNotificationCategory(
        identifier: "uncoil.permission",
        actions: [
            UNNotificationAction(identifier: allowAction, title: "Allow…", options: [.foreground]),
            UNNotificationAction(identifier: denyAction, title: "Deny", options: [.destructive]),
        ],
        intentIdentifiers: []
    )

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let target = CompanionPermissionTarget(userInfo: response.notification.request.content.userInfo)
        let eventID = response.notification.request.identifier
        Task { @MainActor in
            defer { completionHandler() }
            // The notification itself was tapped: the app opens on its card,
            // with the answers it offers.
            if action == UNNotificationDefaultActionIdentifier,
               let event = self.events.first(where: { $0.id == eventID }) {
                if let target { self.alertTargets[event.id] = target }
                self.alerts.push(event)
            }
            guard let target else { return }
            switch action {
            case Self.denyAction:
                if self.connection != .connected { self.link.wakeOrRefresh() }
                await self.answer(target, decision: .deny)
            case Self.allowAction:
                self.confirmAllow = target
            default:
                break
            }
        }
    }

    // MARK: WCSessionDelegate

    private func apply(context: [String: Any]) {
        guard let data = context[CompanionWatchHandoff.endpointKey] as? Data,
              let handoff = try? JSONDecoder().decode(CompanionWatchHandoff.self, from: data) else { return }
        endpoint = handoff
        WatchDefaults.saveEndpoint(handoff)
        // The iPhone knows where the paired Mac is now: a hint for the link,
        // never a reason to trust that address without its id.
        if var mac = WatchPairingStore.load(), let id = mac.macID, id == handoff.macID,
           !mac.knownHosts.contains(handoff.host), mac.lastHost != handoff.host {
            mac.knownHosts = CompanionReconnectPlanner.mergedHosts(mac.knownHosts, adding: [handoff.host])
            WatchPairingStore.save(mac)
            paired = mac
            log("the iPhone says the Mac is at \(handoff.host)")
            link.wake()
        }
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

/// The connection log, apart from the model: appending a line publishes to
/// the log screen only, and the log is written to storage at most once a
/// minute (and whenever the app changes state), not after every line.
@MainActor
final class WatchLogStore: ObservableObject {
    @Published private(set) var log: CompanionConnectionLog
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    static let saveInterval: TimeInterval = 60

    init() {
        log = WatchDefaults.loadConnectionLog()
    }

    func append(_ line: String) {
        log.append(line)
        dirty = true
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.saveInterval * 1_000_000_000))
            self?.saveTask = nil
            self?.save()
        }
    }

    func save() {
        guard dirty else { return }
        dirty = false
        WatchDefaults.saveConnectionLog(log)
    }

    func clear() {
        log.removeAll()
        dirty = true
        save()
    }
}
