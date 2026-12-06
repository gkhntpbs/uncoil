import Foundation

// The client end of the bridge: the requests a companion device sends, and the
// loop that finds the paired Mac and holds its event stream open.
//
// Foundation-only and URLSession-only on purpose. It is compiled into the
// iPhone app, its Local Push extension, the Apple Watch app — and the Mac app,
// so the unit suite runs this exact code against the real bridge on loopback.
// watchOS allows an ordinary app plain URLSession HTTP and nothing lower: no
// Network-framework connections, no Bonjour, no path monitor (Apple TN3135).
// Everything that needs those (Bonjour browsing on the iPhone, watching the
// network path) is plugged in from outside through `CompanionLinkDiscovery`
// and `CompanionNetworkMonitoring`, and the watch simply leaves them out.

/// Errors from a bridge request.
enum CompanionLinkError: LocalizedError, Equatable {
    case message(String)
    /// `401` from the paired Mac: it revoked this device.
    case unauthorized
    case http(Int, String?)
    /// `401` because this device's clock and the Mac's are more than two
    /// minutes apart: a signed request is only good within that window.
    case clockSkew

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .unauthorized: "This device is no longer paired with the Mac. Pair it again."
        case .http(let status, let detail): detail ?? "The Mac answered with HTTP \(status)."
        case .clockSkew: "This device's clock and the Mac's are more than two minutes apart. Check the time on both."
        }
    }
}

/// The individual requests, each a plain URLSession call.
enum CompanionBridgeClient {
    static func baseURL(host: String, port: UInt16) -> URL? {
        var trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(":"), !trimmed.hasPrefix("[") {
            trimmed = "[\(trimmed.replacingOccurrences(of: "%", with: "%25"))]"
        }
        return URL(string: "http://\(trimmed):\(port)")
    }

    /// A session for bridge requests: no caching, no waiting for a network
    /// that is not there (a dead Mac should fail fast, the loop retries).
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }

    /// The user-facing reason for a failed pairing request.
    static func pairingMessage(status: Int, server: String?) -> String {
        switch status {
        case 403: "Wrong code. Check the code shown on the Mac."
        case 409: server?.contains("too many") == true
            ? "Too many devices are paired with this Mac. Revoke one in Uncoil › Settings › Watch & iPhone."
            : "Pairing is not open on the Mac. Show a pairing code in Uncoil › Settings › Watch & iPhone."
        case 410: "The code expired. Show a new one on the Mac."
        case 429: "Too many tries. Wait a minute, then try again."
        default: server ?? "The Mac answered with HTTP \(status)."
        }
    }

    /// `POST /v1/pair`. Returns the answer and the Mac id from the response
    /// header (an older Mac puts it only there).
    static func pair(
        host: String,
        port: UInt16,
        code: String,
        deviceName: String,
        kind: CompanionDeviceKind,
        session: URLSession
    ) async throws -> CompanionPairResponse {
        guard let base = baseURL(host: host, port: port) else {
            throw CompanionLinkError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/pair"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(CompanionPairRequest(
            code: code.filter(\.isNumber),
            deviceName: deviceName,
            // An iPhone pairing is sent exactly as the first version sent it.
            deviceKind: kind == .iphone ? nil : kind
        ))
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            throw CompanionLinkError.http(status, pairingMessage(status: status, server: detail))
        }
        var body = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: data)
        if body.macID == nil { body.macID = http?.value(forHTTPHeaderField: CompanionWire.macIDHeader) }
        return body
    }

    /// `POST /v1/devices/watch-token`, sent by a paired iPhone.
    static func requestWatchToken(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        deviceName: String?,
        session: URLSession
    ) async throws -> CompanionPairResponse {
        guard let base = baseURL(host: host, port: port) else {
            throw CompanionLinkError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.watchTokenPath.dropFirst())))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(CompanionWatchTokenRequest(deviceName: deviceName))
        let (data, http) = try await signedData(request, credential: credential, session: session)
        let status = http?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: status) {
        case .revoked: throw CompanionLinkError.unauthorized
        case .retry:
            let detail = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            throw CompanionLinkError.http(status, detail)
        case .connected: break
        }
        return try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: data)
    }

    /// Asks `GET /v1/status` without a token. The bridge answers `401` with its
    /// id in a header, which is all the probe wants: signed requests go only
    /// to an address whose answer shows it is the paired Mac. (The token
    /// itself is never sent at all; see `CompanionSigning`.)
    static func probe(host: String, port: UInt16, session: URLSession, timeout: TimeInterval) async -> CompanionProbe {
        guard let base = baseURL(host: host, port: port) else { return .unreachable }
        var request = URLRequest(url: base.appendingPathComponent("v1/status"))
        request.timeoutInterval = timeout
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .unreachable }
        let id = http.value(forHTTPHeaderField: CompanionWire.macIDHeader)
        // Something that is not the bridge — no id, and not its error shape —
        // is as good as nothing at all.
        if id == nil, (try? JSONDecoder().decode(CompanionErrorBody.self, from: data)) == nil {
            return .unreachable
        }
        return .answered(status: http.statusCode, macID: id)
    }

    /// `GET /v1/status`, signed.
    static func status(host: String, port: UInt16, credential: CompanionCredential, session: URLSession) async throws -> CompanionStatus {
        guard let base = baseURL(host: host, port: port) else { throw CompanionLinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/status"))
        request.timeoutInterval = 10
        let (data, http) = try await signedData(request, credential: credential, session: session)
        let code = http?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw CompanionLinkError.unauthorized
        case .retry: throw CompanionLinkError.http(code, nil)
        case .connected: break
        }
        return try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: data)
    }

    /// `GET /v1/usage`, signed. Only for a Mac that lists `capabilityUsage`.
    static func usage(host: String, port: UInt16, credential: CompanionCredential, session: URLSession) async throws -> CompanionUsageReport {
        guard let base = baseURL(host: host, port: port) else { throw CompanionLinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.usagePath.dropFirst())))
        request.timeoutInterval = 10
        let (data, http) = try await signedData(request, credential: credential, session: session)
        let code = http?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw CompanionLinkError.unauthorized
        case .retry: throw CompanionLinkError.http(code, nil)
        case .connected: break
        }
        return try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: data)
    }

    /// `POST /v1/presence`. Best effort: a lost report is replaced by the next.
    static func sendPresence(
        _ report: CompanionPresence,
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        session: URLSession
    ) async {
        guard let base = baseURL(host: host, port: port) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/presence"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? CompanionWire.makeEncoder().encode(report)
        _ = try? await signedData(request, credential: credential, session: session)
    }

    /// Opens `GET /v1/events` and reads it until it ends. `onOpen` runs once
    /// the Mac accepted the stream; `onEvent` for every event, with the SSE id
    /// it came under. `onBytes` runs on every byte batch, heartbeats included,
    /// so a caller can tell a live stream from a silently dead one.
    static func streamEvents(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        client: String,
        lastEventID: String?,
        session: URLSession,
        onOpen: () async -> Void,
        onActivity: () -> Void = {},
        onHeartbeat: () -> Void = {},
        onUsage: (CompanionUsageReport) async -> Void = { _ in },
        onStatus: (CompanionStatus) async -> Void = { _ in },
        onEvent: (CompanionEvent, String?) async -> Void
    ) async throws {
        guard let base = baseURL(host: host, port: port) else { throw CompanionLinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/events"))
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(client, forHTTPHeaderField: CompanionWire.clientHeader)
        if let lastEventID { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        // An idle timeout, not a total one: the Mac sends a heartbeat every
        // 15 seconds, so 45 seconds of silence means the link is gone.
        request.timeoutInterval = 45
        sign(&request, credential: credential)
        let (bytes, response) = try await session.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401, isClockSkew(response as? HTTPURLResponse) { throw CompanionLinkError.clockSkew }
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw CompanionLinkError.unauthorized
        case .retry: throw CompanionLinkError.http(code, nil)
        case .connected: break
        }
        await onOpen()

        // Split on "\n" by hand: `AsyncBytes.lines` drops the blank lines
        // that end an SSE frame.
        var parser = CompanionSSE.Parser()
        var line = Data()
        for try await byte in bytes {
            if Task.isCancelled { return }
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                if line.count > 256 * 1024 { throw CompanionLinkError.message("Oversized event.") }
                continue
            }
            onActivity()
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            if text.hasPrefix(":") { onHeartbeat() }
            guard let message = parser.feed(line: text) else { continue }
            if message.event == CompanionSSE.statusEventName {
                if let status = try? CompanionWire.makeDecoder().decode(CompanionStatus.self, from: Data(message.data.utf8)) {
                    await onStatus(status)
                }
                continue
            }
            if message.event == CompanionSSE.usageEventName {
                if let report = try? CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: Data(message.data.utf8)) {
                    await onUsage(report)
                }
                continue
            }
            guard message.event == nil || message.event == CompanionSSE.eventName,
                  let event = try? CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(message.data.utf8))
            else { continue }
            await onEvent(event, parser.lastEventID)
        }
    }

    /// What the Mac said to an action request.
    enum ActionOutcome: Equatable, Sendable {
        case accepted(CompanionActionResponse)
        /// Refused or failed, with the Mac's reason and, for `429`, how many
        /// seconds to wait.
        case refused(status: Int, message: String, retryAfter: Int?)
    }

    /// `POST /v1/usage/refresh`.
    static func refreshUsage(host: String, port: UInt16, credential: CompanionCredential, session: URLSession) async throws -> ActionOutcome {
        try await postAction(CompanionWire.usageRefreshPath, body: Data("{}".utf8),
                             host: host, port: port, credential: credential, session: session)
    }

    /// `POST /v1/permissions/{requestID}` with a fresh nonce.
    static func answerPermission(
        requestID: String,
        decision: CompanionPermissionDecision,
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        session: URLSession
    ) async throws -> ActionOutcome {
        let body = try JSONEncoder().encode(CompanionPermissionAnswer(decision: decision, nonce: CompanionNonce.make()))
        return try await postAction(CompanionWire.permissionsPrefix + escaped(requestID), body: body,
                                    host: host, port: port, credential: credential, session: session)
    }

    /// `POST /v1/sessions/{sessionID}/reply` with a fresh nonce.
    static func sendReply(
        sessionID: String,
        presetID: String,
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        session: URLSession
    ) async throws -> ActionOutcome {
        let body = try JSONEncoder().encode(CompanionQuickReplyRequest(presetID: presetID, nonce: CompanionNonce.make()))
        return try await postAction(CompanionWire.sessionsPrefix + escaped(sessionID) + CompanionWire.replySuffix, body: body,
                                    host: host, port: port, credential: credential, session: session)
    }

    /// `GET /v1/poll`, signed: what changed since `lastEventID`.
    static func poll(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        lastEventID: String?,
        usageTag: String?,
        state: CompanionTransportState,
        session: URLSession
    ) async throws -> CompanionPollResponse {
        guard let base = baseURL(host: host, port: port) else { throw CompanionLinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.pollPath.dropFirst())))
        request.timeoutInterval = 10
        if let lastEventID { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        if let usageTag { request.setValue(usageTag, forHTTPHeaderField: CompanionWire.usageTagHeader) }
        request.setValue(state.rawValue, forHTTPHeaderField: CompanionWire.appStateHeader)
        let (data, http) = try await signedData(request, credential: credential, session: session)
        let code = http?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw CompanionLinkError.unauthorized
        case .retry: throw CompanionLinkError.http(code, nil)
        case .connected: break
        }
        return try CompanionWire.makeDecoder().decode(CompanionPollResponse.self, from: data)
    }

    /// `POST /v1/diagnostics`: the device's connection log, on the user's tap.
    static func sendDiagnostics(_ text: String, host: String, port: UInt16, credential: CompanionCredential, session: URLSession) async throws -> ActionOutcome {
        let body = try JSONEncoder().encode(CompanionDiagnosticsUpload(text: text))
        return try await postAction(CompanionWire.diagnosticsPath, body: body,
                                    host: host, port: port, credential: credential, session: session)
    }

    /// Ids go into a path: anything but the URL-safe characters is refused
    /// rather than escaped, so nothing a device holds can change the route.
    private static func escaped(_ id: String) -> String {
        id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" } ? id : "invalid"
    }

    private static func postAction(
        _ path: String,
        body: Data,
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        session: URLSession
    ) async throws -> ActionOutcome {
        guard let base = baseURL(host: host, port: port), let url = URL(string: path, relativeTo: base) else {
            throw CompanionLinkError.message("Bad address.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, http) = try await signedData(request, credential: credential, session: session)
        let status = http?.statusCode ?? 0
        if status == 401 { throw CompanionLinkError.unauthorized }
        if (200..<300).contains(status),
           let answer = try? CompanionWire.makeDecoder().decode(CompanionActionResponse.self, from: data) {
            return .accepted(answer)
        }
        let message = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            ?? "The Mac answered with HTTP \(status)."
        let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
        return .refused(status: status, message: message, retryAfter: retryAfter)
    }

    // MARK: Signing

    /// Signs a request (`CompanionSigning`): the token itself is never put
    /// on the wire, only an HMAC that is good for this request, once.
    static func sign(_ request: inout URLRequest, credential: CompanionCredential, now: Date = Date()) {
        let method = request.httpMethod ?? "GET"
        let path = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true)?.percentEncodedPath } ?? "/"
        let headers = CompanionSigning.headers(credential: credential, method: method,
                                               path: path.isEmpty ? "/" : path,
                                               body: request.httpBody ?? Data(), now: now)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(nil, forHTTPHeaderField: "Authorization")
    }

    static func isClockSkew(_ response: HTTPURLResponse?) -> Bool {
        response?.value(forHTTPHeaderField: CompanionSigning.authErrorHeader) == CompanionSigning.clockSkewError
    }

    /// Sends a signed request. A `401` for the clock is its own error, never
    /// "unpaired": the pairing is fine, the time is not.
    private static func signedData(
        _ request: URLRequest,
        credential: CompanionCredential,
        session: URLSession
    ) async throws -> (Data, HTTPURLResponse?) {
        var request = request
        sign(&request, credential: credential)
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        if http?.statusCode == 401, isClockSkew(http) { throw CompanionLinkError.clockSkew }
        return (data, http)
    }

    static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .networkConnectionLost, .timedOut, .cannotFindHost:
                return "The Mac is not reachable. Is Uncoil running with the bridge on, on the same Wi-Fi?"
            case .notConnectedToInternet:
                return "This device is not on a network."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Plug-ins

/// Where a link keeps the pairing and reads the token. The iPhone uses its App
/// Group and shared Keychain; the watch its own defaults and Keychain.
struct CompanionLinkStorage {
    var loadPairing: () -> CompanionPairedMac?
    var savePairing: (CompanionPairedMac) -> Void
    var readToken: () -> String?

    /// The device id and token requests are signed with.
    func credential() -> CompanionCredential? {
        guard let mac = loadPairing(), let token = readToken() else { return nil }
        return CompanionCredential(deviceID: mac.deviceID, token: token)
    }
}

/// Bonjour, where the platform allows it (the iPhone). The watch has none.
struct CompanionLinkDiscovery {
    /// Browses briefly and returns the bridge services seen.
    var browse: () async -> [CompanionServiceSighting]
    /// Resolves a service seen by the last `browse` to an address.
    var resolve: (_ serviceName: String) async -> (host: String, port: UInt16)?
}

/// Something that reports network changes, where the platform allows it.
@MainActor
protocol CompanionNetworkMonitoring: AnyObject {
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

// MARK: - The link

/// One connection to the paired Mac: find it, open the event stream, keep it
/// open.
///
/// The loop never gives up on a pairing because of the network. It finds the
/// Mac again wherever it went — Bonjour by Mac id where available, the last
/// address, the Mac's `.local` name, the rest of the port range — and waits
/// with backoff between rounds. Only a `401` from the paired Mac ends it
/// (`.revoked`).
@MainActor
final class CompanionLink {
    enum State: Equatable {
        case idle
        /// Looking for the Mac, or connecting to it.
        case searching
        case connected(host: String, port: UInt16)
        /// Nothing found this round; the next starts in `seconds` (sooner on
        /// a network change or `wake()`).
        case waiting(seconds: Int, reason: String)
        /// The Mac revoked this device.
        case revoked
        /// Nothing to connect with: no pairing or no token.
        case unpaired
    }

    /// Which client this is, sent as `X-Uncoil-Client` with the stream.
    let clientKind: String
    var onState: (State) -> Void = { _ in }
    var onEvent: (CompanionEvent) -> Void = { _ in }
    var onStatus: (CompanionStatus) -> Void = { _ in }
    /// A usage report, read on connect and pushed when it changes. Only from
    /// a Mac that lists `capabilityUsage`, and only for a link that set this.
    var onUsage: ((CompanionUsageReport) -> Void)?
    /// The presence report to send; `nil` sends none.
    var presence: () -> CompanionPresence? = { nil }
    /// After this much silence on an open stream (the Mac sends a heartbeat
    /// every 15 s), `wakeOrRefresh()` treats it as dead and reconnects.
    var staleAfter: TimeInterval = 40
    /// One line per thing the connection did — found, opened, closed and
    /// why, waiting, restarted — for a log the user can read. Addresses,
    /// states and error descriptions only: never a token or a signature.
    var onLog: (String) -> Void = { _ in }
    /// This device's current subnet key (`CompanionInterfaces.networkKey()`),
    /// nil without Wi-Fi. Set only where the device can read it and has no
    /// Bonjour (the watch): it is what decides a subnet scan and remembers
    /// which address worked on which network.
    var currentNetwork: (() -> String?)?
    /// Scans the subnet for the Mac with this id and returns where it
    /// answered. The watch supplies `CompanionScanner`; nil never scans.
    var rescan: ((_ macID: String) async -> (host: String, port: UInt16)?)?
    /// Stream only while the app is on screen and poll otherwise, with a
    /// Mac that offers `poll`. Off (always stream, as before) unless set —
    /// the watch sets it.
    var adaptiveTransport = false
    /// Repeat the presence report every minute while a stream is open. The
    /// watch sends one on open and on change only: a poll already says it.
    var presenceRepeats = true
    /// Low Power Mode: polls are spaced twice as far.
    var lowPower: () -> Bool = { false }
    /// More to say when a connection ends — the watch adds its scene phase,
    /// whether it has Wi-Fi, and its battery. Never a secret.
    var diagnosticsContext: () -> String? = { nil }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState(state) } }
    }
    private(set) var capabilities: Set<String> = []
    private(set) var lastEventID: String?
    private(set) var lastActivity: Date?
    /// Heartbeats seen on the current (or last) stream.
    private(set) var streamHeartbeats = 0

    private let storage: CompanionLinkStorage
    private let discovery: CompanionLinkDiscovery?
    private let monitor: CompanionNetworkMonitoring?
    private let session: URLSession
    private let portRange: ClosedRange<UInt16>
    private var loop: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var wakeup: CheckedContinuation<Void, Never>?
    private var wakeTimer: Task<Void, Never>?
    /// Which `pause` the pending wake-up belongs to. A cancelled loop's
    /// late wake-up must not cut short the next loop's wait.
    private var pauseGeneration = 0
    private var current: (host: String, port: UInt16)?
    private(set) var rediscovery = CompanionRediscoveryState()
    /// What the app is doing, for the transport.
    private(set) var transportState: CompanionTransportState = .active
    private(set) var deafStreams = CompanionDeafStreamTracker()
    /// The stream being read, while one is; cancelled to switch to polls.
    private var streamTask: Task<Void, Error>?
    private var switchingTransport = false
    /// Sleeping between polls.
    private var isPollWaiting = false
    private var pollSeconds = CompanionPollCadence.busy
    private var usageTag: String?
    /// Requests sent, for tests and the log: polls and streams opened.
    private(set) var pollCount = 0
    private(set) var streamOpenCount = 0
    /// The network the last round ran on, to notice a change between rounds.
    private var lastNetwork: String??
    /// The next round was asked for by the user (app opened, Reconnect).
    private var userInitiated = false
    /// Find Mac Again: scan on the next round whatever the schedule says.
    private var forceScan = false

    init(
        clientKind: String,
        storage: CompanionLinkStorage,
        discovery: CompanionLinkDiscovery? = nil,
        monitor: CompanionNetworkMonitoring? = nil,
        session: URLSession = CompanionBridgeClient.makeSession(),
        portRange: ClosedRange<UInt16> = CompanionWire.portRange
    ) {
        self.clientKind = clientKind
        self.storage = storage
        self.discovery = discovery
        self.monitor = monitor
        self.session = session
        self.portRange = portRange
    }

    var isRunning: Bool { loop != nil }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    func start() {
        guard loop == nil else { return wake() }
        onLog("start")
        monitor?.start { [weak self] in self?.networkChanged() }
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        if loop != nil { onLog("stop") }
        loop?.cancel()
        loop = nil
        stopPresence()
        fireWake()
        monitor?.stop()
        current = nil
        if state != .revoked, state != .unpaired { state = .idle }
    }

    /// Try again now: the app came to the front, or the user asked. A live
    /// stream is left alone.
    func wake() {
        if case .connected = state {
            // Between polls: ask now.
            if isPollWaiting { fireWake() }
            return
        }
        userInitiated = true
        fireWake()
    }

    /// The app went on or off screen. With `adaptiveTransport` an open
    /// stream gives way to polls, or the next poll gives way to a stream.
    func setTransportState(_ next: CompanionTransportState) {
        guard next != transportState else { return }
        transportState = next
        guard adaptiveTransport, isConnected else { return }
        let wanted = decideTransport()
        if streamTask != nil, wanted != .stream {
            onLog("switching to polls (\(next.rawValue))")
            switchingTransport = true
            streamTask?.cancel()
        } else if streamTask == nil, isPollWaiting, wanted == .stream || next == .active {
            fireWake()
        }
    }

    private func decideTransport(now: Date = Date()) -> CompanionTransport {
        guard adaptiveTransport else { return .stream }
        return CompanionTransportPlanner.decide(
            state: transportState,
            macSupportsPoll: capabilities.contains(CompanionWire.capabilityPoll),
            pollSeconds: lowPower() ? pollSeconds * 2 : pollSeconds,
            demotedUntil: deafStreams.demotedUntil,
            lowPower: lowPower(),
            now: now
        )
    }

    /// Find Mac Again: try now, and scan the subnet if the direct steps fail.
    func rescanNow() {
        forceScan = true
        guard loop != nil else { return start() }
        wake()
    }

    /// What to do when the app comes back to the front: try at once if not
    /// connected, and drop a stream that has been silent too long — after the
    /// screen was off it is often dead without knowing it yet.
    func wakeOrRefresh(now: Date = Date()) {
        guard loop != nil else { return start() }
        if case .connected = state {
            // Joined another network while away from the screen: the open
            // connection belongs to the old one.
            if let currentNetwork, let lastNetwork, lastNetwork != currentNetwork() {
                deafStreams.reset()
                return networkChanged()
            }
            if streamTask == nil {
                // Polling: the next poll now, and a stream if it is due.
                if isPollWaiting { fireWake() }
                return
            }
            if let lastActivity, now.timeIntervalSince(lastActivity) > staleAfter {
                onLog("stream silent for \(Int(now.timeIntervalSince(lastActivity))) s; reconnecting")
                restart()
            }
            return
        }
        // A loop that ended (revoked, or no pairing then) has nothing to
        // wake: start it again, so a fresh pairing or a Mac that took the
        // device back is tried.
        if state == .unpaired || state == .revoked, !isLooping {
            loop = nil
            return start()
        }
        userInitiated = true
        fireWake()
    }

    /// Drops the current stream and starts over — after a network change an
    /// open stream is usually dead without knowing it yet.
    func restart() {
        guard loop != nil else { return }
        loop?.cancel()
        stopPresence()
        fireWake()
        loop = Task { [weak self] in await self?.run() }
    }

    /// A new network is the most common reason the Mac moved.
    func networkChanged() {
        guard loop != nil else { return }
        onLog("network changed")
        if case .connected = state { restart() } else { wake() }
    }

    /// Finds the paired Mac once, without opening a stream — for a one-off
    /// request such as the iPhone asking for its watch's token.
    func findMac() async -> (host: String, port: UInt16)? {
        if case .connected(let host, let port) = state { return (host, port) }
        guard let mac = storage.loadPairing() else { return nil }
        if case .found(let host, let port, _) = await locate(mac) { return (host, port) }
        return nil
    }

    // MARK: Loop

    /// True while `run()` is executing; false once it returned for good
    /// (revoked, unpaired) even though `loop` still holds its task.
    private var isLooping = false

    private func run() async {
        isLooping = true
        defer { isLooping = false }
        var failures = 0
        while !Task.isCancelled {
            guard let mac = storage.loadPairing(), let credential = storage.credential() else {
                onLog("no pairing or token; stopped")
                state = .unpaired
                return
            }
            state = .searching
            let network = noteNetwork()
            let reason: String
            switch await locate(mac, network: network) {
            case .notFound(let why):
                reason = why
                if !Task.isCancelled { onLog("Mac not found: \(why)") }
            case .found(let host, let port, let serviceName):
                onLog("Mac found at \(host):\(port)")
                let remember: (CompanionStatus) -> Void = { [weak self] status in
                    guard let self else { return }
                    let updated = CompanionReconnectPlanner.remember(
                        self.storage.loadPairing() ?? mac, host: host, port: port, serviceName: serviceName, status: status,
                        network: network ?? nil
                    )
                    if updated != self.storage.loadPairing() { self.storage.savePairing(updated) }
                }
                do {
                    // A Mac known to put the snapshot in the stream, or to
                    // answer polls, needs no reads before them: the probe
                    // already proved its id.
                    let known = capabilities
                    let skipReads = adaptiveTransport
                        && (known.contains(CompanionWire.capabilityPoll) || known.contains(CompanionWire.capabilityStatusFrames))
                    if !skipReads {
                        let status = try await fetchStatus(host: host, port: port, credential: credential)
                        remember(status)
                        await fetchUsage(host: host, port: port, credential: credential)
                    }
                    rediscovery.connected()
                    try await hold(host: host, port: port, credential: credential, remember: remember) { failures = 0 }
                    reason = "The Mac closed the connection."
                    if !Task.isCancelled { onLog("stream ended: the Mac closed it") }
                } catch CompanionLinkError.unauthorized {
                    onLog("401 from the Mac: this device was revoked")
                    state = .revoked
                    return
                } catch {
                    reason = CompanionBridgeClient.describe(error)
                    if !Task.isCancelled { onLog("disconnected: \(Self.logDescription(error))\(disconnectDetails())") }
                }
            }
            if Task.isCancelled { return }
            current = nil
            failures += 1
            let seconds = CompanionReconnectPlanner.backoff(failures: failures, away: rediscovery.missedScans)
            onLog("retry in \(seconds) s (attempt \(failures))")
            await pause(seconds: seconds, reason: reason)
        }
    }

    private enum Located {
        case found(host: String, port: UInt16, serviceName: String?)
        case notFound(String)
    }

    private static let notReachable = "The Mac is not reachable. Is Uncoil running with the bridge on, on the same Wi-Fi?"

    /// Reads the network before a round; a change since the last round
    /// starts the scan schedule over. Returns nil when this link does not
    /// track networks, `.some(nil)` with no Wi-Fi.
    private func noteNetwork() -> String?? {
        guard let currentNetwork else { return nil }
        let now = currentNetwork()
        if let lastNetwork, lastNetwork != now {
            onLog("network changed: \(lastNetwork ?? "no Wi-Fi") → \(now ?? "no Wi-Fi")")
            rediscovery.networkChanged()
        }
        lastNetwork = .some(now)
        return .some(now)
    }

    /// Walks the planner's steps: Bonjour (where there is any), then every
    /// remembered address at once, then the port range on the main hosts,
    /// then — when `CompanionRediscoveryPlanner` says so — a subnet scan for
    /// the Mac's id.
    private func locate(_ mac: CompanionPairedMac, network: String?? = nil) async -> Located {
        let userAsked = userInitiated
        userInitiated = false
        let sightings = await discovery?.browse() ?? []
        let steps = CompanionReconnectPlanner.plan(
            for: mac, sightings: sightings, scanPorts: true, portRange: portRange, currentNetwork: network ?? nil
        )

        for case .bonjour(let name) in steps {
            if Task.isCancelled { return .notFound("Cancelled.") }
            guard let resolved = await discovery?.resolve(name) else { continue }
            let probe = await CompanionBridgeClient.probe(host: resolved.host, port: resolved.port, session: session, timeout: 4)
            if CompanionReconnectPlanner.identify(probe, expectedMacID: mac.macID, source: .bonjour) == .pairedMac {
                return .found(host: resolved.host, port: resolved.port, serviceName: name)
            }
        }

        // Every remembered address at once, short timeout: a dead address
        // costs two seconds, not four per address in a row.
        let direct = steps.compactMap { step -> (String, UInt16, CompanionCandidateSource)? in
            guard case .direct(let host, let port, let source) = step, source != .portScan else { return nil }
            return (host, port, source)
        }
        if let hit = await firstPairedMac(direct, expected: mac.macID, timeout: 2) {
            return .found(host: hit.0, port: hit.1, serviceName: nil)
        }

        let scan = steps.compactMap { step -> (String, UInt16, CompanionCandidateSource)? in
            guard case .direct(let host, let port, .portScan) = step else { return nil }
            return (host, port, .portScan)
        }
        if !scan.isEmpty, !Task.isCancelled,
           let hit = await firstPairedMac(scan, expected: mac.macID, timeout: 2) {
            return .found(host: hit.0, port: hit.1, serviceName: nil)
        }
        if Task.isCancelled { return .notFound("Cancelled.") }

        let force = forceScan
        forceScan = false
        let decision = CompanionRediscoveryPlanner.decide(
            hasMacID: mac.macID != nil, tracksNetwork: currentNetwork != nil && rescan != nil,
            currentNetwork: network ?? nil, state: rediscovery, userInitiated: userAsked, now: Date()
        )
        switch decision {
        case .noWifi:
            return .notFound("No Wi-Fi. The watch is using the iPhone's connection, where it cannot look for the Mac.")
        case .directOnly where !force:
            if let net = network ?? nil, rediscovery.lastScanNetwork == net, rediscovery.missedScans > 0 {
                return .notFound("Mac not found on \(net).")
            }
            return .notFound(Self.notReachable)
        case .scan, .directOnly:
            guard let macID = mac.macID, let rescan, let net = network ?? nil else { return .notFound(Self.notReachable) }
            onLog("scanning \(net) for the Mac")
            let found = await rescan(macID)
            if Task.isCancelled { return .notFound("Cancelled.") }
            if let found {
                // The scan matched the id from an unsigned hello; the probe
                // proves it again before anything signed is sent there.
                let probe = await CompanionBridgeClient.probe(host: found.host, port: found.port, session: session, timeout: 2)
                if CompanionReconnectPlanner.identify(probe, expectedMacID: macID, source: .subnetScan) == .pairedMac {
                    rediscovery.scanned(network: net, at: Date(), found: true)
                    onLog("scan found the Mac at \(found.host):\(found.port)")
                    return .found(host: found.host, port: found.port, serviceName: nil)
                }
            }
            rediscovery.scanned(network: net, at: Date(), found: false)
            onLog("scan of \(net) found no Mac with this id")
            return .notFound("Mac not found on \(net).")
        }
    }

    /// Probes these at once and returns the first that proves to be the
    /// paired Mac.
    private func firstPairedMac(
        _ targets: [(String, UInt16, CompanionCandidateSource)],
        expected: String?,
        timeout: TimeInterval
    ) async -> (String, UInt16)? {
        guard !targets.isEmpty else { return nil }
        let session = self.session
        return await withTaskGroup(of: (String, UInt16)?.self) { group in
            for (host, port, source) in targets {
                group.addTask {
                    let probe = await CompanionBridgeClient.probe(host: host, port: port, session: session, timeout: timeout)
                    let verdict = CompanionReconnectPlanner.identify(probe, expectedMacID: expected, source: source)
                    return verdict == .pairedMac ? (host, port) : nil
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    /// Waits for the backoff, or less if `wake()` comes first.
    private func pause(seconds: Int, reason: String?) async {
        if let reason { state = .waiting(seconds: seconds, reason: reason) }
        pauseGeneration += 1
        let generation = pauseGeneration
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { return continuation.resume() }
                wakeup = continuation
                wakeTimer = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                    self?.fireWake(generation: generation)
                }
            }
        } onCancel: { [weak self] in
            // Runs later, on the main actor: by then `restart()` may have
            // started a new loop that is pausing on its own. Wake only this
            // pause, never that one.
            Task { @MainActor in self?.fireWake(generation: generation) }
        }
    }

    /// Wakes the pause numbered `generation`, if it is still the one waiting.
    private func fireWake(generation: Int) {
        guard generation == pauseGeneration else { return }
        fireWake()
    }

    /// For tests: how many pauses have begun.
    var pauseCount: Int { pauseGeneration }

    /// An error, for the log: the description plus the URL error code, which
    /// says more than the sentence when reading a log afterwards.
    static func logDescription(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "\(CompanionBridgeClient.describe(error)) (URLError \(urlError.code.rawValue))"
        }
        if let linkError = error as? CompanionLinkError, case .http(let status, _) = linkError {
            return "HTTP \(status)"
        }
        return CompanionBridgeClient.describe(error)
    }

    /// "; silent 46 s, 3 heartbeats; inactive, Wi-Fi yes, battery 71%"
    private func disconnectDetails(now: Date = Date()) -> String {
        var parts: [String] = []
        if let lastActivity {
            parts.append("silent \(Int(now.timeIntervalSince(lastActivity))) s, \(streamHeartbeats) heartbeats")
        }
        if let context = diagnosticsContext() { parts.append(context) }
        return parts.isEmpty ? "" : "; " + parts.joined(separator: "; ")
    }

    private func fireWake() {
        wakeTimer?.cancel()
        wakeTimer = nil
        let continuation = wakeup
        wakeup = nil
        continuation?.resume()
    }

    // MARK: Requests

    private func fetchStatus(host: String, port: UInt16, credential: CompanionCredential) async throws -> CompanionStatus {
        let status = try await CompanionBridgeClient.status(host: host, port: port, credential: credential, session: session)
        capabilities = Set(status.capabilities)
        onStatus(status)
        return status
    }

    /// Reads `/v1/usage` when the Mac offers it and someone listens. Best
    /// effort: the stream pushes the next change anyway.
    private func fetchUsage(host: String, port: UInt16, credential: CompanionCredential) async {
        guard let onUsage, capabilities.contains(CompanionWire.capabilityUsage),
              let report = try? await CompanionBridgeClient.usage(host: host, port: port, credential: credential, session: session)
        else { return }
        onUsage(report)
    }

    /// Re-reads `/v1/usage` on the current connection, if any.
    func refreshUsage() async {
        guard let current, let credential = storage.credential() else { return }
        await fetchUsage(host: current.host, port: current.port, credential: credential)
    }

    /// Runs an action request on the current connection. Not connected is
    /// an error the caller shows; a `401` ends the pairing as everywhere else.
    func perform(
        _ action: (_ host: String, _ port: UInt16, _ credential: CompanionCredential, _ session: URLSession) async throws -> CompanionBridgeClient.ActionOutcome
    ) async throws -> CompanionBridgeClient.ActionOutcome {
        guard let current, let credential = storage.credential() else {
            throw CompanionLinkError.message("Not connected to the Mac.")
        }
        do {
            return try await action(current.host, current.port, credential, session)
        } catch CompanionLinkError.unauthorized {
            restart()
            throw CompanionLinkError.unauthorized
        }
    }

    /// Re-reads `/v1/status` on the current connection, if any.
    func refreshStatus() async {
        guard let current, let credential = storage.credential() else { return }
        _ = try? await fetchStatus(host: current.host, port: current.port, credential: credential)
    }

    /// Holds the connection: a stream or polls, as `decideTransport` says,
    /// switching between them without finding the Mac again. Returns when
    /// the Mac closed a stream; throws when a request failed.
    private func hold(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        remember: @escaping (CompanionStatus) -> Void,
        onUp: @escaping () -> Void
    ) async throws {
        while !Task.isCancelled {
            switch decideTransport() {
            case .stream:
                do {
                    try await streamOnce(host: host, port: port, credential: credential, remember: remember, onOpen: onUp)
                    if switchingTransport {
                        switchingTransport = false
                        continue
                    }
                    return
                } catch where switchingTransport {
                    switchingTransport = false
                    continue
                } catch let error as URLError where error.code == .timedOut && adaptiveTransport {
                    deafStreams.streamEnded(timedOut: true, heartbeats: streamHeartbeats, at: Date())
                    let demoted = deafStreams.isDemoted(at: Date())
                    onLog("stream timed out\(disconnectDetails())"
                          + (demoted ? "; streams are deaf here, polling for 10 min" : ""))
                    // A Mac that offers polls is asked again at once — by
                    // poll when streams turned out deaf.
                    guard capabilities.contains(CompanionWire.capabilityPoll) else { throw error }
                    continue
                }
            case .poll(let seconds):
                try await pollOnce(host: host, port: port, credential: credential, remember: remember)
                onUp()
                isPollWaiting = true
                await pause(seconds: seconds, reason: nil)
                isPollWaiting = false
            }
        }
    }

    /// One `GET /v1/poll`: events, snapshot, usage when it changed.
    private func pollOnce(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        remember: (CompanionStatus) -> Void
    ) async throws {
        let answer = try await CompanionBridgeClient.poll(
            host: host, port: port, credential: credential, lastEventID: lastEventID,
            usageTag: usageTag, state: transportState, session: session
        )
        pollCount += 1
        let wasConnected = isConnected
        current = (host, port)
        lastActivity = Date()
        capabilities = Set(answer.status.capabilities)
        pollSeconds = CompanionPollCadence.clamp(answer.nextPollSeconds)
        if !wasConnected {
            onLog("polling \(host):\(port) every \(pollSeconds) s")
            state = .connected(host: host, port: port)
        }
        onStatus(answer.status)
        remember(answer.status)
        if let usage = answer.usage { onUsage?(usage) }
        usageTag = answer.usageTag
        for item in answer.events {
            lastEventID = item.id
            onEvent(item.event)
        }
        if let latest = answer.lastEventID { lastEventID = latest }
    }

    /// Asks the Mac once — for a background refresh. Finds it first when
    /// not connected. False when it could not be reached.
    @discardableResult
    func pollNow() async -> Bool {
        guard let credential = storage.credential() else { return false }
        guard let target = await findMac() else { return false }
        do {
            try await pollOnce(host: target.host, port: target.port, credential: credential) { _ in }
            return true
        } catch {
            onLog("refresh failed: \(Self.logDescription(error))")
            return false
        }
    }

    /// Reads one stream until it ends, in a task of its own so that a
    /// switch to polls can end it without ending the loop.
    private func streamOnce(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        remember: @escaping (CompanionStatus) -> Void,
        onOpen: @escaping () -> Void
    ) async throws {
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.stream(host: host, port: port, credential: credential, remember: remember, onOpen: onOpen)
        }
        streamTask = task
        defer { streamTask = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        if adaptiveTransport, !switchingTransport {
            deafStreams.streamEnded(timedOut: false, heartbeats: streamHeartbeats, at: Date())
        }
    }

    private func stream(
        host: String,
        port: UInt16,
        credential: CompanionCredential,
        remember: @escaping (CompanionStatus) -> Void,
        onOpen: @escaping () -> Void
    ) async throws {
        defer { stopPresence() }
        let frames = capabilities.contains(CompanionWire.capabilityStatusFrames)
        try await CompanionBridgeClient.streamEvents(
            host: host,
            port: port,
            credential: credential,
            client: clientKind,
            lastEventID: lastEventID,
            session: session,
            onOpen: {
                current = (host, port)
                lastActivity = Date()
                streamHeartbeats = 0
                streamOpenCount += 1
                onLog("stream open at \(host):\(port)\(lastEventID == nil ? "" : ", resuming")")
                state = .connected(host: host, port: port)
                onOpen()
                startPresence()
            },
            onActivity: { lastActivity = Date() },
            onHeartbeat: { streamHeartbeats += 1 },
            onUsage: { report in onUsage?(report) },
            onStatus: { status in
                capabilities = Set(status.capabilities)
                onStatus(status)
                remember(status)
            },
            onEvent: { event, id in
                if let id { lastEventID = id }
                onEvent(event)
                // Keep the snapshot honest: an answered request leaves the
                // list. A Mac that sends status frames says so itself.
                if !frames && !capabilities.contains(CompanionWire.capabilityStatusFrames) {
                    _ = try? await fetchStatus(host: host, port: port, credential: credential)
                }
            }
        )
    }

    // MARK: Presence

    private func startPresence() {
        presenceTask?.cancel()
        let repeats = presenceRepeats
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendPresence()
                guard repeats else { return }
                try? await Task.sleep(nanoseconds: UInt64(CompanionWire.presenceInterval * 1_000_000_000))
            }
        }
    }

    private func stopPresence() {
        presenceTask?.cancel()
        presenceTask = nil
    }

    /// A one-off report, for a watch or app-state change. Nothing is sent
    /// while no stream is open.
    func reportPresence() {
        // A poll carries the state itself.
        guard case .connected = state, streamTask != nil || !adaptiveTransport else { return }
        Task { [weak self] in await self?.sendPresence() }
    }

    private func sendPresence() async {
        guard capabilities.contains(CompanionWire.capabilityPresence),
              let current, let credential = storage.credential(),
              let report = presence() else { return }
        await CompanionBridgeClient.sendPresence(report, host: current.host, port: current.port, credential: credential, session: session)
    }
}
