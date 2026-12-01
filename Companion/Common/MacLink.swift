import Foundation
import Network

/// One connection to the paired Mac: find it, open the event stream, keep it
/// open. Used by the app while it is on screen and by the Local Push extension
/// while the iPhone is on a listed Wi-Fi network.
///
/// The loop never gives up on a pairing because of the network. It finds the
/// Mac again wherever it went — Bonjour by Mac id, the last address, the Mac's
/// `.local` name, the rest of the port range — and waits with backoff between
/// rounds. Only a `401` from the paired Mac ends it (`.revoked`).
@MainActor
final class MacLink {
    enum State: Equatable {
        case idle
        /// Looking for the Mac, or connecting to it.
        case searching
        case connected(host: String, port: UInt16)
        /// Nothing found this round; the next starts in `seconds` (sooner on
        /// a network change).
        case waiting(seconds: Int, reason: String)
        /// The Mac revoked this phone.
        case revoked
        /// Nothing to connect with: no pairing or no token.
        case unpaired
    }

    /// Which client this is, sent as `X-Uncoil-Client` with the stream.
    let clientKind: String
    var onState: (State) -> Void = { _ in }
    var onEvent: (CompanionEvent) -> Void = { _ in }
    var onStatus: (CompanionStatus) -> Void = { _ in }
    /// The presence report to send; `nil` sends none.
    var presence: () -> CompanionPresence? = { nil }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState(state) } }
    }
    private(set) var capabilities: Set<String> = []
    private(set) var lastEventID: String?

    private let session: URLSession
    private var loop: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var wakeup: CheckedContinuation<Void, Never>?
    private var wakeTimer: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var pathSignature: String?
    private var current: (host: String, port: UInt16)?

    init(clientKind: String) {
        self.clientKind = clientKind
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
    }

    var isRunning: Bool { loop != nil }

    func start() {
        guard loop == nil else { return wake() }
        startPathMonitor()
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        stopPresence()
        fireWake()
        pathMonitor?.cancel()
        pathMonitor = nil
        pathSignature = nil
        current = nil
        if state != .revoked, state != .unpaired { state = .idle }
    }

    /// Try again now: the app came to the foreground, the network changed, or
    /// the user asked. A live stream is left alone.
    func wake() {
        if case .connected = state { return }
        fireWake()
    }

    /// Drops the current stream and starts over — for a network change, after
    /// which an open stream is usually dead without knowing it yet.
    func restart() {
        guard loop != nil else { return }
        loop?.cancel()
        stopPresence()
        fireWake()
        loop = Task { [weak self] in await self?.run() }
    }

    // MARK: Loop

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            guard let mac = PairingStore.load(), let token = TokenStore.read() else {
                state = .unpaired
                return
            }
            state = .searching
            let reason: String
            switch await locate(mac, token: token) {
            case .revoked:
                state = .revoked
                return
            case .notFound(let why):
                reason = why
            case .found(let host, let port, let serviceName):
                do {
                    let status = try await fetchStatus(host: host, port: port, token: token)
                    let updated = CompanionReconnectPlanner.remember(
                        PairingStore.load() ?? mac, host: host, port: port, serviceName: serviceName, status: status
                    )
                    if updated != PairingStore.load() { PairingStore.save(updated) }
                    try await stream(host: host, port: port, token: token) { failures = 0 }
                    reason = "The Mac closed the connection."
                } catch LinkError.unauthorized {
                    state = .revoked
                    return
                } catch {
                    reason = Self.describe(error)
                }
            }
            if Task.isCancelled { return }
            current = nil
            failures += 1
            await pause(seconds: CompanionReconnectPlanner.backoff(failures: failures), reason: reason)
        }
    }

    private enum Located {
        case found(host: String, port: UInt16, serviceName: String?)
        case revoked
        case notFound(String)
    }

    /// Walks the planner's steps: Bonjour, the last address, the `.local`
    /// name, then the port range all at once.
    private func locate(_ mac: CompanionPairedMac, token: String) async -> Located {
        let seen = await MacLocator.browse()
        let endpoints = Dictionary(seen.map { ($0.sighting.name, $0.endpoint) }, uniquingKeysWith: { a, _ in a })
        let steps = CompanionReconnectPlanner.plan(for: mac, sightings: seen.map(\.sighting), scanPorts: true)

        for step in steps where step.source != .portScan {
            if Task.isCancelled { return .notFound("Cancelled.") }
            let target: (host: String, port: UInt16, service: String?)
            switch step {
            case .bonjour(let name):
                guard let endpoint = endpoints[name],
                      let resolved = try? await MacLocator.resolve(endpoint) else { continue }
                target = (resolved.host, resolved.port, name)
            case .direct(let host, let port, _):
                target = (host, port, nil)
            }
            let probe = await MacLocator.probe(host: target.host, port: target.port, session: session, timeout: 4)
            if CompanionReconnectPlanner.identify(probe, expectedMacID: mac.macID, source: step.source) == .pairedMac {
                return .found(host: target.host, port: target.port, serviceName: target.service)
            }
        }

        let scan = steps.compactMap { step -> (String, UInt16)? in
            guard case .direct(let host, let port, .portScan) = step else { return nil }
            return (host, port)
        }
        guard !scan.isEmpty, !Task.isCancelled else {
            return .notFound("The Mac is not reachable. Is Uncoil running with the bridge on, on the same network?")
        }
        let session = self.session
        let expected = mac.macID
        let hit: (String, UInt16)? = await withTaskGroup(of: (String, UInt16)?.self) { group in
            for (host, port) in scan {
                group.addTask {
                    let probe = await MacLocator.probe(host: host, port: port, session: session, timeout: 2)
                    let verdict = CompanionReconnectPlanner.identify(probe, expectedMacID: expected, source: .portScan)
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
        if let hit { return .found(host: hit.0, port: hit.1, serviceName: nil) }
        return .notFound("The Mac is not reachable. Is Uncoil running with the bridge on, on the same network?")
    }

    /// Waits for the backoff, or less if `wake()` comes first.
    private func pause(seconds: Int, reason: String) async {
        state = .waiting(seconds: seconds, reason: reason)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { return continuation.resume() }
                wakeup = continuation
                wakeTimer = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                    self?.fireWake()
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.fireWake() }
        }
    }

    private func fireWake() {
        wakeTimer?.cancel()
        wakeTimer = nil
        let continuation = wakeup
        wakeup = nil
        continuation?.resume()
    }

    // MARK: Network changes

    /// A new network is the most common reason the Mac moved. Retry at once,
    /// and drop a stream that may have died with the old path.
    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = path.status == .satisfied
                ? path.availableInterfaces.map(\.name).joined(separator: ",") + (path.gateways.map { "\($0)" }.joined())
                : "offline"
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.pathChanged(signature: signature, satisfied: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "uncoil.companion.path"))
        pathMonitor = monitor
    }

    private func pathChanged(signature: String, satisfied: Bool) {
        defer { pathSignature = signature }
        guard let previous = pathSignature, previous != signature, satisfied else { return }
        if case .connected = state { restart() } else { wake() }
    }

    // MARK: Requests

    private func fetchStatus(host: String, port: UInt16, token: String) async throws -> CompanionStatus {
        guard let base = MacLocator.baseURL(host: host, port: port) else { throw LinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/status"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw LinkError.unauthorized
        case .retry: throw LinkError.http(code)
        case .connected: break
        }
        let status = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: data)
        capabilities = Set(status.capabilities)
        onStatus(status)
        return status
    }

    /// Re-reads `/v1/status` on the current connection, if any.
    func refreshStatus() async {
        guard let current, let token = TokenStore.read() else { return }
        _ = try? await fetchStatus(host: current.host, port: current.port, token: token)
    }

    private func stream(host: String, port: UInt16, token: String, onOpen: () -> Void) async throws {
        guard let base = MacLocator.baseURL(host: host, port: port) else { throw LinkError.message("Bad address.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/events"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(clientKind, forHTTPHeaderField: CompanionWire.clientHeader)
        if let lastEventID { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        // An idle timeout, not a total one: the Mac sends a heartbeat every
        // 15 seconds, so 45 seconds of silence means the link is gone.
        request.timeoutInterval = 45
        let (bytes, response) = try await session.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch CompanionReconnectPlanner.outcome(status: code) {
        case .revoked: throw LinkError.unauthorized
        case .retry: throw LinkError.http(code)
        case .connected: break
        }
        current = (host, port)
        state = .connected(host: host, port: port)
        onOpen()
        startPresence()
        defer { stopPresence() }

        // Split on "\n" by hand: `AsyncBytes.lines` drops the blank lines
        // that end an SSE frame.
        var parser = CompanionSSE.Parser()
        var line = Data()
        for try await byte in bytes {
            if Task.isCancelled { return }
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                if line.count > 256 * 1024 { throw LinkError.message("Oversized event.") }
                continue
            }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            guard let message = parser.feed(line: text) else { continue }
            if let id = parser.lastEventID { lastEventID = id }
            guard message.event == nil || message.event == CompanionSSE.eventName,
                  let event = try? CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(message.data.utf8))
            else { continue }
            onEvent(event)
            // Keep the snapshot honest: an answered request leaves the list.
            _ = try? await fetchStatus(host: host, port: port, token: token)
        }
    }

    // MARK: Presence

    private func startPresence() {
        presenceTask?.cancel()
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendPresence()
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
        guard case .connected = state else { return }
        Task { [weak self] in await self?.sendPresence() }
    }

    private func sendPresence() async {
        guard capabilities.contains(CompanionWire.capabilityPresence),
              let current, let token = TokenStore.read(),
              let report = presence(),
              let base = MacLocator.baseURL(host: current.host, port: current.port) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/presence"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? CompanionWire.makeEncoder().encode(report)
        // Best effort: a lost report is replaced by the next one.
        _ = try? await session.data(for: request)
    }

    static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .networkConnectionLost, .timedOut, .cannotFindHost:
                return "The Mac is not reachable. Is Uncoil running with the bridge on, on the same network?"
            case .notConnectedToInternet:
                return "This iPhone is not on a network."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
