import Foundation

// How a paired iPhone finds its Mac again.
//
// Compiled into the macOS app (so the unit suite covers it) and into the
// iPhone app and its Local Push extension. Foundation-only and pure: the phone
// does the networking, this file decides what to try, in what order, and what
// an answer means.
//
// A pairing is a token and the identity of the Mac that issued it — never an
// address. Addresses change: the Mac gets a new DHCP lease, the phone joins
// another network, Uncoil restarts and finds its first port taken. So the phone
// keeps the Mac's stable id (`macID`, advertised in the Bonjour TXT record and
// returned by every response) and only remembers addresses as hints.
//
// The one answer that ends a pairing is `401` from the Mac with the right id:
// that Mac revoked this phone. Everything else — no route, a timeout, a
// different Mac at the old address — is "not found yet", and the phone retries
// with backoff.

/// What the phone remembers about the Mac it paired with. The token is not
/// here; it lives in the Keychain.
struct CompanionPairedMac: Codable, Equatable, Sendable {
    /// The Mac's stable id. `nil` for a pairing made before Macs had one; it is
    /// learned from the first answer that carries it.
    var macID: String?
    var deviceID: String
    var macName: String
    /// The Bonjour instance name the Mac was found under, if any.
    var serviceName: String?
    /// The address and port that last worked. A hint, not an identity.
    var lastHost: String
    var lastPort: UInt16
    /// The Mac's `.local` name, e.g. `Studio.local` — survives an address change
    /// on the same network even where Bonjour browsing is filtered.
    var localHostName: String?
    /// Other addresses the Mac had, most recent first, at most
    /// `maxKnownHosts`: every interface it reported, and every address that
    /// worked. A Mac on Wi-Fi and Ethernet at once is found on either.
    var knownHosts: [String] = []
    /// Which address worked on which network, most recent first, at most
    /// `maxNetworks` — so coming home tries the home address first, whatever
    /// address worked at the office since.
    var networks: [CompanionNetworkHint] = []

    static let maxKnownHosts = 6
    static let maxNetworks = 8

    init(
        macID: String?,
        deviceID: String,
        macName: String,
        serviceName: String? = nil,
        lastHost: String,
        lastPort: UInt16,
        localHostName: String? = nil,
        knownHosts: [String] = [],
        networks: [CompanionNetworkHint] = []
    ) {
        self.knownHosts = knownHosts
        self.networks = networks
        self.macID = macID
        self.deviceID = deviceID
        self.macName = macName
        self.serviceName = serviceName
        self.lastHost = lastHost
        self.lastPort = lastPort
        self.localHostName = localHostName
    }

    private enum CodingKeys: String, CodingKey {
        case macID, deviceID, macName, serviceName, lastHost, lastPort, localHostName, knownHosts, networks
        // The first version stored only these two, plus macName and deviceID.
        case host, port
    }

    /// Reads both the current shape and the first version's
    /// `{host, port, macName, deviceID}`, so updating the app keeps the pairing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        macName = (try? c.decodeIfPresent(String.self, forKey: .macName)) ?? "Mac"
        macID = (try? c.decodeIfPresent(String.self, forKey: .macID)) ?? nil
        serviceName = (try? c.decodeIfPresent(String.self, forKey: .serviceName)) ?? nil
        localHostName = (try? c.decodeIfPresent(String.self, forKey: .localHostName)) ?? nil
        knownHosts = (try? c.decodeIfPresent([String].self, forKey: .knownHosts)) ?? []
        networks = (try? c.decodeIfPresent([CompanionNetworkHint].self, forKey: .networks)) ?? []
        if let host = try c.decodeIfPresent(String.self, forKey: .lastHost) {
            lastHost = host
        } else {
            lastHost = try c.decode(String.self, forKey: .host)
        }
        if let port = try c.decodeIfPresent(UInt16.self, forKey: .lastPort) {
            lastPort = port
        } else {
            lastPort = try c.decode(UInt16.self, forKey: .port)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(macID, forKey: .macID)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(macName, forKey: .macName)
        try c.encodeIfPresent(serviceName, forKey: .serviceName)
        try c.encode(lastHost, forKey: .lastHost)
        try c.encode(lastPort, forKey: .lastPort)
        try c.encodeIfPresent(localHostName, forKey: .localHostName)
        if !knownHosts.isEmpty { try c.encode(knownHosts, forKey: .knownHosts) }
        if !networks.isEmpty { try c.encode(networks, forKey: .networks) }
    }

    /// The address that last worked on this network, if any.
    func host(onNetwork network: String?) -> String? {
        guard let network else { return nil }
        return networks.first { $0.network == network }?.host
    }
}

/// "On 192.168.1.0/24 the Mac was at 192.168.1.20."
struct CompanionNetworkHint: Codable, Equatable, Hashable, Sendable {
    /// A subnet key, `CompanionNetworkKey.key(...)`.
    var network: String
    var host: String
}

/// A Bonjour browse result, as far as the planner cares.
struct CompanionServiceSighting: Equatable, Hashable, Sendable {
    /// The service instance name.
    var name: String
    /// The `id` key of its TXT record; `nil` from a Mac that predates it.
    var macID: String?
}

/// Where a candidate address came from — what it is worth as evidence.
enum CompanionCandidateSource: String, Equatable, Sendable {
    /// A Bonjour service whose TXT id (or, for an old pairing, name) matches.
    case bonjour
    /// The address and port that last worked.
    case lastKnown
    /// The Mac's `.local` name on the last port.
    case localHostName
    /// Another port of the bridge's range on a known host.
    case portScan
    /// Another address the Mac reported or that worked before.
    case knownHost
    /// Found by scanning the subnet, by the Mac's id.
    case subnetScan
}

/// One thing to try, in order.
enum CompanionReconnectStep: Equatable, Hashable, Sendable {
    /// Resolve this Bonjour service to an address, then probe it.
    case bonjour(serviceName: String)
    /// Probe this address directly.
    case direct(host: String, port: UInt16, source: CompanionCandidateSource)

    var source: CompanionCandidateSource {
        switch self {
        case .bonjour: .bonjour
        case .direct(_, _, let source): source
        }
    }
}

/// What a probe of one candidate found. The phone probes without its token
/// first: every bridge response carries the Mac's id, so the token is only
/// ever sent to the Mac it belongs to.
enum CompanionProbe: Equatable, Sendable {
    /// No connection, a timeout, or something that is not the bridge.
    case unreachable
    /// The bridge answered with this HTTP status and this Mac id (`nil` from a
    /// Mac that predates ids).
    case answered(status: Int, macID: String?)
}

/// The planner's reading of a probe.
enum CompanionProbeVerdict: Equatable, Sendable {
    /// It is the paired Mac: send the token there.
    case pairedMac
    /// Something answered, but it is not the paired Mac.
    case otherMac
    case unreachable
}

/// What the phone does after an authenticated request to the paired Mac.
enum CompanionAuthOutcome: Equatable, Sendable {
    case connected
    /// The Mac revoked this phone. The only way back to the pairing screen.
    case revoked
    /// Any other answer: keep the pairing, try again later.
    case retry
}

/// The decisions, all pure.
enum CompanionReconnectPlanner {
    /// The order to try things in:
    ///
    /// 1. every Bonjour service that is this Mac — by TXT id, or, for a pairing
    ///    from before ids, by the name it was found under;
    /// 2. the address and port that last worked;
    /// 3. the Mac's `.local` name on that port;
    /// 4. with `scanPorts`, the rest of the bridge's port range on those hosts —
    ///    Uncoil moves to the next port when its first is taken at launch.
    static func plan(
        for mac: CompanionPairedMac,
        sightings: [CompanionServiceSighting],
        scanPorts: Bool,
        portRange: ClosedRange<UInt16> = CompanionWire.portRange,
        currentNetwork: String? = nil
    ) -> [CompanionReconnectStep] {
        var steps: [CompanionReconnectStep] = []
        var seen = Set<String>()
        // One probe per address and port, whatever the reason to try it.
        func add(_ step: CompanionReconnectStep) {
            let key: String
            switch step {
            case .bonjour(let name): key = "bonjour:\(name)"
            case .direct(let host, let port, _): key = "\(host.lowercased()):\(port)"
            }
            if seen.insert(key).inserted { steps.append(step) }
        }

        for sighting in sightings.sorted(by: { $0.name < $1.name }) where isPairedMac(sighting, mac) {
            add(.bonjour(serviceName: sighting.name))
        }
        let lastHost = mac.lastHost.trimmingCharacters(in: .whitespaces)
        let localName = mac.localHostName?.trimmingCharacters(in: .whitespaces)
        // What worked on this very network comes first; the hosts it and
        // the last address are on get the rest of the port range below.
        let networkHost = mac.host(onNetwork: currentNetwork)?.trimmingCharacters(in: .whitespaces)
        var hosts: [String] = []
        func addHost(_ host: String?) {
            guard let host, !host.isEmpty, !hosts.contains(where: { $0.lowercased() == host.lowercased() }) else { return }
            hosts.append(host)
        }
        addHost(networkHost)
        addHost(lastHost)
        addHost(localName)
        if let networkHost, !networkHost.isEmpty {
            add(.direct(host: networkHost, port: mac.lastPort, source: .lastKnown))
        }
        if !lastHost.isEmpty {
            add(.direct(host: lastHost, port: mac.lastPort, source: .lastKnown))
        }
        // Other addresses the Mac had: only for a pairing that knows the
        // Mac's id, since nothing else tells this Mac from another there.
        if mac.macID != nil {
            for host in mac.knownHosts where !host.isEmpty {
                add(.direct(host: host, port: mac.lastPort, source: .knownHost))
            }
        }
        if let localName, !localName.isEmpty {
            add(.direct(host: localName, port: mac.lastPort, source: .localHostName))
        }
        // A pairing without a Mac id cannot tell its Mac from another Uncoil
        // at the same address, so it never scans.
        if scanPorts, mac.macID != nil {
            for host in hosts {
                for port in portRange where port != mac.lastPort {
                    add(.direct(host: host, port: port, source: .portScan))
                }
            }
        }
        return steps
    }

    /// Whether a Bonjour service is the paired Mac.
    static func isPairedMac(_ sighting: CompanionServiceSighting, _ mac: CompanionPairedMac) -> Bool {
        if let expected = mac.macID {
            if let advertised = sighting.macID { return advertised == expected }
            // A Mac without ids never issued this pairing's id.
            return false
        }
        return sighting.name == (mac.serviceName ?? mac.macName)
    }

    /// Reads an unauthenticated probe.
    static func identify(
        _ probe: CompanionProbe,
        expectedMacID: String?,
        source: CompanionCandidateSource
    ) -> CompanionProbeVerdict {
        guard case .answered(_, let macID) = probe else { return .unreachable }
        if let expectedMacID {
            return macID == expectedMacID ? .pairedMac : .otherMac
        }
        // A pairing from before ids: trust only the places it trusted before —
        // the address it paired with, and a Bonjour service matched by name.
        switch source {
        case .lastKnown, .bonjour: return .pairedMac
        case .localHostName, .portScan, .knownHost, .subnetScan: return .otherMac
        }
    }

    /// Reads the answer to an authenticated request sent to the paired Mac.
    static func outcome(status: Int) -> CompanionAuthOutcome {
        switch status {
        case 200...299: .connected
        case 401: .revoked
        default: .retry
        }
    }

    /// Seconds to wait after `failures` rounds in a row found nothing: 2, 4, 8,
    /// 16, then 30.
    static func backoff(failures: Int) -> Int {
        min(30, 1 << min(max(failures, 1), 5))
    }

    /// The same, once a scan of this network found nothing — the Mac is not
    /// here, so asking every 30 s all day only drains the battery: 60 s,
    /// 5 min, then 15 min. An activation or a network change cuts it short.
    static func backoff(failures: Int, away: Int) -> Int {
        switch away {
        case ..<1: backoff(failures: failures)
        case 1: 60
        case 2: 300
        default: 900
        }
    }

    /// The pairing, updated with what a successful connection learned.
    static func remember(
        _ mac: CompanionPairedMac,
        host: String,
        port: UInt16,
        serviceName: String?,
        status: CompanionStatus,
        network: String? = nil
    ) -> CompanionPairedMac {
        var next = mac
        if let network {
            next.networks.removeAll { $0.network == network }
            next.networks.insert(CompanionNetworkHint(network: network, host: host), at: 0)
            if next.networks.count > CompanionPairedMac.maxNetworks {
                next.networks.removeLast(next.networks.count - CompanionPairedMac.maxNetworks)
            }
        }
        next.knownHosts = mergedHosts(next.knownHosts, adding: [host] + (status.addresses ?? []))
        next.lastHost = host
        next.lastPort = port
        if let serviceName { next.serviceName = serviceName }
        if next.macID == nil, let id = status.macID { next.macID = id }
        if let local = status.localHostName, !local.isEmpty { next.localHostName = local }
        next.macName = status.macName
        return next
    }

    /// `adding` first, in its order, then what was known; no duplicates,
    /// no `.local` names (those have a field of their own), capped.
    static func mergedHosts(_ known: [String], adding: [String]) -> [String] {
        var out: [String] = []
        for host in adding + known {
            let trimmed = host.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.lowercased().hasSuffix(".local"),
                  !out.contains(where: { $0.lowercased() == trimmed.lowercased() }) else { continue }
            out.append(trimmed)
        }
        return Array(out.prefix(CompanionPairedMac.maxKnownHosts))
    }
}
