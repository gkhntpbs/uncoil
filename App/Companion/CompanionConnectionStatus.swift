import Foundation

/// The last presence report a device sent, and when it arrived.
struct CompanionPresenceRecord: Equatable, Sendable {
    var presence: CompanionPresence
    var receivedAt: Date
}

/// What the Mac knows about a paired iPhone's Apple Watch.
enum CompanionWatchState: Equatable, Sendable, CaseIterable {
    /// No fresh report: an older phone that never sends one, a report that
    /// went stale, or a phone that could not tell. Never counted as a problem.
    case unknown
    /// The phone has no Apple Watch paired. Nothing is expected of a watch.
    case noWatch
    /// A watch is paired, but the Uncoil watch app is not installed on it.
    case appNotInstalled
    /// The watch app is installed but not reachable right now. This is the
    /// normal state of a watch app that is not open on the wrist —
    /// notifications still reach the watch through the iPhone — so it does not
    /// degrade the overall state.
    case notReachable
    /// The watch app is reachable right now (open on the wrist).
    case reachable

    /// Reads a report. `nil` fields stay unknown rather than being guessed.
    init(_ presence: CompanionPresence?) {
        guard let presence, let paired = presence.watchPaired else { self = .unknown; return }
        guard paired else { self = .noWatch; return }
        guard let installed = presence.watchAppInstalled else { self = .unknown; return }
        guard installed else { self = .appNotInstalled; return }
        self = presence.watchReachable == true ? .reachable : .notReachable
    }

    /// Whether this watch state, on a connected phone, still reads as healthy.
    var isHealthy: Bool { self != .appNotInstalled }

    var label: String {
        switch self {
        case .unknown: String(localized: "Watch status unknown")
        case .noWatch: String(localized: "No watch paired")
        case .appNotInstalled: String(localized: "Watch app not installed")
        case .notReachable: String(localized: "Watch not reachable")
        case .reachable: String(localized: "Watch reachable")
        }
    }
}

/// One paired device as the status surfaces show it.
struct CompanionDeviceStatus: Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// A live event stream is open — what "connected" means.
    var connected: Bool
    var lastSeenAt: Date?
    var watch: CompanionWatchState
    /// The phone's own app state from a fresh report, if any.
    var appState: CompanionAppState?
    /// The phone's Local Push extension holds a stream open: events reach it
    /// while the app is closed or the phone is locked, on a listed Wi-Fi.
    var backgroundDelivery: Bool = false

    /// The iPhone half of the row: "iPhone connected", "iPhone last seen 5 min
    /// ago", or "iPhone never connected".
    func phoneLabel(now: Date) -> String {
        if connected {
            if backgroundDelivery { return String(localized: "iPhone connected, background delivery on") }
            return appState == .background
                ? String(localized: "iPhone connected (in background)")
                : String(localized: "iPhone connected")
        }
        guard let lastSeenAt else { return String(localized: "iPhone never connected") }
        // Relative to the `now` passed in, not to the wall clock, so a row
        // drawn for a given moment says the same thing every time.
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .abbreviated
        let relative = formatter.localizedString(for: min(lastSeenAt, now), relativeTo: now)
        return String(localized: "iPhone last seen \(relative)")
    }

    /// The watch half of the row. A disconnected phone's last report is not
    /// evidence about its watch now, so it reads as unknown.
    var watchLabel: String { (connected ? watch : .unknown).label }
}

/// Overall Watch & iPhone health: the dot's colour.
enum CompanionHealth: String, Equatable, Sendable, CaseIterable {
    /// Green.
    case good
    /// Yellow.
    case degraded
    /// Red. Kept for real failures only.
    case failed
}

/// Why the overall state is what it is — one reason, the one the headline says.
enum CompanionStatusReason: Equatable, Sendable {
    /// The listener could not start (every port taken, a network error).
    case bridgeFailed(String)
    /// Switched on, but not listening yet (or not started in a test launch).
    case bridgeStarting
    /// Running, and nothing is paired.
    case pairingNeeded
    /// Running with paired devices, none of which has a live stream.
    case noDeviceConnected
    /// Every connected iPhone reports a paired watch without the Uncoil app.
    case watchAppMissing
    /// At least one iPhone is connected and its watch, if any, is fine.
    case connected
}

/// The single connection-status model every surface reads — the sidebar dot,
/// the menu-bar section and the settings page.
///
/// The mapping, in order (first match wins):
///
/// | Bridge switch | Bridge state | Devices | Result |
/// |---|---|---|---|
/// | off | any | any | hidden (`nil`) |
/// | on | failed | any | **red** — `bridgeFailed` |
/// | on | off / starting | any | **yellow** — `bridgeStarting` |
/// | on | running | none paired | **yellow** — `pairingNeeded` |
/// | on | running | paired, none connected | **yellow** — `noDeviceConnected` |
/// | on | running | ≥1 connected, and at least one connected iPhone's watch is healthy | **green** — `connected` |
/// | on | running | ≥1 connected, every connected iPhone reports "watch app not installed" | **yellow** — `watchAppMissing` |
///
/// A connected iPhone's watch is healthy when its fresh presence report says
/// the watch app is reachable, or installed but not reachable (the normal
/// state of a watch app that is not open — notifications still arrive through
/// the phone), or that no watch is paired, or when there is no fresh report at
/// all (`unknown`: an older phone that never sends one, or one that went quiet
/// for longer than `staleAfter`). Only an explicit "watch paired, app not
/// installed" degrades. Red is reserved for the bridge itself failing: a device
/// unseen for a long time is yellow, never red.
struct CompanionConnectionSummary: Equatable, Sendable {
    /// A presence report older than this is treated as absent: three missed
    /// periodic reports.
    static let staleAfter: TimeInterval = CompanionWire.presenceInterval * 3

    var health: CompanionHealth
    var reason: CompanionStatusReason
    var devices: [CompanionDeviceStatus]

    var connectedCount: Int { devices.filter(\.connected).count }

    /// Derives the summary, or `nil` when the bridge is switched off — every
    /// surface hides itself then.
    static func make(
        enabled: Bool,
        runState: CompanionBridge.RunState,
        devices: [CompanionDevice],
        connected: Set<UUID>,
        backgroundDelivery: Set<UUID> = [],
        presence: [UUID: CompanionPresenceRecord],
        now: Date,
        staleAfter: TimeInterval = staleAfter
    ) -> CompanionConnectionSummary? {
        guard enabled else { return nil }
        let rows = devices.map { device -> CompanionDeviceStatus in
            let record = presence[device.id].flatMap { record in
                now.timeIntervalSince(record.receivedAt) <= staleAfter ? record : nil
            }
            return CompanionDeviceStatus(
                id: device.id,
                name: device.name,
                connected: connected.contains(device.id),
                lastSeenAt: [device.lastSeenAt, presence[device.id]?.receivedAt].compactMap { $0 }.max(),
                watch: CompanionWatchState(record?.presence),
                appState: record?.presence.appState,
                backgroundDelivery: connected.contains(device.id) && backgroundDelivery.contains(device.id)
            )
        }
        let (health, reason) = classify(runState: runState, rows: rows)
        return CompanionConnectionSummary(health: health, reason: reason, devices: rows)
    }

    private static func classify(
        runState: CompanionBridge.RunState,
        rows: [CompanionDeviceStatus]
    ) -> (CompanionHealth, CompanionStatusReason) {
        switch runState {
        case .failed(let message): return (.failed, .bridgeFailed(message))
        case .off, .starting: return (.degraded, .bridgeStarting)
        case .running: break
        }
        guard !rows.isEmpty else { return (.degraded, .pairingNeeded) }
        let live = rows.filter(\.connected)
        guard !live.isEmpty else { return (.degraded, .noDeviceConnected) }
        if live.contains(where: { $0.watch.isHealthy }) { return (.good, .connected) }
        return (.degraded, .watchAppMissing)
    }

    /// One line: what the tooltip, the menu header and the settings page say.
    var headline: String {
        switch reason {
        case .bridgeFailed(let message): String(localized: "Watch & iPhone bridge failed: \(message)")
        case .bridgeStarting: String(localized: "Watch & iPhone bridge is starting")
        case .pairingNeeded: String(localized: "Watch & iPhone: no device paired yet")
        case .noDeviceConnected: String(localized: "Watch & iPhone: no iPhone connected")
        case .watchAppMissing: String(localized: "iPhone connected, but the watch app is not installed")
        case .connected:
            connectedCount == 1
                ? String(localized: "Watch & iPhone connected")
                : String(localized: "Watch & iPhone: \(connectedCount) iPhones connected")
        }
    }

    /// The headline plus one short line per device — the tooltip and the
    /// accessibility label of the sidebar dot.
    func detail(now: Date) -> String {
        ([headline] + devices.map { "\($0.name): \($0.phoneLabel(now: now)), \($0.watchLabel)" })
            .joined(separator: "\n")
    }

    /// The accessibility label: the colour spelled out, then the detail.
    func accessibilityLabel(now: Date) -> String {
        let colour: String
        switch health {
        case .good: colour = String(localized: "Green")
        case .degraded: colour = String(localized: "Yellow")
        case .failed: colour = String(localized: "Red")
        }
        return "\(colour). " + detail(now: now).replacingOccurrences(of: "\n", with: ". ")
    }
}
