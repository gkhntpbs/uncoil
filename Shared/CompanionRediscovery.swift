import Foundation

// Finding a paired Mac again after the network changed, on a device with no
// Bonjour (the watch).
//
// The direct steps (`CompanionReconnectPlanner.plan`) only know addresses the
// Mac had before. When none of them answers, the Mac may simply have a new
// address on this network, or this device may be on another network
// altogether. The only way to tell is to ask the subnet — a burst of a couple
// of hundred tiny requests — so this file decides *when* that burst is worth
// it. Pure and Foundation-only: the Mac's unit suite runs every rule.
//
// A scan only ever looks for the paired Mac's id; a pairing without one never
// scans (nothing would tell its Mac from another Uncoil).

/// A subnet, as a short stable key: `192.168.1.0/24`.
enum CompanionNetworkKey {
    /// The key for an address and its netmask, both host-order IPv4. A mask
    /// wider than /24 is narrowed to /24, as the scan itself is.
    static func key(address: UInt32, netmask: UInt32) -> String {
        var prefix = 0
        var mask = netmask
        while mask & 0x8000_0000 != 0, prefix < 32 {
            prefix += 1
            mask <<= 1
        }
        prefix = max(prefix, 24)
        let network = prefix == 32 ? address : address & ~(UInt32.max >> UInt32(prefix))
        let octets = [network >> 24 & 0xFF, network >> 16 & 0xFF, network >> 8 & 0xFF, network & 0xFF]
        return octets.map(String.init).joined(separator: ".") + "/\(prefix)"
    }
}

/// What a round that found nothing by the direct steps should do next.
enum CompanionRediscoveryDecision: Equatable, Sendable {
    /// Only the direct steps; wait for the next round.
    case directOnly
    /// Scan the current subnet for the Mac's id.
    case scan
    /// This device has no Wi-Fi address: its traffic goes through the
    /// iPhone, where a subnet scan finds nothing. Try the hints only.
    case noWifi
}

/// When a scan last ran, and how many ran on the current network.
struct CompanionRediscoveryState: Equatable, Sendable {
    var lastScanAt: Date?
    var lastScanNetwork: String?
    /// Scans on `lastScanNetwork` since the device joined it or last found
    /// the Mac on it.
    var scansOnNetwork = 0
    /// Scans of the current network that found nothing in a row — what the
    /// away backoff grows by. Reset by a connection or a network change.
    var missedScans = 0

    mutating func scanned(network: String, at now: Date, found: Bool) {
        if network != lastScanNetwork { scansOnNetwork = 0 }
        lastScanAt = now
        lastScanNetwork = network
        scansOnNetwork += 1
        missedScans = found ? 0 : missedScans + 1
    }

    /// The Mac was found: the next loss starts the schedule over.
    mutating func connected() {
        scansOnNetwork = 0
        missedScans = 0
        lastScanNetwork = nil
    }

    /// The device moved to another network.
    mutating func networkChanged() {
        scansOnNetwork = 0
        missedScans = 0
    }
}

enum CompanionRediscoveryPlanner {
    /// How long after a scan of the same network the next may run: 1, 5, 15,
    /// then every 30 minutes.
    static let rescanSchedule: [TimeInterval] = [60, 5 * 60, 15 * 60, 30 * 60]
    /// The shortest gap between two scans the user asked for (opening the
    /// app, Reconnect, Find Mac Again).
    static let userRescanGap: TimeInterval = 30

    /// - Parameters:
    ///   - hasMacID: the pairing knows the Mac's id.
    ///   - tracksNetwork: this device can read its own network (the watch);
    ///     false where another mechanism finds the Mac (Bonjour on the iPhone).
    ///   - currentNetwork: the subnet key of this device's Wi-Fi, nil without
    ///     a Wi-Fi address.
    ///   - userInitiated: this round was started by the user, not a timer.
    static func decide(
        hasMacID: Bool,
        tracksNetwork: Bool,
        currentNetwork: String?,
        state: CompanionRediscoveryState,
        userInitiated: Bool,
        now: Date
    ) -> CompanionRediscoveryDecision {
        guard hasMacID, tracksNetwork else { return .directOnly }
        guard let currentNetwork else { return .noWifi }
        // Never scanned here (a new network, or the Mac was found here since
        // the last scan): scan as soon as the direct steps failed.
        guard state.lastScanNetwork == currentNetwork, state.scansOnNetwork > 0, let last = state.lastScanAt else {
            return .scan
        }
        let since = now.timeIntervalSince(last)
        if since < 0 { return .scan }
        if userInitiated, since >= userRescanGap { return .scan }
        let gap = rescanSchedule[min(state.scansOnNetwork - 1, rescanSchedule.count - 1)]
        return since >= gap ? .scan : .directOnly
    }
}
