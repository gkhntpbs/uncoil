import Foundation
import Network

/// The networking half of finding the paired Mac: Bonjour browsing and
/// resolving, and the unauthenticated identity probe. What to try, and what an
/// answer means, is decided by `CompanionReconnectPlanner` in the shared
/// sources, where the Mac's unit suite covers it.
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
        var trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(":"), !trimmed.hasPrefix("[") {
            trimmed = "[\(trimmed.replacingOccurrences(of: "%", with: "%25"))]"
        }
        return URL(string: "http://\(trimmed):\(port)")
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
                        finish(.failure(LinkError.message("Could not read the Mac's address.")))
                    }
                case .failed(let error), .waiting(let error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(LinkError.message("The Mac did not answer in time.")))
            }
        }
    }

    // MARK: Probing

    /// Asks `GET /v1/status` without a token. The bridge answers `401` with its
    /// id in a header, which is all the probe wants: the token is sent only
    /// once the answer shows it is the paired Mac.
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
}

enum LinkError: LocalizedError {
    case message(String)
    case unauthorized
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .unauthorized: "This iPhone is no longer paired with the Mac. Pair it again."
        case .http(let status): "The Mac answered with HTTP \(status)."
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
