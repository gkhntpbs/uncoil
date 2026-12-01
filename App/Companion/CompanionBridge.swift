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
/// reaches `control.sock`, a session, a PTY or an MCP tool: a paired device can
/// read the attention snapshot and listen to events, and that is all v1 lets
/// it do. Answering a request from the wrist is a later stage, and will be a new
/// route with its own switch, not a widening of these.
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
    /// One stream for the iPhone app and one for its Local Push extension. A
    /// new stream from the same client replaces its older one rather than
    /// counting against this.
    static let maxStreamsPerDevice = 2

    @Published private(set) var runState: RunState = .off
    @Published private(set) var pairing = CompanionPairingWindow()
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
    lazy var macName: String = Host.current().localizedName ?? "Mac"
    /// The Mac's Bonjour host name, offered to the phone as a fallback.
    lazy var localHostName: String? = CompanionIdentityStore.localHostName()
    var clock: () -> Date = Date.init

    private var pairLimiter = CompanionRateLimiter(limit: 5, window: 60)
    /// Across all addresses: a second bound, against one host posing as many.
    private var pairGlobalLimiter = CompanionRateLimiter(limit: 20, window: 60)
    private var streams: [ObjectIdentifier: (client: CompanionStreamClient, deviceID: UUID, kind: String)] = [:]
    private var ring: [(seq: Int, frame: String)] = []
    private var sequence = 0
    /// Distinguishes this run's event ids from a previous run's, so a client
    /// reconnecting after the Mac restarted is not "replayed" stale numbers.
    private(set) var epoch = CompanionSecurity.base64URL(CompanionSecurity.randomBytes(6))
    private var heartbeat: Timer?
    private var listener: CompanionListener?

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
        listener.onState = { [weak self] state in self?.runState = state }
        self.listener = listener
        listener.start()
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendHeartbeat() }
        }
    }

    func stop() {
        heartbeat?.invalidate()
        heartbeat = nil
        for entry in streams.values { entry.client.close() }
        streams.removeAll()
        connectedDeviceIDs = [:]
        backgroundDeliveryDeviceIDs = []
        presence = [:]
        listener?.stop()
        listener = nil
        pairing.close()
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
            connected: Set(connectedDeviceIDs.keys),
            backgroundDelivery: backgroundDeliveryDeviceIDs,
            presence: presence,
            now: now ?? clock(),
            staleAfter: presenceStaleAfter
        )
    }

    // MARK: - Requests

    /// Decides one request. `remote` is the peer's address, for rate limiting.
    /// Every response carries this Mac's id, so a phone looking for its Mac
    /// can tell it from another before it sends a token.
    func route(_ request: CompanionHTTPRequest, remote: String) -> Route {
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
            guard let device = authenticate(request) else { return .respond(.error(401, "unauthorized")) }
            devices.touch(device.id, now: clock())
            let redact = redactDetails()
            return .respond(.json(200, CompanionStatus(
                macName: macName,
                serverTime: clock(),
                attention: attentionSnapshot(redact),
                capabilities: [
                    CompanionWire.capabilityEvents,
                    CompanionWire.capabilityStatus,
                    CompanionWire.capabilityPresence,
                ],
                macID: macID,
                localHostName: localHostName
            )))
        case ("GET", CompanionWire.eventsPath):
            guard let device = authenticate(request) else { return .respond(.error(401, "unauthorized")) }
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
            guard let device = authenticate(request) else { return .respond(.error(401, "unauthorized")) }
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
        case (_, CompanionWire.pairPath), (_, CompanionWire.statusPath), (_, CompanionWire.eventsPath),
             (_, CompanionWire.presencePath):
            return .respond(.error(405, "method not allowed"))
        default:
            return .respond(.error(404, "not found"))
        }
    }

    private func authenticate(_ request: CompanionHTTPRequest) -> CompanionDevice? {
        guard let token = request.bearerToken else { return nil }
        return devices.authenticate(token: token)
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
            guard let (device, token) = devices.register(name: body.deviceName, now: now) else {
                return .error(409, "too many paired devices; revoke one on the Mac")
            }
            return .json(200, CompanionPairResponse(
                token: token,
                deviceID: device.id.uuidString,
                macName: macName,
                macID: macID,
                localHostName: localHostName
            ))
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
        header == CompanionWire.clientPushProvider ? CompanionWire.clientPushProvider : CompanionWire.clientApp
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
        kind: String = CompanionWire.clientApp
    ) {
        for (key, entry) in streams where entry.deviceID == deviceID && entry.kind == kind && entry.client !== client {
            streams.removeValue(forKey: key)
            entry.client.close()
        }
        streams[ObjectIdentifier(client)] = (client, deviceID, kind)
        recount()
        var opening = CompanionSSE.retry(milliseconds: 3000) + CompanionSSE.comment("uncoil \(CompanionWire.version)")
        for entry in replay(after: lastEventID) { opening += entry }
        client.write(Data(opening.utf8))
    }

    func detach(_ client: CompanionStreamClient) {
        guard streams.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        recount()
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
        ring.append((sequence, frame))
        if ring.count > Self.ringCapacity { ring.removeFirst(ring.count - Self.ringCapacity) }
        let data = Data(frame.utf8)
        for entry in streams.values { entry.client.write(data) }
    }

    /// "Send test notification".
    func publishTest() {
        publish(CompanionEvent(ts: clock(), kind: .test, sessionID: nil))
    }

    func sendHeartbeat() {
        let data = Data(CompanionSSE.comment("hb").utf8)
        for entry in streams.values { entry.client.write(data) }
    }

    private func closeStreams(for deviceID: UUID) {
        for (key, entry) in streams where entry.deviceID == deviceID {
            streams.removeValue(forKey: key)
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
        guard let (phone, _) = devices.register(name: "Demo iPhone", now: now.addingTimeInterval(-86_400)),
              let (spare, _) = devices.register(name: "Spare iPhone", now: now.addingTimeInterval(-7 * 86_400))
        else { return }
        devices.touch(phone.id, now: now)
        devices.touch(spare.id, now: now.addingTimeInterval(-2 * 3600))
        switch health {
        case .good:
            runState = .running(port: CompanionWire.portRange.lowerBound)
            connectedDeviceIDs = [phone.id: 1]
            presence[phone.id] = CompanionPresenceRecord(
                presence: CompanionPresence(watchPaired: true, watchAppInstalled: true, watchReachable: true, appState: .active),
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
