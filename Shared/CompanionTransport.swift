import Foundation

// How a watch keeps up with the Mac: an event stream while its screen is on,
// one short poll at a time otherwise.
//
// A server-push stream is the wrong shape for a watch with its wrist down:
// watchOS stops delivering inbound bytes to an idle long-lived connection, the
// 45 s idle timeout fires, and every reconnect costs several TCP connections.
// A poll is one request, one connection, and the radio is up only for it.
//
// Pure and Foundation-only — the Mac's unit suite runs every rule here, and
// the Mac uses the same cadence to suggest when to ask again.

/// The app's state, as far as the transport cares.
enum CompanionTransportState: String, Codable, Equatable, Sendable {
    /// On screen, wrist up.
    case active
    /// On screen but dimmed (Return to App, wrist down) or covered.
    case inactive
    /// Not on screen, still running (background time, a refresh task).
    case background
}

/// What the link should hold open.
enum CompanionTransport: Equatable, Sendable {
    case stream
    /// Ask `GET /v1/poll` every this many seconds.
    case poll(seconds: Int)
}

/// The cadence of polls: how long an event may wait while the wrist is down.
enum CompanionPollCadence {
    /// While agents work or a permission request waits.
    static let busy = 20
    /// The Mac idle.
    static let idle = 120
    /// The Mac idle for `longIdleAfter`.
    static let longIdle = 300
    static let longIdleAfter: TimeInterval = 10 * 60
    /// What a device accepts from the Mac, whatever it suggests.
    static let bounds = 10...600

    /// Seconds to the next poll.
    static func seconds(activity: CompanionActivity?, pendingPermissions: Int, lowPower: Bool, now: Date) -> Int {
        let base: Int
        if (activity?.runningSessions ?? 0) > 0 || pendingPermissions > 0 {
            base = busy
        } else if let last = activity?.lastActiveAt, now.timeIntervalSince(last) < longIdleAfter {
            base = idle
        } else {
            base = longIdle
        }
        return clamp(lowPower ? base * 2 : base)
    }

    static func clamp(_ seconds: Int) -> Int {
        min(bounds.upperBound, max(bounds.lowerBound, seconds))
    }
}

enum CompanionTransportPlanner {
    /// How long a demotion lasts.
    static let demotion: TimeInterval = 10 * 60

    /// - Parameters:
    ///   - macSupportsPoll: the Mac lists `capabilityPoll`; without it the
    ///     link streams as before, whatever the state.
    ///   - pollSeconds: the cadence to poll at (the Mac's suggestion, clamped).
    ///   - demotedUntil: streams turned out deaf on this network; poll even
    ///     while active until then.
    static func decide(
        state: CompanionTransportState,
        macSupportsPoll: Bool,
        pollSeconds: Int,
        demotedUntil: Date?,
        lowPower: Bool,
        now: Date
    ) -> CompanionTransport {
        guard macSupportsPoll else { return .stream }
        let seconds = CompanionPollCadence.clamp(pollSeconds)
        switch state {
        case .active:
            if let demotedUntil, now < demotedUntil {
                // Still poll often while the user is looking.
                return .poll(seconds: min(seconds, CompanionPollCadence.busy))
            }
            return .stream
        case .inactive, .background:
            return .poll(seconds: seconds)
        }
    }
}

/// The self-healing rule: two streams in a row that ended by the idle
/// timeout without a single heartbeat mean inbound bytes do not reach the
/// app on this network — stop opening streams for a while, whatever the
/// cause.
struct CompanionDeafStreamTracker: Equatable, Sendable {
    static let limit = 2

    private(set) var deafInARow = 0
    private(set) var demotedUntil: Date?

    /// A stream ended. `timedOut` is the idle timeout firing.
    mutating func streamEnded(timedOut: Bool, heartbeats: Int, at now: Date) {
        if timedOut, heartbeats == 0 {
            deafInARow += 1
            if deafInARow >= Self.limit {
                demotedUntil = now.addingTimeInterval(CompanionTransportPlanner.demotion)
                deafInARow = 0
            }
        } else {
            deafInARow = 0
        }
    }

    /// A network change: the old network's verdict does not carry over.
    mutating func reset() {
        deafInARow = 0
        demotedUntil = nil
    }

    func isDemoted(at now: Date) -> Bool {
        demotedUntil.map { now < $0 } ?? false
    }
}

// MARK: - What is shown

/// The usage report as a watch shows it: whole percents, flags and resets to
/// the minute — not `updatedAt`, which changes on every read even when nothing
/// on screen would. Two reports with the same projection look the same.
struct CompanionUsageProjection: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var kind: String
        var title: String
        var remaining: Int
        var resetsAtMinute: Int?
        var resetNote: String?
    }

    struct Account: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var plan: String?
        var windows: [Window]
        var limitReached: Bool
        var stale: Bool
        var unavailable: String?
    }

    var accounts: [Account]

    init(_ report: CompanionUsageReport) {
        accounts = report.accounts.map { account in
            Account(
                id: account.id,
                name: account.displayName,
                plan: account.plan,
                windows: account.windows.map {
                    Window(kind: $0.kind.rawValue, title: $0.title, remaining: Int($0.remainingPercent.rounded()),
                           resetsAtMinute: $0.resetsAt.map { Int(($0.timeIntervalSince1970 / 60).rounded()) },
                           resetNote: $0.resetNote)
                },
                limitReached: account.limitReached,
                stale: account.stale,
                unavailable: account.unavailable?.rawValue
            )
        }
    }

    /// A short stable tag: FNV-1a over the sorted-key JSON, hex.
    var tag: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}

extension CompanionStatus {
    /// The snapshot without the parts that change on every read — the Mac's
    /// clock and the activity timestamp — for "did anything shown change".
    var shownPart: CompanionStatus {
        var copy = self
        copy.serverTime = Date(timeIntervalSince1970: 0)
        if var activity = copy.activity {
            activity.lastActiveAt = nil
            copy.activity = activity
        }
        return copy
    }

    /// Permission requests waiting, for the cadence.
    var pendingPermissions: Int {
        attention.filter { $0.kind == .permission }.count
    }
}
