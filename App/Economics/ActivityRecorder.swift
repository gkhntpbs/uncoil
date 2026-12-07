import Foundation

/// Two clocks: wall time to say *when*, monotonic time to say *how long*.
/// A wall-clock jump (NTP, a manual change) cannot stretch a measured span.
struct ActivityClock {
    var wall: () -> Date
    /// Seconds on a clock that never goes backwards within a boot.
    var monotonic: () -> TimeInterval

    static let system = ActivityClock(
        wall: { Date() },
        monotonic: { ProcessInfo.processInfo.systemUptime }
    )
}

/// What the recorder needs to know about a session to file its time.
struct ActivitySessionInfo: Equatable {
    var projectID: UUID
    var provider: AgentProvider
    var modelID: String?
}

/// Turns what Uncoil observes — status changes, prompts, keystrokes, sleep —
/// into activity records.
///
/// Agent spans open on a transition into an effort status and close on the
/// next change, with their duration taken from the monotonic clock. While
/// open they are checkpointed, so a crash loses at most one interval: at the
/// next launch they are closed at their last checkpoint and marked
/// `recovery`. Sleep, screen lock and switching users pause everything; the
/// spans reopen on resume from the session's status at that moment, never
/// from the old one.
@MainActor
final class ActivityRecorder {
    /// The running app's recorder; nil in tests and when Economics is off.
    static var shared: ActivityRecorder?

    static let checkpointInterval: TimeInterval = 60
    /// Keystrokes arrive many per second; one signal per this many seconds
    /// per session is plenty for a window measured in minutes.
    static let signalThrottle: TimeInterval = 15

    private let database: EconomicsDatabase
    private let clock: ActivityClock
    private let sessionInfo: (UUID) -> ActivitySessionInfo?
    private let currentStatus: (UUID) -> AgentSessionStatus
    private let liveSessions: () -> [UUID]

    private(set) var open: [UUID: OpenSpan] = [:]
    private(set) var isPaused = false
    private var lastSignal: [UUID: TimeInterval] = [:]
    /// Errors are logged, never thrown into the UI: losing a record must not
    /// break a session.
    var onError: (Error) -> Void = { _ in }

    init(
        database: EconomicsDatabase,
        clock: ActivityClock = .system,
        sessionInfo: @escaping (UUID) -> ActivitySessionInfo?,
        currentStatus: @escaping (UUID) -> AgentSessionStatus,
        liveSessions: @escaping () -> [UUID]
    ) {
        self.database = database
        self.clock = clock
        self.sessionInfo = sessionInfo
        self.currentStatus = currentStatus
        self.liveSessions = liveSessions
    }

    // MARK: - Lifecycle

    /// Closes whatever a previous process left open, at its last checkpoint.
    /// Call once at launch, before anything is recorded.
    func recoverAfterLaunch() {
        do {
            for (pending, lastSeen) in try database.openSpans() {
                var span = pending.span
                span.end = max(span.start, lastSeen)
                span.closedBy = .recovery
                try database.close(span)
            }
        } catch { onError(error) }
    }

    /// Recovers, then opens spans for sessions already working.
    func start() {
        recoverAfterLaunch()
        for id in liveSessions() { openIfWorking(id, status: currentStatus(id)) }
    }

    /// Checkpoints every open span. Call every `checkpointInterval`.
    func checkpoint() {
        for pending in open.values {
            do { try database.checkpoint(pending, lastSeen: end(of: pending)) } catch { onError(error) }
        }
    }

    /// Sleep, lock or a user switch: close everything and end the human window.
    func pause() {
        guard !isPaused else { return }
        closeAll(.pause)
        isPaused = true
    }

    /// Back from a pause: reopen spans for sessions that are working *now*.
    func resume() {
        guard isPaused else { return }
        isPaused = false
        for id in liveSessions() { openIfWorking(id, status: currentStatus(id)) }
    }

    /// Uncoil is quitting.
    func shutdown() {
        closeAll(.shutdown)
    }

    // MARK: - Events

    func statusChanged(_ sessionID: UUID, to status: AgentSessionStatus) {
        if let current = open[sessionID] {
            guard current.span.state != status.rawValue else { return }
            close(sessionID, .transition)
        }
        guard !isPaused else { return }
        openIfWorking(sessionID, status: status)
    }

    /// The user did something in a session: sent a prompt, typed a key.
    func humanSignal(_ kind: HumanSignal.Kind, session sessionID: UUID) {
        guard !isPaused, let info = sessionInfo(sessionID) else { return }
        let now = clock.monotonic()
        if kind != .prompt, let last = lastSignal[sessionID], now - last < Self.signalThrottle { return }
        lastSignal[sessionID] = now
        record(HumanSignal(at: clock.wall(), kind: kind, projectID: info.projectID, sessionID: sessionID))
    }

    // MARK: - Internals

    private func openIfWorking(_ sessionID: UUID, status: AgentSessionStatus) {
        guard AgentEffortClass(status: status) != nil, open[sessionID] == nil,
              let info = sessionInfo(sessionID) else { return }
        let now = clock.wall()
        let pending = OpenSpan(
            span: ActivitySpan(
                actor: .agent, projectID: info.projectID, sessionID: sessionID,
                provider: info.provider, modelID: info.modelID,
                state: status.rawValue, start: now, end: now
            ),
            monotonicStart: clock.monotonic()
        )
        open[sessionID] = pending
        do { try database.checkpoint(pending, lastSeen: now) } catch { onError(error) }
    }

    private func close(_ sessionID: UUID, _ reason: ActivitySpan.ClosedBy) {
        guard let pending = open.removeValue(forKey: sessionID) else { return }
        var span = pending.span
        span.end = end(of: pending)
        span.closedBy = reason
        do { try database.close(span) } catch { onError(error) }
    }

    private func closeAll(_ reason: ActivitySpan.ClosedBy) {
        for id in Array(open.keys) { close(id, reason) }
        guard !isPaused else { return }
        record(HumanSignal(at: clock.wall(), kind: .break))
    }

    /// Start plus the monotonic time since — never the wall clock's opinion.
    private func end(of pending: OpenSpan) -> Date {
        pending.span.start.addingTimeInterval(max(0, clock.monotonic() - pending.monotonicStart))
    }

    private func record(_ signal: HumanSignal) {
        do { try database.insert(signal) } catch { onError(error) }
    }
}
