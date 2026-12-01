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

    init(
        macID: String?,
        deviceID: String,
        macName: String,
        serviceName: String? = nil,
        lastHost: String,
        lastPort: UInt16,
        localHostName: String? = nil
    ) {
        self.macID = macID
        self.deviceID = deviceID
        self.macName = macName
        self.serviceName = serviceName
        self.lastHost = lastHost
        self.lastPort = lastPort
        self.localHostName = localHostName
    }

    private enum CodingKeys: String, CodingKey {
        case macID, deviceID, macName, serviceName, lastHost, lastPort, localHostName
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
    }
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
        portRange: ClosedRange<UInt16> = CompanionWire.portRange
    ) -> [CompanionReconnectStep] {
        var steps: [CompanionReconnectStep] = []
        var seen = Set<CompanionReconnectStep>()
        func add(_ step: CompanionReconnectStep) {
            if seen.insert(step).inserted { steps.append(step) }
        }

        for sighting in sightings.sorted(by: { $0.name < $1.name }) where isPairedMac(sighting, mac) {
            add(.bonjour(serviceName: sighting.name))
        }
        let lastHost = mac.lastHost.trimmingCharacters(in: .whitespaces)
        let localName = mac.localHostName?.trimmingCharacters(in: .whitespaces)
        var hosts: [String] = []
        if !lastHost.isEmpty { hosts.append(lastHost) }
        if let localName, !localName.isEmpty, localName.lowercased() != lastHost.lowercased() {
            hosts.append(localName)
        }
        if !lastHost.isEmpty {
            add(.direct(host: lastHost, port: mac.lastPort, source: .lastKnown))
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
        case .localHostName, .portScan: return .otherMac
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

    /// The pairing, updated with what a successful connection learned.
    static func remember(
        _ mac: CompanionPairedMac,
        host: String,
        port: UInt16,
        serviceName: String?,
        status: CompanionStatus
    ) -> CompanionPairedMac {
        var next = mac
        next.lastHost = host
        next.lastPort = port
        if let serviceName { next.serviceName = serviceName }
        if next.macID == nil, let id = status.macID { next.macID = id }
        if let local = status.localHostName, !local.isEmpty { next.localHostName = local }
        next.macName = status.macName
        return next
    }
}
