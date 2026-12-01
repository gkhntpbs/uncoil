import Foundation
import Network

/// The iPhone's half of finding the paired Mac: Bonjour browsing and
/// resolving, and watching the network path. Network framework, so iPhone
/// only — watchOS blocks both for an ordinary app (TN3135). The requests
/// themselves, and what to try in what order, are in the shared sources
/// (`CompanionLink`, `CompanionReconnectPlanner`), where the Mac's unit suite
/// covers them.
enum MacLocator {
    // MARK: Addresses

    static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        // An IPv4 address needs no interface scope in a URL; drop "%en0".
        case .ipv4(let address): String("\(address)".split(separator: "%").first ?? "")
        case .ipv6(let address): "\(address)"
        case .name(let name, _): name
        @unknown default: "\(host)"
        }
    }

    static func baseURL(host: String, port: UInt16) -> URL? {
        CompanionBridgeClient.baseURL(host: host, port: port)
    }

    // MARK: Bonjour

    /// One browse result: what the planner needs, and the endpoint to resolve.
    struct Sighting: Sendable {
        var sighting: CompanionServiceSighting
        var endpoint: NWEndpoint
    }

    /// The Mac id from a browse result's TXT record, if it has one.
    static func macID(from metadata: NWBrowser.Result.Metadata) -> String? {
        guard case .bonjour(let record) = metadata, let id = record[CompanionWire.txtMacIDKey], !id.isEmpty else { return nil }
        return id
    }

    /// Browses for `duration` seconds and returns what was seen. An empty list
    /// when Local Network access is off or Bonjour is filtered.
    static func browse(for duration: TimeInterval = 2) async -> [Sighting] {
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: CompanionWire.serviceType, domain: nil),
            using: .tcp
        )
        let box = SightingBox()
        browser.browseResultsChangedHandler = { results, _ in
            box.set(results.compactMap { result -> Sighting? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return Sighting(
                    sighting: CompanionServiceSighting(name: name, macID: macID(from: result.metadata)),
                    endpoint: result.endpoint
                )
            })
        }
        let queue = DispatchQueue(label: "uncoil.companion.browse")
        browser.start(queue: queue)
        try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
        browser.cancel()
        return box.get()
    }

    /// Opens a throwaway connection to a Bonjour service to learn its address.
    /// IPv4 is asked for so the URL needs no scope id.
    static func resolve(_ endpoint: NWEndpoint, timeout: TimeInterval = 5) async throws -> (host: String, port: UInt16) {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "uncoil.companion.resolve")
        return try await withCheckedThrowingContinuation { continuation in
            // The state handler and the timeout race; whichever is first
            // resumes the continuation, exactly once.
            let once = Once()
            let finish: @Sendable (Result<(host: String, port: UInt16), Error>) -> Void = { result in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint {
                        finish(.success((hostString(host), port.rawValue)))
                    } else {
                        finish(.failure(CompanionLinkError.message("Could not read the Mac's address.")))
                    }
                case .failed(let error), .waiting(let error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(CompanionLinkError.message("The Mac did not answer in time.")))
            }
        }
    }
}

private final class SightingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [MacLocator.Sighting] = []
    func set(_ new: [MacLocator.Sighting]) { lock.lock(); value = new; lock.unlock() }
    func get() -> [MacLocator.Sighting] { lock.lock(); defer { lock.unlock() }; return value }
}

/// A one-shot latch.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

extension CompanionLinkDiscovery {
    /// Bonjour discovery for the iPhone app and its Local Push extension.
    /// `resolve` reads the endpoints the last `browse` saw.
    static func bonjour() -> CompanionLinkDiscovery {
        let seen = SightingBox()
        return CompanionLinkDiscovery(
            browse: {
                let found = await MacLocator.browse()
                seen.set(found)
                return found.map(\.sighting)
            },
            resolve: { name in
                guard let endpoint = seen.get().first(where: { $0.sighting.name == name })?.endpoint else { return nil }
                return try? await MacLocator.resolve(endpoint)
            }
        )
    }
}

/// Reports a change of network (a new Wi-Fi, Wi-Fi coming back) to the link,
/// which retries at once and drops a stream that may have died with the old
/// path.
@MainActor
final class NetworkPathMonitor: CompanionNetworkMonitoring {
    private var monitor: NWPathMonitor?
    private var signature: String?

    func start(onChange: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let signature = satisfied
                ? path.availableInterfaces.map(\.name).joined(separator: ",") + (path.gateways.map { "\($0)" }.joined())
                : "offline"
            Task { @MainActor in
                guard let self else { return }
                defer { self.signature = signature }
                guard let previous = self.signature, previous != signature, satisfied else { return }
                onChange()
            }
        }
        monitor.start(queue: DispatchQueue(label: "uncoil.companion.path"))
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        signature = nil
    }
}
