import Foundation
#if canImport(Darwin)
import Darwin
#endif

// Finding a Mac without Bonjour: the watch asks every address of its own
// subnet whether an Uncoil bridge is listening.
//
// watchOS gives an ordinary app URLSession and nothing lower (Apple TN3135):
// no Bonjour browsing, no Network-framework connections. What it does give is
// `getifaddrs`, so the watch knows its own IPv4 address and netmask, and plain
// HTTP to any of its neighbours. The scan is therefore a burst of tiny
// `GET /v1/hello` requests with a short timeout and a bounded number in flight:
//
// 1. every host of the subnet (capped at the /24 around the watch — at most
//    254 addresses) on the bridge's first port, 7860;
// 2. then the rest of the port range, 7861–7869, but only on hosts that
//    answered at all on the first port — a refusal means a machine is there,
//    so Uncoil may have found 7860 taken; a bridge there may share its Mac
//    with a second copy of Uncoil. Hosts that never answered are not asked
//    again, which keeps the second phase small (a capped number of hosts).
//    The phases overlap: a host's other ports are asked as soon as it
//    answers, ahead of the rest of the subnet.
//
// Everything here except `CompanionInterfaces.ipv4()` is pure and runs in the
// Mac's unit suite: the address math, the order, the two phases, the bound on
// concurrency, and cancellation. The probe itself is injected.

/// An IPv4 address as a number, for subnet arithmetic.
struct CompanionIPv4: Hashable, Comparable, Sendable, CustomStringConvertible {
    var value: UInt32

    init(_ value: UInt32) { self.value = value }

    /// Dotted quad only; anything else is nil.
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), let octet = UInt32(part), octet <= 255
            else { return nil }
            value = value << 8 | octet
        }
        self.value = value
    }

    var description: String {
        "\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
    }

    /// The number of leading one bits of a netmask; nil for a mask that is not
    /// contiguous.
    var prefixLength: Int? {
        let ones = value.leadingZeroBitCount == 0 ? (~value).leadingZeroBitCount : 0
        let rebuilt: UInt32 = ones == 0 ? 0 : (ones == 32 ? .max : ~(UInt32.max >> UInt32(ones)))
        return rebuilt == value ? ones : nil
    }

    var isLoopback: Bool { value >> 24 == 127 }
    var isLinkLocal: Bool { value >> 16 == 0xA9FE }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}

/// One IPv4 address of this device, with its netmask.
struct CompanionInterfaceAddress: Equatable, Sendable {
    var name: String
    var address: CompanionIPv4
    var netmask: CompanionIPv4
}

enum CompanionInterfaces {
    /// This device's IPv4 addresses on Wi-Fi and Ethernet (`en*`) — loopback,
    /// link-local and tunnel interfaces left out, Wi-Fi (`en0`) first.
    ///
    /// `getifaddrs` is declared without any availability limit in the
    /// watchOS SDK's `ifaddrs.h`, and it is not networking — it opens no
    /// connection — so TN3135's limits do not apply to it.
    static func ipv4() -> [CompanionInterfaceAddress] {
        #if canImport(Darwin)
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [CompanionInterfaceAddress] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, let mask = entry.pointee.ifa_netmask,
                  address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
            else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let item = CompanionInterfaceAddress(name: name, address: CompanionIPv4(ip), netmask: CompanionIPv4(netmask))
            guard !item.address.isLoopback, !item.address.isLinkLocal, !out.contains(item) else { continue }
            out.append(item)
        }
        return out.sorted { lhs, rhs in
            lhs.name == "en0" ? rhs.name != "en0" : (rhs.name == "en0" ? false : lhs.name < rhs.name)
        }
        #else
        return []
        #endif
    }

    /// The subnet key of this device's Wi-Fi (`en0`), or of its first
    /// interface when it has no `en0`; nil with no address at all.
    static func networkKey(_ interfaces: [CompanionInterfaceAddress] = ipv4()) -> String? {
        guard let first = interfaces.first(where: { $0.name == "en0" }) ?? interfaces.first else { return nil }
        return CompanionNetworkKey.key(address: first.address.value, netmask: first.netmask.value)
    }
}

/// What one `GET /v1/hello` came back with.
enum CompanionScanProbeResult: Equatable, Sendable {
    /// An Uncoil bridge that says who it is.
    case bridge(CompanionHello)
    /// An Uncoil bridge too old for the hello: it can still pair with a code.
    case legacyBridge(macID: String)
    /// Something is at this address, but not the bridge on this port
    /// (connection refused, or another HTTP server).
    case refused
    /// Nothing answered in time.
    case silent
}

/// A Mac the scan found.
struct CompanionFoundMac: Equatable, Identifiable, Sendable {
    var macID: String
    var macName: String
    var host: String
    var port: UInt16
    /// False for an older Uncoil: pair it with a code instead.
    var supportsApproval: Bool

    var id: String { macID }
}

/// Which addresses and ports to ask, in what order. Pure.
struct CompanionScanPlan: Equatable, Sendable {
    /// The largest subnet scanned: a /24, 254 hosts. A bigger network is
    /// narrowed to the /24 around this device.
    static let narrowestPrefix = 24
    /// Hosts that refused the first port and get the rest of the range.
    static let defaultSecondPhaseLimit = 32

    /// Every host, in the order they are asked.
    var hosts: [String]
    var firstPort: UInt16
    var otherPorts: [UInt16]
    var secondPhaseLimit: Int

    init(
        hosts: [String],
        firstPort: UInt16 = CompanionWire.portRange.lowerBound,
        otherPorts: [UInt16] = Array(CompanionWire.portRange.dropFirst()),
        secondPhaseLimit: Int = defaultSecondPhaseLimit
    ) {
        var seen = Set<String>()
        self.hosts = hosts.filter { seen.insert($0).inserted }
        self.firstPort = firstPort
        self.otherPorts = otherPorts.filter { $0 != firstPort }
        self.secondPhaseLimit = secondPhaseLimit
    }

    /// The plan for this device's interfaces: the subnet of each (Wi-Fi
    /// first), hints such as the last address that worked before them.
    static func forInterfaces(_ interfaces: [CompanionInterfaceAddress], hints: [String] = []) -> CompanionScanPlan {
        var hosts = hints.filter { CompanionIPv4($0) != nil }
        for interface in interfaces {
            hosts += Self.hosts(around: interface.address, netmask: interface.netmask)
        }
        return CompanionScanPlan(hosts: hosts)
    }

    /// The hosts of a subnet, the device's own address first and then by
    /// distance from it — a Mac is likelier to sit near the watch's lease
    /// than at the far end of the range, and the first answers come sooner.
    ///
    /// Own address included on purpose: in the watch simulator the
    /// "device" is the Mac itself. On a real watch it is one wasted probe.
    static func hosts(around address: CompanionIPv4, netmask: CompanionIPv4) -> [String] {
        let prefix = min(max(netmask.prefixLength ?? narrowestPrefix, narrowestPrefix), 32)
        guard prefix <= 30 else { return [] }
        let size = UInt32(1) << UInt32(32 - prefix)
        let network = address.value & ~(size - 1)
        let first = network + 1, last = network + size - 2
        guard first <= last else { return [] }
        return (first...last)
            .sorted { lhs, rhs in
                let l = lhs > address.value ? lhs - address.value : address.value - lhs
                let r = rhs > address.value ? rhs - address.value : address.value - rhs
                return l == r ? lhs < rhs : l < r
            }
            .map { CompanionIPv4($0).description }
    }

    /// The first phase: every host on the first port.
    var firstPhase: [(host: String, port: UInt16)] {
        hosts.map { ($0, firstPort) }
    }

    /// The second phase, from the hosts that answered on the first port
    /// (refused it, or a bridge was there): the rest of the range on each, at
    /// most `secondPhaseLimit` hosts, in plan order.
    func secondPhase(answered: Set<String>) -> [(host: String, port: UInt16)] {
        let candidates = hosts.filter { answered.contains($0) }.prefix(secondPhaseLimit)
        return candidates.flatMap { host in otherPorts.map { (host, $0) } }
    }
}

/// How far a scan has got.
struct CompanionScanProgress: Equatable, Sendable {
    var done: Int
    var total: Int
    /// 1 or 2.
    var phase: Int

    var fraction: Double { total == 0 ? 1 : min(1, Double(done) / Double(total)) }
}

/// Runs a plan: at most `concurrency` probes in flight, Macs reported as they
/// are found (once each, by Mac id), stops at once when its task is cancelled.
@MainActor
final class CompanionScanner {
    nonisolated static let defaultConcurrency = 48
    nonisolated static let defaultTimeout: TimeInterval = 1.0

    typealias Probe = @Sendable (_ host: String, _ port: UInt16) async -> CompanionScanProbeResult

    let plan: CompanionScanPlan
    let concurrency: Int
    private let probe: Probe

    var onFound: (CompanionFoundMac) -> Void = { _ in }
    /// Ends the scan at the first Mac this returns true for — a paired
    /// device looking for its own Mac by id stops there.
    var stopWhen: ((CompanionFoundMac) -> Bool)?
    private var stopped = false
    var onProgress: (CompanionScanProgress) -> Void = { _ in }

    private(set) var found: [CompanionFoundMac] = []
    /// The most probes that were ever in flight at once — the tests' check
    /// on the bound.
    private(set) var peakInFlight = 0
    private(set) var probesSent = 0

    init(plan: CompanionScanPlan, concurrency: Int = defaultConcurrency, probe: @escaping Probe) {
        self.plan = plan
        self.concurrency = max(1, concurrency)
        self.probe = probe
    }

    /// A scanner that asks with real `GET /v1/hello` requests.
    static func live(plan: CompanionScanPlan, session: URLSession, timeout: TimeInterval = defaultTimeout,
                     concurrency: Int = defaultConcurrency) -> CompanionScanner {
        CompanionScanner(plan: plan, concurrency: concurrency) { host, port in
            await CompanionBridgeClient.hello(host: host, port: port, session: session, timeout: timeout)
        }
    }

    /// A URLSession suited to the scan: short timeouts, no waiting for a
    /// network, enough connections for the bound.
    nonisolated static func makeSession(timeout: TimeInterval = defaultTimeout) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }

    /// Scans and returns every Mac found. Cancelling the calling task ends it
    /// early with what was found so far.
    ///
    /// The two phases overlap: as soon as a host answers on the first port,
    /// its other ports go to the front of the queue (up to the plan's limit of
    /// hosts), so a Mac that had to take 7861 shows up in the first second
    /// rather than after the whole subnet has timed out.
    func run() async -> [CompanionFoundMac] {
        let probe = self.probe
        var main = plan.firstPhase[...]
        var urgent: [(host: String, port: UInt16)] = []
        var widened = Set<String>()
        var progress = CompanionScanProgress(done: 0, total: main.count, phase: 1)
        onProgress(progress)
        await withTaskGroup(of: (String, UInt16, CompanionScanProbeResult).self) { group in
            var inFlight = 0
            while true {
                // Top up to the bound, the other ports of answering hosts first.
                while inFlight < concurrency, !Task.isCancelled, !stopped, !(urgent.isEmpty && main.isEmpty) {
                    let (host, port) = urgent.isEmpty ? main.removeFirst() : urgent.removeFirst()
                    inFlight += 1
                    probesSent += 1
                    peakInFlight = max(peakInFlight, inFlight)
                    group.addTask { (host, port, await probe(host, port)) }
                }
                guard let (host, port, result) = await group.next() else { break }
                inFlight -= 1
                progress.done += 1
                switch result {
                case .bridge(let hello):
                    record(CompanionFoundMac(macID: hello.macID, macName: hello.macName, host: host, port: port,
                                             supportsApproval: hello.supportsApproval))
                case .legacyBridge(let macID):
                    record(CompanionFoundMac(macID: macID, macName: host, host: host, port: port, supportsApproval: false))
                case .refused, .silent:
                    break
                }
                // Something answered on the first port: a machine is there,
                // and Uncoil may be on another port of it.
                if port == plan.firstPort, result != .silent, !widened.contains(host),
                   widened.count < plan.secondPhaseLimit {
                    widened.insert(host)
                    let more = plan.otherPorts.map { (host: host, port: $0) }
                    urgent += more
                    progress.total += more.count
                    progress.phase = 2
                }
                onProgress(progress)
                if Task.isCancelled || stopped { group.cancelAll() }
            }
        }
        return found
    }

    private func record(_ mac: CompanionFoundMac) {
        guard !found.contains(where: { $0.macID == mac.macID }) else { return }
        found.append(mac)
        onFound(mac)
        if stopWhen?(mac) == true { stopped = true }
    }
}
