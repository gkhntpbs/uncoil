import Foundation
import Network

/// The socket side of the bridge: an `NWListener` serving a tiny HTTP/1.1
/// subset, advertised over Bonjour.
///
/// Everything runs on the main queue. The traffic is a handful of small
/// requests and an event every few minutes, and keeping it on the main actor
/// means the bridge's state needs no locks and no hops.
@MainActor
final class CompanionListener {
    static let maxConnections = 12
    /// A request that has not arrived whole by then is dropped.
    static let requestTimeout: TimeInterval = 10

    var onState: (CompanionBridge.RunState) -> Void = { _ in }

    private var ports: [UInt16]
    private let loopbackOnly: Bool
    private let serviceName: String?
    private let macID: String
    private weak var bridge: CompanionBridge?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: CompanionConnection] = [:]
    private var stopped = false

    init(ports: [UInt16], loopbackOnly: Bool, serviceName: String?, macID: String, bridge: CompanionBridge) {
        self.ports = ports
        self.loopbackOnly = loopbackOnly
        self.serviceName = serviceName
        self.macID = macID
        self.bridge = bridge
    }

    func start() {
        tryNextPort(lastError: nil)
    }

    func stop() {
        stopped = true
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.close() }
        connections.removeAll()
    }

    private func tryNextPort(lastError: String?) {
        guard !stopped else { return }
        guard !ports.isEmpty else {
            onState(.failed(lastError ?? "No free port in \(CompanionWire.portRange)"))
            return
        }
        let candidate = ports.removeFirst()
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let port = NWEndpoint.Port(rawValue: candidate) ?? .any
        let listener: NWListener
        do {
            if loopbackOnly {
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
                listener = try NWListener(using: parameters)
            } else if candidate == 0 {
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: port)
            }
        } catch {
            tryNextPort(lastError: error.localizedDescription)
            return
        }
        if let serviceName {
            // The Mac id lets a paired phone recognise this service whatever
            // its name, address or port.
            let txt = NWTXTRecord(["v": String(CompanionWire.version), CompanionWire.txtMacIDKey: macID])
            listener.service = NWListener.Service(
                name: serviceName,
                type: CompanionWire.serviceType,
                txtRecord: txt.data
            )
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .ready:
                    self.onState(.running(port: listener.port?.rawValue ?? candidate))
                case .failed(let error):
                    listener.cancel()
                    self.listener = nil
                    self.tryNextPort(lastError: error.localizedDescription)
                case .waiting(let error):
                    // A taken port can surface as "waiting" rather than
                    // "failed"; either way this port is not ours.
                    guard case .posix(.EADDRINUSE) = error else { break }
                    listener.cancel()
                    self.listener = nil
                    self.tryNextPort(lastError: error.localizedDescription)
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func accept(_ nw: NWConnection) {
        guard !stopped, connections.count < Self.maxConnections, let bridge else {
            nw.cancel()
            return
        }
        let connection = CompanionConnection(connection: nw, bridge: bridge)
        connection.onClose = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.connections.removeValue(forKey: ObjectIdentifier(connection))
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }
}

/// One accepted connection: reads one request, then either answers and
/// closes, or turns into an event stream until either side hangs up.
@MainActor
final class CompanionConnection: CompanionStreamClient {
    var onClose: () -> Void = {}

    private let connection: NWConnection
    private weak var bridge: CompanionBridge?
    private var buffer = Data()
    private var isStreaming = false
    private var isClosed = false
    private var timeout: Timer?

    init(connection: NWConnection, bridge: CompanionBridge) {
        self.connection = connection
        self.bridge = bridge
    }

    /// The peer's address, for rate limiting. Port excluded: one host is one
    /// host however many sockets it opens.
    private var remote: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "\(connection.endpoint)"
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed(let error): self?.finish(reason: "connection failed: \(error.localizedDescription)")
                case .cancelled: self?.finish(reason: "connection cancelled")
                default: break
                }
            }
        }
        timeout = Timer.scheduledTimer(withTimeInterval: CompanionListener.requestTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isStreaming else { return }
                self.close()
            }
        }
        connection.start(queue: .main)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                if let data, !data.isEmpty, !self.isStreaming { self.consume(data) }
                if let error {
                    self.close(reason: "receive failed: \(error.localizedDescription)")
                } else if isComplete {
                    self.close(reason: "the device closed the connection")
                } else if !self.isClosed {
                    // A stream keeps reading so a hang-up is noticed at once.
                    self.receive()
                }
            }
        }
    }

    private func consume(_ data: Data) {
        bridge?.rawRequestTap?(data)
        buffer.append(data)
        switch CompanionHTTPParser.parse(buffer) {
        case .incomplete:
            return
        case .invalid(let status):
            respond(.error(status, CompanionHTTPResponse.reason(status).lowercased()))
        case .complete(let request):
            buffer.removeAll()
            guard let bridge else { return close() }
            switch bridge.route(request, remote: remote) {
            case .respond(let response):
                respond(response)
            case .stream(let deviceID, let lastEventID, let client):
                isStreaming = true
                timeout?.invalidate()
                connection.send(content: CompanionHTTPResponse.eventStreamHead(macID: bridge.macID), completion: .contentProcessed { _ in })
                bridge.attach(self, deviceID: deviceID, lastEventID: lastEventID, kind: client)
            }
        }
    }

    private func respond(_ response: CompanionHTTPResponse) {
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    func write(_ data: Data) {
        guard !isClosed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            MainActor.assumeIsolated { self?.close(reason: "send failed: \(error.localizedDescription)") }
        })
    }

    func close() {
        close(reason: "closed by the Mac")
    }

    private func close(reason: String) {
        guard !isClosed else { return }
        connection.cancel()
        finish(reason: reason)
    }

    private func finish(reason: String) {
        guard !isClosed else { return }
        isClosed = true
        timeout?.invalidate()
        timeout = nil
        bridge?.detach(self, reason: reason)
        onClose()
    }
}
