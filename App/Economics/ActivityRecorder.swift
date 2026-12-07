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
    var accountID: UUID?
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
    private var lastLimit: [String: LimitSample] = [:]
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

    // MARK: - Reading

    /// Everything recorded that touches `range` — the spans still open carried
    /// up to now, and the signals from one idle window before it, so a window
    /// opened just before the range still reaches into it.
    ///
    /// History imported from agents' transcripts is merged in, filed under
    /// whichever of `projects` (id and root folder) its folder belongs to.
    func activity(
        in range: DateInterval,
        projects: [(id: UUID, path: String)] = [],
        policy: ActivityPolicy = .standard
    ) throws -> EconomicsActivity {
        var spans = try database.spans(overlapping: range)
        for pending in open.values {
            var span = pending.span
            span.end = end(of: pending)
            if span.end > range.start, span.start < range.end { spans.append(span) }
        }
        let signals = try database.signals(in: range, lookback: policy.idleWindow)
        var resolver = ProjectPathResolver(projects: projects)
        return EconomicsHistory.merge(
            measured: EconomicsActivity(spans: spans, signals: signals),
            imported: try database.importedActivity(overlapping: range, lookback: policy.idleWindow),
            usage: try database.tokenUsage(in: range),
            resolver: &resolver
        )
    }

    // MARK: - Rates

    func rates() throws -> [RateRecord] {
        try database.rates()
    }

    /// A new hourly rate from `effectiveFrom` on. Earlier work keeps the rate
    /// it was done at.
    func setRate(_ rate: RateRecord) throws {
        try database.insert(rate)
    }

    func expenses() throws -> [ExpenseRecord] {
        try database.expenses(in: DateInterval(start: .distantPast, end: .distantFuture))
    }

    func addExpense(_ expense: ExpenseRecord) throws {
        try database.insert(expense)
    }

    func billing() throws -> [BillingRecord] {
        try database.billing()
    }

    func addBilling(_ record: BillingRecord) throws {
        try database.insert(record)
    }

    func limitSamples(since: Date) throws -> [LimitSample] {
        try database.limitSamples(since: since)
    }

    /// Keeps a reading of each long limit window — a week, a month — so a
    /// week's use can be shared out among projects later. Written only when
    /// the figure moved, or hourly, so a refresh every minute stays cheap.
    func recordLimits(_ snapshot: UsageSnapshot, accountID: UUID?) {
        guard !snapshot.stale else { return }
        let windows = ([snapshot.secondaryWindow] + snapshot.extraWindows.map { Optional($0) })
            .compactMap { $0 }
            .filter { ($0.windowMinutes ?? 7 * 24 * 60) >= 24 * 60 && $0.resetsAt != nil && $0.modelID == nil }
        for window in windows {
            let sample = LimitSample(
                provider: snapshot.provider, accountID: accountID, windowID: window.id, title: window.title,
                usedPercent: window.usedPercent, resetsAt: window.resetsAt, windowMinutes: window.windowMinutes,
                at: snapshot.updatedAt
            )
            if let last = lastLimit[sample.key], abs(last.usedPercent - sample.usedPercent) < 0.5,
               sample.at.timeIntervalSince(last.at) < 3_600 { continue }
            lastLimit[sample.key] = sample
            try? database.insert(sample)
        }
    }

    func subscriptions() throws -> [SubscriptionRecord] {
        try database.subscriptions()
    }

    func addSubscription(_ subscription: SubscriptionRecord) throws {
        try database.insert(subscription)
    }

    /// Cancels a record — a subscription, a rate — without deleting it.
    func void(_ id: UUID, reason: String? = nil) throws {
        try database.insert(VoidRecord(targetID: id, reason: reason))
    }

    func storeReference(fx: [FXRate] = [], inflation: [InflationRate] = []) throws {
        if !fx.isEmpty { try database.store(fx) }
        if !inflation.isEmpty { try database.store(inflation) }
    }

    func fxRates() throws -> [FXRate] {
        try database.fxRates()
    }

    func inflation(country: String) throws -> [InflationRate] {
        try database.inflation(country: country)
    }

    /// How far back imported history reaches.
    func earliestImport() throws -> Date? {
        try database.earliestImport()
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
                provider: info.provider, accountID: info.accountID, modelID: info.modelID,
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
