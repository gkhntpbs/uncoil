import XCTest
@testable import Uncoil

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

/// A controllable pair of clocks.
private final class FakeClock {
    var wall = t0
    var monotonic: TimeInterval = 1_000

    func advance(minutes: Double) {
        wall = wall.addingTimeInterval(minutes * 60)
        monotonic += minutes * 60
    }

    var clock: ActivityClock {
        ActivityClock(wall: { [unowned self] in wall }, monotonic: { [unowned self] in monotonic })
    }
}

// MARK: - Database

final class EconomicsDatabaseTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("economics-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func open() throws -> EconomicsDatabase {
        try EconomicsDatabase(dataDirectory: directory, deviceID: "test", appVersion: "test")
    }

    private func span(_ project: UUID = UUID(), start: Double, end: Double, state: String = "running") -> ActivitySpan {
        ActivitySpan(actor: .agent, projectID: project, sessionID: UUID(), provider: .claude,
                     state: state, start: at(start), end: at(end))
    }

    func testHistoryIsAppendOnly() throws {
        let db = try open()
        try db.insert(span(start: 0, end: 10))
        XCTAssertThrowsError(try db.run("UPDATE spans SET end_ms = 0;", []))
        XCTAssertThrowsError(try db.run("DELETE FROM spans;", []))
        try db.insert(RateRecord(scope: .global, hourly: Money(50, "USD"), effectiveFrom: t0))
        XCTAssertThrowsError(try db.run("UPDATE rates SET payload = '';", []))
        XCTAssertThrowsError(try db.run("DELETE FROM rates;", []))
        XCTAssertEqual(try db.spans(overlapping: DateInterval(start: at(-60), end: at(60))).count, 1)
    }

    func testRecordsSurviveReopening() throws {
        let original = span(start: 0, end: 10)
        try open().insert(original)
        let spans = try open().spans(overlapping: DateInterval(start: at(-60), end: at(60)))
        XCTAssertEqual(spans, [original])
    }

    func testRangeQueryAndVoids() throws {
        let db = try open()
        let inside = span(start: 0, end: 10)
        let voided = span(start: 5, end: 15)
        try db.insert(inside)
        try db.insert(voided)
        try db.insert(span(start: 200, end: 210))
        try db.insert(VoidRecord(targetID: voided.id, reason: "wrong project"))
        XCTAssertEqual(try db.spans(overlapping: DateInterval(start: at(-5), end: at(60))), [inside])
    }

    func testExportImportMergesWithoutDuplicatesOrLoss() throws {
        let db = try open()
        let a = span(start: 0, end: 10)
        try db.insert(a)
        try db.insert(RateRecord(scope: .global, hourly: Money(50, "usd"), effectiveFrom: t0))
        try db.insert(ExpenseRecord(title: "Server", category: "hosting", provenance: .manual,
                                    amount: Money(Decimal(string: "12.34")!, "EUR"), date: at(1)))
        let export = try db.exportNDJSON()
        XCTAssertEqual(export.split(separator: "\n").count, 3)

        let b = span(start: 20, end: 30)
        try db.insert(b)
        XCTAssertEqual(try db.importNDJSON(export + "not json\n"), 1, "the bad line is skipped")
        let range = DateInterval(start: at(-60), end: at(60))
        XCTAssertEqual(try db.spans(overlapping: range), [a, b], "import adds nothing twice and loses nothing")
        XCTAssertEqual(try db.expenses(in: range).first?.amount.amountString, "12.34")
        XCTAssertEqual(try db.rates().count, 1)
    }

    func testAPendingRestoreIsMergedOnOpen() throws {
        let a = span(start: 0, end: 10)
        let export: String
        do {
            let source = try EconomicsDatabase(
                url: directory.appendingPathComponent("other.sqlite"), deviceID: "x", appVersion: "x"
            )
            try source.insert(a)
            export = try source.exportNDJSON()
        }
        try export.write(
            to: directory.appendingPathComponent(EconomicsDatabase.restoreFileName),
            atomically: true, encoding: .utf8
        )
        let db = try open()
        XCTAssertEqual(try db.spans(overlapping: DateInterval(start: at(-60), end: at(60))), [a])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(EconomicsDatabase.restoreFileName).path
        ))
    }

    func testBackupCarriesEconomicsAsNDJSON() throws {
        try open().insert(span(start: 0, end: 10))
        let service = BackupService(
            dataDirectory: directory,
            extensionLayout: ExtensionStoreLayout(root: directory.appendingPathComponent("ext")),
            appVersion: "test"
        )
        let backup = service.build(contents: [.economics])
        let entry = try XCTUnwrap(backup.entries(for: .economics).first)
        XCTAssertEqual(entry.relativePath, EconomicsDatabase.restoreFileName)
        XCTAssertTrue(entry.payload.contains(#""table":"spans""#))
        XCTAssertTrue(BackupContent.defaults.contains(.economics))
    }
}

// MARK: - Recorder

@MainActor
final class ActivityRecorderTests: XCTestCase {
    private var directory: URL!
    private var db: EconomicsDatabase!
    private var clock: FakeClock!
    private var statuses: [UUID: AgentSessionStatus] = [:]
    private let project = UUID()
    private let session = UUID()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("recorder-\(UUID().uuidString)", isDirectory: true)
        db = try EconomicsDatabase(dataDirectory: directory, deviceID: "test", appVersion: "test")
        clock = FakeClock()
        statuses = [:]
    }

    override func tearDownWithError() throws {
        db = nil  // close before the file goes away
        try? FileManager.default.removeItem(at: directory)
    }

    private func recorder() -> ActivityRecorder {
        let project = project
        return ActivityRecorder(
            database: db, clock: clock.clock,
            sessionInfo: { _ in ActivitySessionInfo(projectID: project, provider: .codex, modelID: "m") },
            currentStatus: { [unowned self] in statuses[$0] ?? .unknown },
            liveSessions: { [unowned self] in Array(statuses.keys) }
        )
    }

    private var all: [ActivitySpan] {
        (try? db.spans(overlapping: DateInterval(start: at(-600), end: at(600)))) ?? []
    }

    func testATransitionClosesTheSpanWithItsMonotonicDuration() {
        let r = recorder()
        r.statusChanged(session, to: .thinking)
        clock.advance(minutes: 3)
        clock.wall = clock.wall.addingTimeInterval(3600)  // the wall clock jumps an hour
        r.statusChanged(session, to: .idle)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].duration, 180, accuracy: 0.01, "the jump does not stretch the span")
        XCTAssertEqual(all[0].state, "thinking")
        XCTAssertEqual(all[0].provider, .codex)
        XCTAssertEqual(all[0].closedBy, .transition)
        XCTAssertTrue(r.open.isEmpty)
    }

    func testEachRawStatusIsItsOwnSpanAndRepeatsDoNotSplit() {
        let r = recorder()
        r.statusChanged(session, to: .thinking)
        clock.advance(minutes: 1)
        r.statusChanged(session, to: .thinking)
        clock.advance(minutes: 1)
        r.statusChanged(session, to: .running)
        clock.advance(minutes: 1)
        r.statusChanged(session, to: .completed)
        XCTAssertEqual(all.map(\.state), ["thinking", "running"])
        XCTAssertEqual(all.map(\.duration), [120, 60])
    }

    func testUnknownNeverOpensASpan() {
        let r = recorder()
        r.statusChanged(session, to: .unknown)
        r.statusChanged(session, to: .hibernated)
        XCTAssertTrue(r.open.isEmpty)
    }

    func testPauseClosesEverythingAndResumeReadsTheStatusNow() throws {
        let r = recorder()
        statuses[session] = .running
        r.statusChanged(session, to: .running)
        clock.advance(minutes: 2)
        r.pause()
        XCTAssertEqual(all.first?.closedBy, .pause)
        clock.advance(minutes: 60)  // asleep
        r.statusChanged(session, to: .thinking)
        XCTAssertTrue(r.open.isEmpty, "nothing opens while paused")
        statuses[session] = .idle
        r.resume()
        XCTAssertTrue(r.open.isEmpty, "the session went idle while the Mac slept")
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].duration, 120)
        let signals = try db.signals(in: DateInterval(start: at(-10), end: at(100)), lookback: 0)
        XCTAssertEqual(signals.map(\.kind), [.break])
    }

    func testACrashIsRecoveredAtTheLastCheckpoint() {
        do {
            let r = recorder()
            r.statusChanged(session, to: .running)
            clock.advance(minutes: 5)
            r.checkpoint()
            clock.advance(minutes: 0.5)
            // The process dies here: nothing closes the span.
        }
        clock.advance(minutes: 120)
        recorder().start()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].duration, 300, accuracy: 0.01, "closed at its checkpoint, not at relaunch")
        XCTAssertEqual(all[0].closedBy, .recovery)
        XCTAssertTrue(all[0].isEstimatedEnd)
    }

    func testKeystrokesAreThrottledButPromptsAreNot() throws {
        let r = recorder()
        r.humanSignal(.keystroke, session: session)
        clock.advance(minutes: 0.1)
        r.humanSignal(.keystroke, session: session)
        r.humanSignal(.prompt, session: session)
        clock.advance(minutes: 1)
        r.humanSignal(.keystroke, session: session)
        let signals = try db.signals(in: DateInterval(start: at(-10), end: at(10)), lookback: 0)
        XCTAssertEqual(signals.map(\.kind), [.keystroke, .prompt, .keystroke])
        XCTAssertEqual(signals.first?.projectID, project)
    }
}

// MARK: - Calculator

final class ActivityCalculatorTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let range = DateInterval(start: at(-600), end: at(600))

    private func signal(_ minute: Double, _ project: UUID?, _ kind: HumanSignal.Kind = .prompt) -> HumanSignal {
        HumanSignal(at: at(minute), kind: kind, projectID: project)
    }

    private func agent(_ project: UUID, _ start: Double, _ end: Double, _ state: AgentSessionStatus = .running,
                       provider: AgentProvider = .claude) -> ActivitySpan {
        ActivitySpan(actor: .agent, projectID: project, sessionID: UUID(), provider: provider,
                     state: state.rawValue, start: at(start), end: at(end))
    }

    func testParallelAgentsDoNotInflateHumanTime() {
        let signals = [signal(0, a), signal(2, a)]  // 2 + 5 = 7 human minutes
        let spans = (0..<5).map { _ in agent(a, 0, 60) }
        let s = ActivityCalculator.summary(spans: spans, signals: signals, range: range)
        XCTAssertEqual(s.human, 7 * 60)
        XCTAssertEqual(s.agentActiveSum, 5 * 3600, "five agents for an hour are five agent-hours")
        XCTAssertEqual(s.agentActiveWall, 3600, "but one hour of wall time")
        XCTAssertEqual(s.elapsed, 3600)
    }

    func testSwitchingProjectsHandsTimeOverInsteadOfCountingItTwice() {
        let signals = [signal(0, a), signal(2, b)]
        let intervals = ActivityCalculator.humanIntervals(signals: signals, manual: [])
        XCTAssertEqual(intervals.map(\.projectID), [a, b])
        XCTAssertEqual(intervals.map(\.interval.duration), [120, 300])
        let total = ActivityCalculator.summary(spans: [], signals: signals, range: range).human
        let perProject = [a, b].map {
            ActivityCalculator.summary(spans: [], signals: signals, range: range, projectID: $0).human
        }
        XCTAssertEqual(perProject.reduce(0, +), total, "project totals add up to the global one")
    }

    func testABreakEndsTheWindowAndTheIdleWindowIsAPolicy() {
        let signals = [signal(0, a), signal(1, nil, .break)]
        XCTAssertEqual(ActivityCalculator.summary(spans: [], signals: signals, range: range).human, 60)
        let longer = ActivityPolicy(idleWindow: 10 * 60)
        XCTAssertEqual(
            ActivityCalculator.summary(spans: [], signals: [signal(0, a)], range: range, policy: longer).human,
            600, "re-reading with another window changes history consistently"
        )
    }

    func testManualTimeWinsWhereItOverlapsMeasuredTime() {
        let signals = [signal(0, a), signal(4, a)]  // measured 0–9
        let manual = ActivitySpan(actor: .human, source: .manual, projectID: b,
                                  state: "manual", start: at(3), end: at(20), closedBy: .manual)
        let s = ActivityCalculator.summary(spans: [manual], signals: signals, range: range)
        XCTAssertEqual(s.human, 20 * 60, "0–3 measured plus 3–20 manual, nothing twice")
        XCTAssertEqual(s.humanManual, 17 * 60)
        XCTAssertEqual(
            ActivityCalculator.summary(spans: [manual], signals: signals, range: range, projectID: a).human, 180
        )
    }

    func testAgentClassesProvidersAndRecoveredTime() {
        var recovered = agent(a, 10, 20, .thinking, provider: .codex)
        recovered.closedBy = .recovery
        let spans = [
            agent(a, 0, 10), recovered,
            agent(a, 20, 30, .waitingForBackground),
            agent(a, 30, 40, .waitingForInput),
            agent(a, 40, 50, .idle),
        ]
        let s = ActivityCalculator.summary(spans: spans, signals: [], range: range)
        XCTAssertEqual(s.agentActiveSum, 1200)
        XCTAssertEqual(s.agentBackground, 600)
        XCTAssertEqual(s.agentWaiting, 600)
        XCTAssertEqual(s.agentActiveByProvider, [.claude: 600, .codex: 600])
        XCTAssertEqual(s.agentEstimatedEnd, 600)
        XCTAssertEqual(s.elapsed, 1800, "waiting on the user is not work time")
    }

    func testEverythingIsClippedToTheRange() {
        let s = ActivityCalculator.summary(
            spans: [agent(a, 0, 60)], signals: [],
            range: DateInterval(start: at(30), end: at(45))
        )
        XCTAssertEqual(s.agentActiveSum, 900)
    }
}

// MARK: - Valuation

final class LaborValuationTests: XCTestCase {
    private let p = UUID()

    private func hours(_ start: Double, _ end: Double) -> HumanInterval {
        HumanInterval(projectID: p, interval: DateInterval(start: at(start * 60), end: at(end * 60)), source: .measured)
    }

    func testARateChangeNeverReachesBackIntoHistory() {
        let old = RateRecord(scope: .global, hourly: Money(50, "USD"), effectiveFrom: at(0))
        let work = [hours(1, 3)]
        let before = LaborValuation.total(LaborValuation.lines(for: work, rates: [old]))
        let raise = RateRecord(scope: .global, hourly: Money(80, "USD"), effectiveFrom: at(10 * 60))
        let after = LaborValuation.total(LaborValuation.lines(for: work, rates: [old, raise]))
        XCTAssertEqual(before.amount(in: "USD"), 100)
        XCTAssertEqual(after, before)
    }

    func testAnIntervalIsSplitWhereARateTakesEffect() {
        let rates = [
            RateRecord(scope: .global, hourly: Money(50, "USD"), effectiveFrom: at(0)),
            RateRecord(scope: .global, hourly: Money(80, "USD"), effectiveFrom: at(2 * 60)),
        ]
        let lines = LaborValuation.lines(for: [hours(1, 3)], rates: rates)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(LaborValuation.total(lines).amount(in: "USD"), 130)
    }

    func testAProjectRateOverridesTheGlobalOneAndTiesGoToTheLatest() {
        let rates = [
            RateRecord(scope: .global, hourly: Money(50, "USD"), effectiveFrom: at(0)),
            RateRecord(scope: .project(p), hourly: Money(1000, "TRY"), effectiveFrom: at(0), createdAt: at(1)),
            RateRecord(scope: .project(p), hourly: Money(1500, "TRY"), effectiveFrom: at(0), createdAt: at(2)),
        ]
        let total = LaborValuation.total(LaborValuation.lines(for: [hours(1, 2)], rates: rates))
        XCTAssertEqual(total.currencies, ["TRY"])
        XCTAssertEqual(total.amount(in: "TRY"), 1500)
    }

    func testTimeWithoutARateIsReportedNotZeroed() {
        let lines = LaborValuation.lines(for: [hours(1, 2)], rates: [])
        XCTAssertTrue(LaborValuation.total(lines).isEmpty)
        XCTAssertEqual(LaborValuation.unpricedDuration(lines), 3600)
    }

    func testMoneyIsExactDecimal() {
        var totals = MoneyTotals()
        for _ in 0..<10 { totals.add(Money(Decimal(string: "0.1")!, "EUR")) }
        XCTAssertEqual(totals.amount(in: "EUR"), 1)
        XCTAssertEqual(Money(Decimal(string: "2.345")!, "EUR").rounded().amountString, "2.35")
    }

    func testExpensesStaySeparatedByProvenance() {
        let expenses = [
            ExpenseRecord(projectID: p, title: "API", category: "ai", provenance: .measured,
                          amount: Money(10, "USD"), date: t0),
            ExpenseRecord(projectID: p, title: "Plan", category: "ai", provenance: .allocated,
                          amount: Money(20, "USD"), date: t0),
            ExpenseRecord(projectID: nil, title: "Shared", category: "hosting", provenance: .manual,
                          amount: Money(5, "EUR"), date: t0),
        ]
        let project = ExpenseSummary.totals(expenses, projectID: p)
        XCTAssertEqual(project[.measured]?.amount(in: "USD"), 10)
        XCTAssertEqual(project[.allocated]?.amount(in: "USD"), 20)
        XCTAssertNil(project[.manual])
        XCTAssertEqual(ExpenseSummary.totals(expenses, projectID: nil)[.manual]?.amount(in: "EUR"), 5)
    }
}
