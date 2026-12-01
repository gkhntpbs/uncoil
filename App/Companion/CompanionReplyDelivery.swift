import Foundation

// Delivering a preset reply from a device, without trusting a check made
// seconds earlier.
//
// Typing into a terminal agent is slow on purpose: wait until its input is
// ready (seconds), type the text, wait for it to land, press Enter. A check of
// the session's state made once, when the request arrived, says nothing about
// the moment Enter is pressed — by then the user may have started a turn at
// the Mac, or a second reply may have arrived, and the agent may be showing a
// permission prompt whose default answer Enter would pick. So:
//
// - one reply per session at a time: a session with a reply in flight (or
//   delivered and not yet moved on) refuses the next;
// - the state is checked again right before the text is typed and again
//   right before Enter, and the delivery is called off if it changed.

/// The steps of one delivery, and the order they run in.
enum CompanionReplyDelivery {
    enum Result: Equatable, Sendable {
        case delivered
        /// Called off because the session was no longer eligible, at `stage`
        /// (`before_text` or `before_enter`).
        case aborted(stage: String)
    }

    /// What delivering means for one session. A structured session has no
    /// keystrokes: everything but `pressEnter` (its submit) is empty.
    struct Steps {
        var waitUntilReady: @MainActor () async -> Void
        var typeText: @MainActor () -> Void
        var settle: @MainActor () async -> Void
        var pressEnter: @MainActor () -> Void
    }

    @MainActor
    static func run(_ steps: Steps, stillEligible: @MainActor () -> Bool) async -> Result {
        await steps.waitUntilReady()
        guard stillEligible() else { return .aborted(stage: "before_text") }
        steps.typeText()
        await steps.settle()
        guard stillEligible() else { return .aborted(stage: "before_enter") }
        steps.pressEnter()
        return .delivered
    }
}

/// One reply per session, re-checked at every step that could do harm.
@MainActor
final class CompanionReplyCoordinator {
    /// A lock no status change released is dropped after this long: well
    /// past the longest wait for a terminal's input (12 s) and the typing.
    static let lockTimeout: TimeInterval = 60

    private struct Lock {
        var since: Date
        var delivered: Bool
    }

    /// Whether a reply may go to this session now, evaluated afresh.
    let eligibility: @MainActor (UUID) -> CompanionReplyOutcome
    /// The session's status, to release a delivered reply's lock once the
    /// session moved on.
    let status: @MainActor (UUID) -> AgentSessionStatus
    /// How to deliver text to this session; nil for an unknown one.
    let steps: @MainActor (UUID, String) -> CompanionReplyDelivery.Steps?
    /// A delivery was called off: (session, device, stage).
    var onAborted: @MainActor (UUID, UUID, String) -> Void = { _, _, _ in }
    var clock: () -> Date = Date.init

    private var locks: [UUID: Lock] = [:]
    /// The latest delivery, for the tests to await.
    private(set) var lastDelivery: Task<CompanionReplyDelivery.Result, Never>?

    init(
        eligibility: @escaping @MainActor (UUID) -> CompanionReplyOutcome,
        status: @escaping @MainActor (UUID) -> AgentSessionStatus,
        steps: @escaping @MainActor (UUID, String) -> CompanionReplyDelivery.Steps?
    ) {
        self.eligibility = eligibility
        self.status = status
        self.steps = steps
    }

    /// Whether a reply to this session is still on its way, or delivered
    /// and the session has not left "waiting for input" yet.
    func isInFlight(_ id: UUID) -> Bool {
        guard let lock = locks[id] else { return false }
        if clock().timeIntervalSince(lock.since) >= Self.lockTimeout
            || (lock.delivered && status(id) != .waitingForInput) {
            locks[id] = nil
            return false
        }
        return true
    }

    /// What `/v1/status` says: a reply could go now.
    func canReply(_ id: UUID) -> Bool {
        !isInFlight(id) && eligibility(id) == .sent
    }

    /// Starts a delivery and answers at once; the delivery re-checks the
    /// session before typing and before Enter.
    func send(_ id: UUID, text: String, device: UUID) -> CompanionReplyOutcome {
        if isInFlight(id) { return .inFlight }
        let outcome = eligibility(id)
        guard outcome == .sent else { return outcome }
        guard let steps = steps(id, text) else { return .unknownSession }
        locks[id] = Lock(since: clock(), delivered: false)
        let eligibility = self.eligibility
        lastDelivery = Task { @MainActor [weak self] in
            let result = await CompanionReplyDelivery.run(steps) { eligibility(id) == .sent }
            guard let self else { return result }
            switch result {
            case .delivered:
                self.locks[id]?.delivered = true
            case .aborted(let stage):
                self.locks[id] = nil
                self.onAborted(id, device, stage)
            }
            return result
        }
        return .sent
    }

    /// The session's status changed: a delivered reply's lock goes once the
    /// session left "waiting for input" (the reply started a turn).
    func statusChanged(_ id: UUID) {
        _ = isInFlight(id)
    }

    var inFlightSessions: [UUID] { Array(locks.keys) }
}
