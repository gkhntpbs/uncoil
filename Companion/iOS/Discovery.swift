import Foundation
import Network

/// A Mac advertising the bridge on the local network.
struct DiscoveredMac: Identifiable, Hashable {
    var name: String
    /// The Mac's stable id from the TXT record; nil from an older Mac.
    var macID: String?
    var endpoint: NWEndpoint
    var id: String { name }
}

/// Live Bonjour discovery of `_uncoil-watch._tcp` for the pairing screen.
/// Reconnecting a paired phone uses `MacLocator` instead.
@MainActor
final class BonjourBrowser: ObservableObject {
    @Published private(set) var macs: [DiscoveredMac] = []
    @Published private(set) var problem: String?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: CompanionWire.serviceType, domain: nil),
            using: .tcp
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> DiscoveredMac? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredMac(name: name, macID: MacLocator.macID(from: result.metadata), endpoint: result.endpoint)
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
}
