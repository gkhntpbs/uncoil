import Foundation
import Network
import Security

/// The bearer token, in the Keychain only. Never in UserDefaults, never logged.
enum TokenStore {
    private static let service = "com.gokhantopbas.uncoil.companion.token"
    private static let account = "bridge"

    static func save(_ token: String) {
        delete()
        SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary, nil)
    }

    static func read() -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ] as CFDictionary)
    }
}

/// A Mac advertising the bridge on the local network.
struct DiscoveredMac: Identifiable, Hashable {
    var name: String
    var endpoint: NWEndpoint
    var id: String { name }
}

/// Bonjour discovery of `_uncoil-watch._tcp`, and resolving a result to the
/// host and port a URL needs.
@MainActor
final class BonjourBrowser: ObservableObject {
    @Published private(set) var macs: [DiscoveredMac] = []
    @Published private(set) var problem: String?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(
            for: .bonjour(type: CompanionWire.serviceType, domain: nil),
            using: .tcp
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> DiscoveredMac? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredMac(name: name, endpoint: result.endpoint)
            }
            Task { @MainActor in self?.macs = found.sorted { $0.name < $1.name } }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .failed(let error), .waiting(let error):
                    self?.problem = Self.describe(error)
                case .ready:
                    self?.problem = nil
                default:
                    break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private static func describe(_ error: NWError) -> String {
        if case .dns(let code) = error, code == -65570 {
            return "Local network access is off for Uncoil. Turn it on in Settings › Privacy & Security › Local Network."
        }
        return error.localizedDescription
    }

    /// Opens a throwaway connection to the service to learn its address.
    /// IPv4 is asked for so the URL needs no scope id.
    static func resolve(_ endpoint: NWEndpoint, timeout: TimeInterval = 6) async throws -> (host: String, port: UInt16) {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        return try await withCheckedThrowingContinuation { continuation in
            // The state handler and the timeout race; whichever is first
            // resumes the continuation, exactly once.
            let once = ResolveOnce()
            let finish: @Sendable (Result<(host: String, port: UInt16), Error>) -> Void = { result in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint {
                        finish(.success((CompanionClient.hostString(host), port.rawValue)))
                    } else {
                        finish(.failure(CompanionClientError.message("Could not read the Mac's address.")))
                    }
                case .failed(let error):
                    finish(.failure(error))
                case .waiting(let error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(CompanionClientError.message("The Mac did not answer in time.")))
            }
        }
    }
}

/// A one-shot latch for the resolve continuation.
private final class ResolveOnce: @unchecked Sendable {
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
