import Foundation

/// Something an event stream is written to: a live connection, or a fake in
/// the tests.
@MainActor
protocol CompanionStreamClient: AnyObject {
    func write(_ data: Data)
    func close()
}

/// The Mac end of the Watch & iPhone companion.
///
/// Owns the pairing window, the paired devices and the event streams, and
/// decides every request. The socket side (`CompanionListener`) only moves
/// bytes: it hands this class parsed requests and asks what to do with them,
/// so the whole policy — who is let in, what they see — is exercised by the
/// unit suite without a socket.
///
/// It is a separate, narrower surface than the control plane. Nothing here
/// reaches `control.sock`, a PTY or an MCP tool: a paired device can read the
/// attention snapshot and the usage figures, listen to events, and ask for a
/// usage refresh. Answering a permission request and sending a preset reply
/// are routes of their own (`CompanionActions.swift`), each off until the
/// user turns it on and grants the device, and each reaching a session only
/// through the closures the app wires in.
@MainActor
final class CompanionBridge: ObservableObject {
    enum RunState: Equatable {
        case off
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    /// What the socket side should do with a request.
    enum Route: Equatable {
        case respond(CompanionHTTPResponse)
        /// Answer with an event stream for this device, replaying after the id.
        /// `client` is which client on the phone asked (`CompanionWire.clientApp`
        /// or `clientPushProvider`).
        case stream(deviceID: UUID, lastEventID: String?, client: String)
    }

    static let shared = CompanionBridge(
        devices: CompanionDeviceStore(directory: ProjectStore.defaultDirectory()),
        identity: CompanionIdentityStore(directory: ProjectStore.defaultDirectory())
    )

    static let heartbeatInterval: TimeInterval = 15
    static let ringCapacity = 50
    static let maxStreams = 8
    /// One stream for the iPhone app and one for its Local Push extension (a
    /// watch only ever opens one). A new stream from the same client replaces
    /// its older one rather than counting against this.
    static let maxStreamsPerDevice = 2
    /// Watch tokens one iPhone may ask for per minute.
    static let watchTokenLimit = 5
    /// Approval requests one address may make per minute.
    static let pairRequestLimit = 3
    /// Approval requests from every address together, per minute.
    static let pairRequestGlobalLimit = 10
    /// The shortest gap between two `usage` events on the streams.
    static let usagePushInterval: TimeInterval = 20
    /// The same for a watch's stream, which compares what it would show
    /// rather than the bytes: a watch on battery needs no twenty-second
    /// updates of figures that look the same.
    static let watchUsagePushInterval: TimeInterval = 60
    /// Log uploads one device may send per minute.
    static let diagnosticsLimit = 3
    /// The most text one upload may carry (the request body limit is 64 KB).
    static let diagnosticsMaxBytes = 48 * 1024

    /// A new approval request arrived: show it (a notification, in the app).
    var onPairRequest: (CompanionPendingPair) -> Void = { _ in }
    /// A request stopped waiting — answered, expired, or the bridge stopped:
    /// take its notification away.
    var onPairRequestResolved: (UUID) -> Void = { _ in }

    @Published private(set) var runState: RunState = .off
    @Published private(set) var pairing = CompanionPairingWindow()
    /// Requests to pair by approval: waiting for Allow or Deny, or answered
    /// and waiting for the device to read the answer.
    @Published private(set) var pairRequests = CompanionPairRequestQueue()
    /// Live event streams, per device — what "connected" means in the list.
    @Published private(set) var connectedDeviceIDs: [UUID: Int] = [:]
    /// Devices whose Local Push extension holds a stream open: background
    /// delivery is running on that iPhone.
    @Published private(set) var backgroundDeliveryDeviceIDs: Set<UUID> = []
    /// The last presence report per device — what the phone says about its
    /// watch. In memory only: a report is stale within minutes anyway.
    @Published private(set) var presence: [UUID: CompanionPresenceRecord] = [:]
    /// How old a presence report may be before it counts as absent. The UI
    /// fixtures stretch it so a seeded state does not decay while it is shown.
    var presenceStaleAfter: TimeInterval = CompanionConnectionSummary.staleAfter
    let devices: CompanionDeviceStore
    /// This Mac's stable id — what a paired phone finds it by.
    let identity: CompanionIdentityStore
    var macID: String { identity.macID }

    /// Whether names are left out of what is sent.
    var redactDetails: () -> Bool = { false }
    /// The sessions waiting on the user right now, for `GET /v1/status`.
    var attentionSnapshot: (_ redact: Bool) -> [CompanionAttentionItem] = { _ in [] }
    /// Sessions with a finished turn nobody has looked at, for `/v1/status`.
    var unseenDoneSessions: () -> [String] = { [] }
    /// Agent sessions working right now, for `CompanionActivity`.
    var runningSessions: () -> Int = { 0 }
    /// When a session last worked or a permission request last waited.
    private(set) var lastBusyAt: Date?
    /// Every account's usage, for `GET /v1/usage` and the `usage` events.
    /// Nil until the app wires the usage store in.
    var usageReport: ((_ redact: Bool) -> CompanionUsageReport)?
    /// Accounts whose usage is never sent to a device (Settings › Watch &
    /// iPhone › Usage on Devices), by report account id.
    var hiddenUsageAccounts: () -> Set<String> = { [] }
    /// Starts a usage refresh within the usage store's policy and returns
    /// how many accounts it reads. Nil until the app wires it in; then the
    /// bridge lists `usageRefresh`.
    var refreshUsage: (() -> Int)?
    /// The switches and presets for what devices may do.
    var actionSettings: () -> CompanionSettings = { CompanionSettings() }
    /// Permission requests sessions are waiting on that Uncoil can answer.
    var pendingApprovals: () -> [CompanionPendingApproval] = { [] }
    /// Answers one with the agent's own decision; false when it was not
    /// waiting any more. Nil leaves the feature unavailable.
    var answerApproval: ((CompanionPendingApproval, String) -> Bool)?
    /// Whether a preset reply could go to this session now.
    var canReply: (UUID) -> Bool = { _ in false }
    /// Sends a preset's text to a session through the app's own input path,
    /// on behalf of a device (for the audit log of a delivery that was
    /// called off). Nil leaves the feature unavailable.
    var sendReply: ((_ sessionID: UUID, _ text: String, _ deviceID: UUID) -> CompanionReplyOutcome)?
    /// Where action decisions are written (the app's audit log).
    var audit: (CompanionAuditEntry) -> Void = { _ in }
    /// One line per connection event — a stream opened or closed and why, a
    /// signed request refused — for the app's `companion.log`. Device ids
    /// and names, paths and reasons only: never a token, a signature or a
    /// request body.
    var log: (String) -> Void = { _ in }
    /// Appends a device's uploaded connection log to a file of its own
    /// (`POST /v1/diagnostics`). Nil leaves the route unavailable.
    var writeDiagnostics: ((_ device: String, _ text: String) -> Void)?
    /// Requests per device in five-minute windows, for one summary line each.
    private var traffic: [UUID: CompanionTrafficWindow] = [:]
    var diagnosticsLimiter = CompanionRateLimiter(limit: diagnosticsLimit, window: 60)
    /// When each kind of refusal was last logged, so a device retrying every
    /// few seconds writes one line a minute, not hundreds.
    private var refusalLogged: [String: Date] = [:]
    lazy var macName: String = Host.current().localizedName ?? "Mac"
    /// The Mac's Bonjour host name, offered to the phone as a fallback.
    lazy var localHostName: String? = CompanionIdentityStore.localHostName()
    var clock: () -> Date = Date.init
    /// This Mac's IPv4 addresses, sent in `/v1/status` so a device knows
    /// every interface it can be reached on.
    var interfaceAddresses: () -> [String] = { CompanionInterfaces.ipv4().map(\.address.description) }

    private var pairLimiter = CompanionRateLimiter(limit: 5, window: 60)
    /// Across all addresses: a second bound, against one host posing as many.
    private var pairGlobalLimiter = CompanionRateLimiter(limit: 20, window: 60)
    private var watchTokenLimiter = CompanionRateLimiter(limit: watchTokenLimit, window: 60)
    /// Approval requests per address, and overall.
    private var pairRequestLimiter = CompanionRateLimiter(limit: pairRequestLimit, window: 60)
    private var pairRequestGlobalLimiter = CompanionRateLimiter(limit: pairRequestGlobalLimit, window: 60)
    /// Polls for a request id the Mac does not know, per address: an id is
    /// 128 bits or more, but nobody gets to guess at line rate either.
    private var pairPollMissLimiter = CompanionRateLimiter(limit: 30, window: 60)
    private var pairRequestTimers: [UUID: Timer] = [:]
    /// Per device only: the planner's `minimumGap` already bounds how often
    /// any account is read, so an overall limit would only let one device
    /// lock the others out.
    var usageRefreshLimiter = CompanionRateLimiter(limit: 1, window: usageRefreshInterval)
    var permissionLimiter = CompanionRateLimiter(limit: permissionLimit, window: 60)
    var permissionGlobalLimiter = CompanionRateLimiter(limit: permissionGlobalLimit, window: 60)
    var replyLimiter = CompanionRateLimiter(limit: replyLimit, window: 60)
    var replyGlobalLimiter = CompanionRateLimiter(limit: replyGlobalLimit, window: 60)
    var permissionLedger = CompanionPermissionLedger()
    var nonceLedger = CompanionNonceLedger()
    /// Nonces of signed requests (`CompanionRequestAuth.swift`).
    var signatureNonces = CompanionSignatureNonceLedger()
    /// Bounds how many refusals per device reach the audit log.
    var auditThrottle = CompanionAuditThrottle()
    /// Every byte a connection received, before parsing — for the loopback
    /// test that proves a token never crosses the network. Nil in the app.
    var rawRequestTap: ((Data) -> Void)?
    private var streams: [ObjectIdentifier: (client: CompanionStreamClient, deviceID: UUID, kind: String, openedAt: Date)] = [:]
    private var ring: [(seq: Int, frame: String, event: CompanionEvent)] = []
    /// The last status frame each stream was sent, without its clock: an
    /// unchanged snapshot is not sent again.
    private var statusSent: [ObjectIdentifier: CompanionStatus] = [:]
    /// When each device last polled, and the cadence it was told — a device
    /// that polls on time counts as connected.
    private var lastPoll: [UUID: (at: Date, next: Int)] = [:]
    private(set) var watchUsageThrottle = CompanionUsageThrottle(interval: watchUsagePushInterval)
    private var sequence = 0
    /// Distinguishes this run's event ids from a previous run's, so a client
    /// reconnecting after the Mac restarted is not "replayed" stale numbers.
    private(set) var epoch = CompanionSecurity.base64URL(CompanionSecurity.randomBytes(6))
    private var heartbeat: Timer?
    private var listener: CompanionListener?
    private(set) var usageThrottle = CompanionUsageThrottle(interval: usagePushInterval)
    private var usageTimer: Timer?

    /// `identity: nil` makes a fresh in-memory id — what the tests use.
    init(devices: CompanionDeviceStore, identity: CompanionIdentityStore? = nil) {
        self.devices = devices
        self.identity = identity ?? CompanionIdentityStore(directory: nil)
    }

    // MARK: - State

    var isRunning: Bool {
        if case .running = runState { return true }
        return false
    }

    var port: UInt16? {
        if case .running(let port) = runState { return port }
        return nil
    }

    /// True when an event could reach anyone: the bridge is up and at least
    /// one device is paired. The notification policy treats the channel as
    /// absent otherwise.
    var isDelivering: Bool { isRunning && !devices.devices.isEmpty }

    /// Never under a test runner or a UI-test launch: the network belongs to
    /// the user's real copy of Uncoil.
    static func mayRun(isUITesting: Bool = LaunchConfig.shared.isUITesting,
                       isRunningTests: Bool = AttentionNotifier.isRunningTests) -> Bool {
        !isUITesting && !isRunningTests
    }

    // MARK: - Lifecycle

    /// Starts listening. `ports` defaults to the fixed range; the loopback
    /// test passes `[0]` (any free port) and `loopbackOnly`.
    func start(
        ports: [UInt16] = Array(CompanionWire.portRange),
        loopbackOnly: Bool = false,
        advertise: Bool = true
    ) {
        guard listener == nil else { return }
        runState = .starting
        let listener = CompanionListener(
            ports: ports,
            loopbackOnly: loopbackOnly,
            serviceName: advertise ? macName : nil,
            macID: macID,
            bridge: self
        )
        listener.onState = { [weak self] state in
            if self?.runState != state { self?.log("bridge \(Self.describe(state))") }
            self?.runState = state
        }
        self.listener = listener
        listener.start()
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendHeartbeat() }
        }
    }

    func stop() {
        if listener != nil { log("bridge stopping; closing \(streams.count) stream(s)") }
        heartbeat?.invalidate()
        heartbeat = nil
        usageTimer?.invalidate()
        usageTimer = nil
        usageThrottle.reset()
        watchUsageThrottle.reset()
        lastPoll = [:]
        statusSent = [:]
        for entry in streams.values { entry.client.close() }
        streams.removeAll()
        connectedDeviceIDs = [:]
        backgroundDeliveryDeviceIDs = []
        presence = [:]
        listener?.stop()
        listener = nil
        pairing.close()
        let open = pairRequests.requests.map(\.handle)
        pairRequests.removeAll()
        for timer in pairRequestTimers.values { timer.invalidate() }
        pairRequestTimers = [:]
        for handle in open { onPairRequestResolved(handle) }
        runState = .off
    }

    // MARK: - Pairing

    func openPairing() {
        pairing.open(now: clock())
    }

    func closePairing() {
        pairing.close()
    }

    /// Clears an expired code from the screen. Called by the settings page's
    /// countdown; the request path checks expiry on its own.
    func expirePairingIfNeeded() {
        if pairing.isOpen, pairing.isExpired(now: clock()) { pairing.close() }
    }

    func revoke(_ id: UUID) {
        devices.revoke(id)
        closeStreams(for: id)
        presence[id] = nil
    }

    func revokeAll() {
        for id in devices.devices.map(\.id) { closeStreams(for: id) }
        devices.revokeAll()
        presence = [:]
    }

    // MARK: - Connection status

    /// The one connection-status model, for the sidebar dot, the menu bar and
    /// the settings page. `nil` while the bridge is switched off.
    func connectionSummary(enabled: Bool, now: Date? = nil) -> CompanionConnectionSummary? {
        CompanionConnectionSummary.make(
            enabled: enabled,
            runState: runState,
            devices: devices.devices,
            connected: Set(connectedDeviceIDs.keys).union(polledRecently(now: now ?? clock())),
            backgroundDelivery: backgroundDeliveryDeviceIDs,
            presence: presence,
            pendingPairRequests: isRunning ? pairRequests.pending(now: now ?? clock()).count : 0,
            now: now ?? clock(),
            staleAfter: presenceStaleAfter
        )
    }

    // MARK: - Requests

    /// Decides one request. `remote` is the peer's address, for rate limiting.
    /// Every response carries this Mac's id, so a phone looking for its Mac
    /// can tell it from another before it sends a token.
    func route(_ request: CompanionHTTPRequest, remote: String) -> Route {
        if let claimed = request.header(CompanionSigning.deviceHeader).flatMap(UUID.init(uuidString:)),
           devices.devices.contains(where: { $0.id == claimed }) {
            countTraffic(request.path == CompanionWire.pollPath ? .poll : .request, device: claimed)
        }
        let decided = decide(request, remote: remote)
        guard case .respond(var response) = decided else { return decided }
        response.headers.append((CompanionWire.macIDHeader, macID))
        return .respond(response)
    }

    private func decide(_ request: CompanionHTTPRequest, remote: String) -> Route {
        switch (request.method, request.path) {
        case ("POST", CompanionWire.pairPath):
            return .respond(pair(request, remote: remote))
        case ("GET", CompanionWire.statusPath):
            let auth = authorize(request)
            guard let device = auth.device else { return .respond(auth.failure) }
            devices.touch(device.id, now: clock())
            return .respond(.json(200, status(for: device)))
        case ("GET", CompanionWire.pollPath):
            return .respond(pollRoute(request))
        case ("GET", CompanionWire.usagePath):
            let auth = authorize(request)
            guard let device = auth.device else { return .respond(auth.failure) }
            guard let usageReport else { return .respond(.error(404, "not found")) }
            devices.touch(device.id, now: clock())
            return .respond(.json(200, deviceUsageReport(usageReport)))
        case ("GET", CompanionWire.eventsPath):
            let auth = authorize(request)
            guard let device = auth.device else { return .respond(auth.failure) }
            let kind = Self.clientKind(request.header(CompanionWire.clientHeader))
            // The stream this one replaces does not count: after a network
            // change the phone's old stream is often still half-open here.
            let others = streams.values.filter { !($0.deviceID == device.id && $0.kind == kind) }
            guard others.count < Self.maxStreams,
                  others.filter({ $0.deviceID == device.id }).count < Self.maxStreamsPerDevice
            else { return .respond(.error(503, "too many streams")) }
            devices.touch(device.id, now: clock())
            return .stream(deviceID: device.id, lastEventID: request.header("last-event-id"), client: kind)
        case ("POST", CompanionWire.presencePath):
            let auth = authorize(request)
            guard let device = auth.device else { return .respond(auth.failure) }
            guard let body = try? CompanionWire.makeDecoder().decode(CompanionPresence.self, from: request.body) else {
                return .respond(.error(400, "expected {\"watchPaired\", \"watchAppInstalled\", \"watchReachable\", \"appState\"}"))
            }
            let now = clock()
            devices.touch(device.id, now: now)
            // The Local Push extension knows nothing about the watch; its
            // report must not overwrite what the app said. Its stream is what
            // shows background delivery.
            if body.appState != .pushProvider {
                presence[device.id] = CompanionPresenceRecord(presence: body, receivedAt: now)
            }
            return .respond(CompanionHTTPResponse(status: 204))
        case ("POST", CompanionWire.watchTokenPath):
            return .respond(watchToken(request))
        case ("POST", CompanionWire.diagnosticsPath):
            return .respond(diagnosticsRoute(request))
        case ("GET", CompanionWire.helloPath):
            return .respond(.json(200, CompanionHello(
                service: CompanionWire.helloService,
                macID: macID,
                macName: macName,
                v: CompanionWire.version,
                pairing: CompanionWire.pairingApproval
            )))
        case ("POST", CompanionWire.pairRequestPath):
            return .respond(submitPairRequest(request, remote: remote))
        case ("GET", let path) where path.hasPrefix(CompanionWire.pairRequestPrefix):
            return .respond(pollPairRequest(String(path.dropFirst(CompanionWire.pairRequestPrefix.count)), remote: remote))
        case ("POST", CompanionWire.usageRefreshPath):
            return .respond(usageRefreshRoute(request))
        case ("POST", let path) where Self.permissionHandle(path) != nil:
            return .respond(permissionRoute(request, handle: Self.permissionHandle(path)!))
        case ("POST", let path) where Self.replySessionID(path) != nil:
            return .respond(replyRoute(request, sessionID: Self.replySessionID(path)!))
        case (_, CompanionWire.pairPath), (_, CompanionWire.statusPath), (_, CompanionWire.eventsPath),
             (_, CompanionWire.presencePath), (_, CompanionWire.watchTokenPath), (_, CompanionWire.helloPath),
             (_, CompanionWire.pairRequestPath), (_, CompanionWire.usagePath), (_, CompanionWire.usageRefreshPath),
             (_, CompanionWire.diagnosticsPath), (_, CompanionWire.pollPath):
            return .respond(.error(405, "method not allowed"))
        case (_, let path) where path.hasPrefix(CompanionWire.pairRequestPrefix)
            || Self.permissionHandle(path) != nil || Self.replySessionID(path) != nil:
            return .respond(.error(405, "method not allowed"))
        default:
            return .respond(.error(404, "not found"))
        }
    }

    /// What `/v1/status` says this Mac offers every device: everything, and
    /// `usage` (and `usageRefresh`) once the usage store is wired in. What a
    /// device may do beyond that is `capabilities(for:)`.
    var capabilities: [String] {
        var list = Self.capabilities
        if usageReport != nil { list.append(CompanionWire.capabilityUsage) }
        if usageReport != nil, refreshUsage != nil { list.append(CompanionWire.capabilityUsageRefresh) }
        if writeDiagnostics != nil { list.append(CompanionWire.capabilityDiagnostics) }
        return list
    }

    /// The request handle in `/v1/permissions/{handle}`, or nil for another path.
    static func permissionHandle(_ path: String) -> String? {
        guard path.hasPrefix(CompanionWire.permissionsPrefix) else { return nil }
        let rest = String(path.dropFirst(CompanionWire.permissionsPrefix.count))
        return rest.isEmpty || rest.contains("/") ? nil : rest
    }

    /// The session id in `/v1/sessions/{id}/reply`, or nil for another path.
    static func replySessionID(_ path: String) -> String? {
        guard path.hasPrefix(CompanionWire.sessionsPrefix), path.hasSuffix(CompanionWire.replySuffix) else { return nil }
        let middle = path.dropFirst(CompanionWire.sessionsPrefix.count).dropLast(CompanionWire.replySuffix.count)
        return middle.isEmpty || middle.contains("/") ? nil : String(middle)
    }

    /// What every bridge offers.
    static let capabilities = [
        CompanionWire.capabilityEvents,
        CompanionWire.capabilityStatus,
        CompanionWire.capabilityPresence,
        CompanionWire.capabilityWatchToken,
        CompanionWire.capabilityApprovalPairing,
        CompanionWire.capabilityPoll,
        CompanionWire.capabilityStatusFrames,
    ]

    /// `/v1/status` for one device: what it may see and do.
    func status(for device: CompanionDevice) -> CompanionStatus {
        let redact = redactDetails()
        let granted = capabilities(for: device)
        let attention = attention(for: device, redact: redact)
        return CompanionStatus(
            macName: macName,
            serverTime: clock(),
            attention: attention,
            capabilities: granted,
            macID: macID,
            localHostName: localHostName,
            doneSessionIDs: unseenDoneSessions(),
            quickReplies: granted.contains(CompanionWire.capabilityQuickReplies)
                ? actionSettings().quickReplyPresets : nil,
            addresses: interfaceAddresses(),
            activity: activity(pendingPermissions: attention.filter { $0.kind == .permission }.count)
        )
    }

    /// How busy the Mac is now; remembers the last busy moment.
    func activity(pendingPermissions: Int) -> CompanionActivity {
        let running = runningSessions()
        if running > 0 || pendingPermissions > 0 { lastBusyAt = clock() }
        return CompanionActivity(runningSessions: running, lastActiveAt: lastBusyAt)
    }

    /// `GET /v1/poll`: one signed request instead of a stream open, a status
    /// read, a usage read and a presence report. Counts as presence.
    private func pollRoute(_ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        let auth = authorize(request)
        guard let device = auth.device else { return auth.failure }
        let now = clock()
        devices.touch(device.id, now: now)
        let snapshot = status(for: device)
        var answer = CompanionPollResponse(
            events: pollEvents(after: request.header("last-event-id")),
            lastEventID: sequence == 0 ? nil : "\(epoch).\(sequence)",
            status: snapshot,
            usage: nil,
            usageTag: nil,
            nextPollSeconds: CompanionPollCadence.seconds(activity: snapshot.activity,
                                                          pendingPermissions: snapshot.pendingPermissions,
                                                          lowPower: false, now: now)
        )
        if let usageReport {
            let report = deviceUsageReport(usageReport)
            let tag = CompanionUsageProjection(report).tag
            answer.usageTag = tag
            if request.header(CompanionWire.usageTagHeader) != tag { answer.usage = report }
        }
        let state = request.header(CompanionWire.appStateHeader).flatMap(CompanionTransportState.init(rawValue:))
        let appState: CompanionAppState = switch state {
        case .inactive: .inactive
        case .background: .background
        case .active, nil: .watchDirect
        }
        presence[device.id] = CompanionPresenceRecord(
            presence: CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: appState),
            receivedAt: now
        )
        lastPoll[device.id] = (now, answer.nextPollSeconds)
        return .json(200, answer)
    }

    /// The events after an id from this run, oldest first; none for a
    /// missing id, another run's id, or one older than the ring.
    func pollEvents(after lastEventID: String?) -> [CompanionPollEvent] {
        guard let lastEventID else { return [] }
        let parts = lastEventID.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, String(parts[0]) == epoch, let seq = Int(parts[1]) else { return [] }
        return ring.filter { $0.seq > seq }.map { CompanionPollEvent(id: "\(epoch).\($0.seq)", event: $0.event) }
    }

    /// Devices whose last poll is recent enough for the cadence they were
    /// told: twice the interval and half a minute of slack.
    func polledRecently(now: Date) -> Set<UUID> {
        Set(lastPoll.compactMap { id, poll in
            now.timeIntervalSince(poll.at) <= TimeInterval(poll.next * 2 + 30) ? id : nil
        })
    }

    /// `POST /v1/devices/watch-token`: a paired iPhone asks for a token its
    /// Apple Watch can connect with, so the watch need not type a code.
    ///
    /// Only an iPhone's token may ask — a watch cannot mint more devices —
    /// and asking again replaces the watch that iPhone asked for before. The
    /// new device is a watch of its own in the list, revoked on its own.
    private func watchToken(_ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        let auth = authorize(request)
        guard let parent = auth.device else { return auth.failure }
        guard parent.kind == .iphone else { return .error(403, "only a paired iPhone can ask for a watch token") }
        let now = clock()
        guard watchTokenLimiter.allow(parent.id.uuidString, now: now) else {
            return .error(429, "too many attempts; wait a minute")
        }
        let body = request.body.isEmpty
            ? CompanionWatchTokenRequest()
            : (try? JSONDecoder().decode(CompanionWatchTokenRequest.self, from: request.body)) ?? CompanionWatchTokenRequest()
        let asked = body.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = asked.isEmpty ? "Apple Watch (\(parent.name))" : asked
        devices.touch(parent.id, now: now)
        return registerDevice(name: name, kind: .watch, parentID: parent.id, now: now)
    }

    /// Registers a device and answers with its token, dropping the streams
    /// of a device it replaces.
    private func registerDevice(
        name: String,
        kind: CompanionDeviceKind,
        parentID: UUID? = nil,
        now: Date
    ) -> CompanionHTTPResponse {
        guard let answer = issueDevice(name: name, kind: kind, parentID: parentID, now: now) else {
            return .error(409, "too many paired devices; revoke one on the Mac")
        }
        return .json(200, answer)
    }

    /// Adds a device and makes the answer that carries its token, or nil when
    /// the list is full.
    private func issueDevice(
        name: String,
        kind: CompanionDeviceKind,
        parentID: UUID? = nil,
        now: Date
    ) -> CompanionPairResponse? {
        let before = Set(devices.devices.map(\.id))
        guard let (device, token) = devices.register(name: name, kind: kind, parentID: parentID, now: now) else {
            return nil
        }
        for gone in before.subtracting(devices.devices.map(\.id)) {
            closeStreams(for: gone)
            presence[gone] = nil
        }
        return CompanionPairResponse(
            token: token,
            deviceID: device.id.uuidString,
            macName: macName,
            macID: macID,
            localHostName: localHostName
        )
    }

    // MARK: - Pairing by approval

    /// `POST /v1/pair/request`: a device asks to pair. Nothing is issued here;
    /// the request waits for Allow or Deny on the Mac.
    private func submitPairRequest(_ request: CompanionHTTPRequest, remote: String) -> CompanionHTTPResponse {
        let now = clock()
        expirePairRequests(now: now)
        guard pairRequestLimiter.allow(remote, now: now), pairRequestGlobalLimiter.allow("*", now: now) else {
            return .error(429, "too many requests; wait a minute")
        }
        guard let body = try? JSONDecoder().decode(CompanionApprovalRequest.self, from: request.body),
              CompanionApprovalCode.isValidRequestID(body.requestID),
              CompanionApprovalCode.isValidNonce(body.publicNonce)
        else {
            return .error(400, "expected {\"deviceName\", \"deviceKind\", \"requestID\" (base64url, 128 bits or more), \"publicNonce\"}")
        }
        let name = Self.displayName(body.deviceName, kind: body.deviceKind)
        switch pairRequests.submit(requestID: body.requestID, deviceName: name, kind: body.deviceKind,
                                   publicNonce: body.publicNonce, remote: remote, now: now) {
        case .created(let pending):
            scheduleExpiry(pending)
            onPairRequest(pending)
            return .json(202, approvalStatus(pending))
        case .existing(let pending):
            return .json(200, approvalStatus(pending))
        case .conflict:
            return .error(409, "that request id is in use")
        case .full:
            return .error(503, "too many pairing requests are waiting; answer them on the Mac")
        }
    }

    /// `GET /v1/pair/request/{id}`: where a request stands. An allowed request
    /// is answered with its token exactly once.
    private func pollPairRequest(_ requestID: String, remote: String) -> CompanionHTTPResponse {
        let now = clock()
        expirePairRequests(now: now)
        guard CompanionApprovalCode.isValidRequestID(requestID) else { return .error(404, "no such request") }
        switch pairRequests.poll(requestID: requestID, now: now) {
        case .unknown:
            guard pairPollMissLimiter.allow(remote, now: now) else {
                return .error(429, "too many requests; wait a minute")
            }
            return .error(404, "no such request")
        case .state(let pending):
            return .json(200, approvalStatus(pending))
        case .collect(let pending):
            pairRequestTimers.removeValue(forKey: pending.handle)?.invalidate()
            guard let answer = issueDevice(name: pending.deviceName, kind: pending.kind, now: now) else {
                pairRequests.markFailed(handle: pending.handle)
                return .json(200, CompanionApprovalStatus(
                    state: .failed,
                    confirmationCode: pending.confirmationCode,
                    message: "Too many devices are paired with this Mac. Revoke one in Uncoil › Settings › Watch & iPhone."
                ))
            }
            return .json(200, CompanionApprovalStatus(
                state: .approved,
                confirmationCode: pending.confirmationCode,
                expiresAt: pending.expiresAt,
                pairing: answer
            ))
        }
    }

    private func approvalStatus(_ pending: CompanionPendingPair) -> CompanionApprovalStatus {
        // An allowed request reads as pending until the token is collected:
        // the token is only ever in the one answer that hands it over.
        let state: CompanionApprovalState = pending.state == .approved ? .pending : pending.state
        return CompanionApprovalStatus(
            state: state,
            confirmationCode: pending.confirmationCode,
            expiresAt: state == .pending ? pending.expiresAt : nil
        )
    }

    /// The name to show for a request: one line, no control characters,
    /// bounded; a kind's own name when there is nothing left.
    static func displayName(_ raw: String, kind: CompanionDeviceKind) -> String {
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let printable = String(String.UnicodeScalarView(line.unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        })).trimmingCharacters(in: .whitespaces)
        if printable.isEmpty { return kind == .watch ? "Apple Watch" : "iPhone" }
        return printable.count > 48 ? String(printable.prefix(47)) + "…" : printable
    }

    /// Requests waiting for Allow or Deny, oldest first.
    func pendingPairRequests(now: Date? = nil) -> [CompanionPendingPair] {
        pairRequests.pending(now: now ?? clock())
    }

    /// Allow: the device may collect its token, once. From the popover,
    /// Settings, or the notification's action.
    @discardableResult
    func approvePairRequest(_ handle: UUID) -> Bool {
        let now = clock()
        guard pairRequests.approve(handle: handle, now: now) else { return false }
        onPairRequestResolved(handle)
        if let request = pairRequests.requests.first(where: { $0.handle == handle }) { scheduleExpiry(request) }
        return true
    }

    @discardableResult
    func denyPairRequest(_ handle: UUID) -> Bool {
        guard pairRequests.deny(handle: handle, now: clock()) else { return false }
        pairRequestTimers.removeValue(forKey: handle)?.invalidate()
        onPairRequestResolved(handle)
        return true
    }

    /// Expires overdue requests and takes their notifications away. Runs on
    /// every request to the bridge, and from a timer at each expiry.
    func expirePairRequests(now: Date? = nil) {
        let at = now ?? clock()
        var queue = pairRequests
        let expired = queue.prune(now: at)
        if queue != pairRequests { pairRequests = queue }
        for handle in expired {
            pairRequestTimers.removeValue(forKey: handle)?.invalidate()
            onPairRequestResolved(handle)
        }
    }

    private func scheduleExpiry(_ request: CompanionPendingPair) {
        pairRequestTimers[request.handle]?.invalidate()
        let delay = max(0.1, request.expiresAt.timeIntervalSince(clock()) + 0.05)
        pairRequestTimers[request.handle] = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expirePairRequests() }
        }
    }


    private func pair(_ request: CompanionHTTPRequest, remote: String) -> CompanionHTTPResponse {
        let now = clock()
        guard pairLimiter.allow(remote, now: now), pairGlobalLimiter.allow("*", now: now) else {
            return .error(429, "too many attempts; wait a minute")
        }
        guard let body = try? JSONDecoder().decode(CompanionPairRequest.self, from: request.body) else {
            return .error(400, "expected {\"code\", \"deviceName\"}")
        }
        switch pairing.attempt(body.code, now: now) {
        case .accepted:
            return registerDevice(name: body.deviceName, kind: body.deviceKind ?? .iphone, now: now)
        case .rejected, .regenerated:
            return .error(403, "wrong code")
        case .expired:
            return .error(410, "the code expired; show a new one on the Mac")
        case .closed:
            return .error(409, "pairing is not open on the Mac")
        }
    }

    // MARK: - Streams

    /// Which client asked for a stream; anything unrecognised is the app.
    static func clientKind(_ header: String?) -> String {
        switch header {
        case CompanionWire.clientPushProvider: CompanionWire.clientPushProvider
        case CompanionWire.clientWatch: CompanionWire.clientWatch
        default: CompanionWire.clientApp
        }
    }

    /// Registers a stream and sends what it starts with: the retry hint, a
    /// hello comment, and any events after `lastEventID` from this run.
    ///
    /// The same device's previous stream from the same client is closed: the
    /// phone only opens a new one when it believes the old one is gone, and
    /// after a network change the Mac may not have noticed yet.
    func attach(
        _ client: CompanionStreamClient,
        deviceID: UUID,
        lastEventID: String?,
        kind: String = CompanionWire.clientApp,
        peer: String? = nil
    ) {
        let now = clock()
        for (key, entry) in streams where entry.deviceID == deviceID && entry.kind == kind && entry.client !== client {
            streams.removeValue(forKey: key)
            logClosed(entry, reason: "replaced by a new stream from the same device", now: now)
            entry.client.close()
        }
        streams[ObjectIdentifier(client)] = (client, deviceID, kind, now)
        recount()
        var opening = CompanionSSE.retry(milliseconds: 3000) + CompanionSSE.comment("uncoil \(CompanionWire.version)")
        // What the device would otherwise read before opening the stream:
        // the snapshot and the figures, in the stream itself.
        if kind != CompanionWire.clientPushProvider,
           let device = devices.devices.first(where: { $0.id == deviceID }) {
            let snapshot = status(for: device)
            if let frame = Self.frame(CompanionSSE.statusEventName, snapshot) {
                opening += frame
                statusSent[ObjectIdentifier(client)] = snapshot.shownPart
            }
            if let usageReport, let frame = Self.frame(CompanionSSE.usageEventName, deviceUsageReport(usageReport)) {
                opening += frame
            }
        }
        let replayed = replay(after: lastEventID)
        for entry in replayed { opening += entry }
        countTraffic(.stream, device: deviceID)
        log("stream open: \(deviceLabel(deviceID)) client=\(kind)"
            + (peer.map { " peer=\($0)" } ?? "")
            + (lastEventID == nil ? "" : " resuming, \(replayed.count) replayed")
            + "; \(streams.count) open")
        client.write(Data(opening.utf8))
    }

    /// A stream ended on the connection's side: `reason` says how (the
    /// device hung up, a send failed, …).
    func detach(_ client: CompanionStreamClient, reason: String = "closed") {
        statusSent[ObjectIdentifier(client)] = nil
        guard let entry = streams.removeValue(forKey: ObjectIdentifier(client)) else { return }
        logClosed(entry, reason: reason, now: clock())
        recount()
    }

    private func logClosed(
        _ entry: (client: CompanionStreamClient, deviceID: UUID, kind: String, openedAt: Date),
        reason: String,
        now: Date
    ) {
        let seconds = max(0, Int(now.timeIntervalSince(entry.openedAt)))
        countTraffic(.close, device: entry.deviceID)
        log("stream closed: \(deviceLabel(entry.deviceID)) client=\(entry.kind) after \(seconds) s — \(reason)")
    }

    /// "Apple Watch (3201617C)": the name the user gave and the id's start.
    func deviceLabel(_ id: UUID) -> String {
        let short = String(id.uuidString.prefix(8))
        guard let name = devices.devices.first(where: { $0.id == id })?.name else { return "device \(short)" }
        return "\(name) (\(short))"
    }

    /// Counts one request, stream or close for a device, and writes the
    /// summary of a five-minute window when it ends.
    private func countTraffic(_ kind: CompanionTrafficWindow.Kind, device: UUID) {
        var window = traffic[device] ?? CompanionTrafficWindow()
        if let finished = window.record(kind, at: clock()) {
            log("traffic: \(deviceLabel(device)): \(finished.text)")
        }
        traffic[device] = window
    }

    /// `POST /v1/diagnostics`: a device's own connection log, uploaded on the
    /// user's tap. Signed, rate limited, bounded, text only — and written to
    /// a file of its own, never interpreted.
    private func diagnosticsRoute(_ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        let auth = authorize(request)
        guard let device = auth.device else { return auth.failure }
        guard let writeDiagnostics else { return .error(404, "not found") }
        let now = clock()
        guard diagnosticsLimiter.allow(device.id.uuidString, now: now) else {
            return .error(429, "too many uploads; wait a minute")
        }
        guard let body = try? JSONDecoder().decode(CompanionDiagnosticsUpload.self, from: request.body) else {
            return .error(400, "expected {\"text\"}")
        }
        guard body.text.utf8.count <= Self.diagnosticsMaxBytes else { return .error(413, "log too large") }
        let clean = String(String.UnicodeScalarView(body.text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !$0.properties.generalCategory.isControlLike
        }))
        devices.touch(device.id, now: now)
        writeDiagnostics(deviceLabel(device.id), clean)
        log("diagnostics: \(deviceLabel(device.id)) uploaded \(clean.split(separator: "\n").count) log lines")
        return .json(200, CompanionActionResponse(state: "received"))
    }

    /// Logs a refused request with credentials, at most once a minute per
    /// device, path and status.
    func logRefusal(_ request: CompanionHTTPRequest, _ response: CompanionHTTPResponse) {
        let claimed = request.header(CompanionSigning.deviceHeader).flatMap(UUID.init(uuidString:))
        let who = claimed.map(deviceLabel) ?? "unknown device"
        let key = "\(who)|\(request.path)|\(response.status)"
        let now = clock()
        if let last = refusalLogged[key], now.timeIntervalSince(last) < 60 { return }
        refusalLogged[key] = now
        if refusalLogged.count > 64 { refusalLogged = refusalLogged.filter { now.timeIntervalSince($0.value) < 60 } }
        let why: String
        if response.headers.contains(where: { $0.0 == CompanionSigning.authErrorHeader }) {
            why = "clock skew: the device's clock is more than two minutes from the Mac's"
        } else {
            switch response.status {
            case 401: why = "unknown device or bad signature (revoked, or paired with another Mac)"
            case 409: why = "replayed request"
            case 429: why = "rate limited"
            default: why = "HTTP \(response.status)"
            }
        }
        log("refused \(request.method) \(request.path) from \(who): \(why)")
    }

    private static func describe(_ state: RunState) -> String {
        switch state {
        case .off: "off"
        case .starting: "starting"
        case .running(let port): "listening on port \(port)"
        case .failed(let reason): "failed: \(reason)"
        }
    }

    /// Derives the published connection sets from the live streams.
    private func recount() {
        var counts: [UUID: Int] = [:]
        var background: Set<UUID> = []
        for entry in streams.values {
            counts[entry.deviceID, default: 0] += 1
            if entry.kind == CompanionWire.clientPushProvider { background.insert(entry.deviceID) }
        }
        if counts != connectedDeviceIDs { connectedDeviceIDs = counts }
        if background != backgroundDeliveryDeviceIDs { backgroundDeliveryDeviceIDs = background }
    }

    /// The frames after an id from this run; nothing for another run's id or
    /// an id older than the ring, where the client reads `/v1/status` instead.
    func replay(after lastEventID: String?) -> [String] {
        guard let lastEventID else { return [] }
        let parts = lastEventID.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, String(parts[0]) == epoch, let seq = Int(parts[1]) else { return [] }
        return ring.filter { $0.seq > seq }.map(\.frame)
    }

    /// Sends an event to every connected device and keeps it for replay.
    func publish(_ event: CompanionEvent) {
        guard let json = try? CompanionWire.makeEncoder().encode(event),
              let text = String(data: json, encoding: .utf8)
        else { return }
        sequence += 1
        let frame = CompanionSSE.frame(id: "\(epoch).\(sequence)", event: CompanionSSE.eventName, data: text)
        ring.append((sequence, frame, event))
        if ring.count > Self.ringCapacity { ring.removeFirst(ring.count - Self.ringCapacity) }
        let data = Data(frame.utf8)
        for entry in streams.values { entry.client.write(data) }
        statusChanged()
    }

    /// The attention snapshot may have changed: every stream that saw a
    /// different one gets a `status` frame. Safe to call often — an
    /// unchanged snapshot (the clock aside) is not sent again.
    func statusChanged() {
        for (key, entry) in streams where entry.kind != CompanionWire.clientPushProvider {
            guard let device = devices.devices.first(where: { $0.id == entry.deviceID }) else { continue }
            let snapshot = status(for: device)
            guard statusSent[key] != snapshot.shownPart, let frame = Self.frame(CompanionSSE.statusEventName, snapshot) else { continue }
            statusSent[key] = snapshot.shownPart
            entry.client.write(Data(frame.utf8))
        }
    }

    /// A state frame (no id, never replayed).
    private static func frame<T: Encodable>(_ name: String, _ value: T) -> String? {
        guard let json = try? CompanionWire.makeEncoder().encode(value), let text = String(data: json, encoding: .utf8) else { return nil }
        return CompanionSSE.frame(event: name, data: text)
    }

    /// "Send test notification".
    func publishTest() {
        publish(CompanionEvent(ts: clock(), kind: .test, sessionID: nil))
    }

    // MARK: - Usage

    /// The usage figures changed: push them to the streams, throttled. Safe
    /// to call on every change — identical reports are dropped, and a burst
    /// collapses into one report at most every `usagePushInterval` seconds.
    func usageChanged() {
        guard isRunning || !streams.isEmpty, let usageReport else { return }
        let report = deviceUsageReport(usageReport)
        let encoder = CompanionWire.makeEncoder()
        guard let content = try? encoder.encode(report.accounts),
              let shown = try? encoder.encode(CompanionUsageProjection(report)) else { return }
        let now = clock()
        // Two audiences: the iPhone app gets every change of the figures at
        // most every 20 s; a watch only a change it would show, at most
        // every minute.
        let phone = usageThrottle.decide(content, now: now)
        let watch = watchUsageThrottle.decide(shown, now: now)
        var data: Data?
        func frame() -> Data? {
            if data == nil, let json = try? encoder.encode(report), let text = String(data: json, encoding: .utf8) {
                data = Data(CompanionSSE.frame(event: CompanionSSE.usageEventName, data: text).utf8)
            }
            return data
        }
        if phone == .send, let frame = frame() {
            usageThrottle.sent(content, at: now)
            // Not to the iPhone's Local Push extension: it shows events, not
            // figures, and every frame wakes it.
            for entry in streams.values where entry.kind == CompanionWire.clientApp { entry.client.write(frame) }
        }
        if watch == .send, let frame = frame() {
            watchUsageThrottle.sent(shown, at: now)
            for entry in streams.values where entry.kind == CompanionWire.clientWatch { entry.client.write(frame) }
        }
        let waits = [phone, watch].compactMap { decision -> TimeInterval? in
            if case .wait(let seconds) = decision { return seconds }
            return nil
        }
        if let soonest = waits.min() {
            guard usageTimer == nil else { return }
            usageTimer = Timer.scheduledTimer(withTimeInterval: soonest + 0.05, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.usageTimer = nil
                    self?.usageChanged()
                }
            }
        } else {
            usageTimer?.invalidate()
            usageTimer = nil
        }
    }

    /// Which accounts are sent changed: the new report goes out at once,
    /// not after the throttle's interval — hiding an account is a privacy
    /// choice, and a device should not keep showing it for twenty seconds.
    func usageFilterChanged() {
        usageTimer?.invalidate()
        usageTimer = nil
        usageThrottle.reset()
        watchUsageThrottle.reset()
        usageChanged()
    }

    /// The one place a usage report is made for a device: redacted as the
    /// settings say, and without the accounts the Mac keeps to itself.
    private func deviceUsageReport(_ make: (_ redact: Bool) -> CompanionUsageReport) -> CompanionUsageReport {
        CompanionUsageMapper.filtered(make(redactDetails()), hiding: hiddenUsageAccounts())
    }

    func sendHeartbeat() {
        let data = Data(CompanionSSE.comment("hb").utf8)
        for entry in streams.values { entry.client.write(data) }
    }

    private func closeStreams(for deviceID: UUID) {
        for (key, entry) in streams where entry.deviceID == deviceID {
            streams.removeValue(forKey: key)
            logClosed(entry, reason: "device revoked or replaced", now: clock())
            entry.client.close()
        }
        recount()
    }

    // MARK: - UI-testing fixture

    /// Puts the bridge into a seeded state for `-companion-fixture`, without a
    /// listener or a socket: a UI-test launch never opens the network. The
    /// devices land in the isolated UI-testing data folder.
    func applyFixture(_ health: CompanionHealth, now: Date = Date()) {
        guard devices.devices.isEmpty else { return }
        presenceStaleAfter = .infinity
        guard let (watch, _) = devices.register(name: "Demo Apple Watch", kind: .watch, now: now.addingTimeInterval(-3600)),
              let (phone, _) = devices.register(name: "Demo iPhone", now: now.addingTimeInterval(-86_400)),
              let (spare, _) = devices.register(name: "Spare iPhone", now: now.addingTimeInterval(-7 * 86_400))
        else { return }
        devices.touch(phone.id, now: now)
        devices.touch(spare.id, now: now.addingTimeInterval(-2 * 3600))
        switch health {
        case .good:
            // The watch-direct setup: the watch holds its own stream, and the
            // iPhone is only the installer.
            runState = .running(port: CompanionWire.portRange.lowerBound)
            devices.touch(watch.id, now: now)
            connectedDeviceIDs = [watch.id: 1]
            presence[watch.id] = CompanionPresenceRecord(
                presence: CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .watchDirect),
                receivedAt: now
            )
        case .degraded:
            runState = .running(port: CompanionWire.portRange.lowerBound)
            connectedDeviceIDs = [phone.id: 1]
            presence[phone.id] = CompanionPresenceRecord(
                presence: CompanionPresence(watchPaired: true, watchAppInstalled: false, watchReachable: false, appState: .active),
                receivedAt: now
            )
        case .failed:
            runState = .failed("every port in 7860–7869 is in use")
        }
    }
}

private extension Unicode.GeneralCategory {
    /// Control and format characters: what a log line must not carry.
    var isControlLike: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }
}
