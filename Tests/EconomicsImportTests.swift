import XCTest
@testable import Uncoil

final class ModelPricingTests: XCTestCase {
    private func usage(_ model: String, input: Int = 0, output: Int = 0, read: Int = 0, write5m: Int = 0, write1h: Int = 0, fast: Bool = false) -> TokenUsageRecord {
        TokenUsageRecord(
            id: UUID(), at: .now, provider: model.hasPrefix("gpt") ? .codex : .claude, model: model, cwd: "/p",
            inputTokens: input, outputTokens: output, cacheReadTokens: read,
            cacheWrite5mTokens: write5m, cacheWrite1hTokens: write1h, isFast: fast
        )
    }

    /// Claude Code's own cost for a real session's Opus 5.5 usage: 64.3695796.
    func testOpusMatchesClaudeCodesOwnFigure() throws {
        let cost = try XCTUnwrap(ModelPricing.cost(usage(
            "claude-opus-5-5", input: 32_526, output: 620_188, read: 182_196_268, write5m: 4_086, write1h: 1_922_004
        )))
        XCTAssertEqual(NSDecimalNumber(decimal: cost).doubleValue, 64.3695796, accuracy: 0.0001)
    }

    func testLongestPrefixWins() {
        XCTAssertEqual(ModelPricing.entry(for: "claude-opus-5-5")?.prefix, "claude-opus-5-5")
        XCTAssertEqual(ModelPricing.entry(for: "claude-opus-5")?.prefix, "claude-opus-5")
        XCTAssertEqual(ModelPricing.entry(for: "claude-opus-4-1-20250805")?.prefix, "claude-opus-4")
        XCTAssertEqual(ModelPricing.entry(for: "claude-sonnet-4-6[1m]")?.prefix, "claude-sonnet-4")
        XCTAssertNil(ModelPricing.entry(for: "gpt-6.2-astra"))
    }

    func testFastModeAndLongPrompts() throws {
        let fast = try XCTUnwrap(ModelPricing.cost(usage("claude-opus-5-5", output: 1_000_000, fast: true)))
        XCTAssertEqual(fast, 40)
        let short = try XCTUnwrap(ModelPricing.cost(usage("claude-haiku-5-5", input: 50_000)))
        XCTAssertEqual(short, Decimal(string: "0.005"))
        let long = try XCTUnwrap(ModelPricing.cost(usage("claude-haiku-5-5", input: 200_000)))
        XCTAssertEqual(long, Decimal(string: "0.1"))
    }

    func testUnknownModelIsUnpricedNotFree() {
        XCTAssertNil(ModelPricing.cost(usage("some-new-model", input: 1_000)))
    }

    func testStableIDs() {
        XCTAssertEqual(UUID.stable("a"), UUID.stable("a"))
        XCTAssertNotEqual(UUID.stable("a"), UUID.stable("b"))
    }
}

final class TranscriptParserTests: XCTestCase {
    private func claude(_ lines: [String], countsTime: Bool = true, state: inout TranscriptState) -> TranscriptOutput {
        var output = TranscriptOutput()
        for line in lines {
            ClaudeTranscript.consume(Substring(line), key: "s.jsonl", countsTime: countsTime, state: &state, into: &output)
        }
        return output
    }

    private func prompt(_ time: String, _ text: String = "fix the bug") -> String {
        #"{"type":"user","cwd":"/repo","timestamp":"\#(time)","message":{"role":"user","content":"\#(text)"}}"#
    }

    private func assistant(_ time: String, id: String, output: Int = 100) -> String {
        #"{"type":"assistant","cwd":"/repo","requestId":"r-\#(id)","timestamp":"\#(time)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":3,"output_tokens":\#(output),"cache_read_input_tokens":1000,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":500}}}}"#
    }

    private func toolResult(_ time: String) -> String {
        #"{"type":"user","cwd":"/repo","timestamp":"\#(time)","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#
    }

    func testClaudeTurnBecomesOneStretchAndOnePrompt() {
        var state = TranscriptState()
        var output = claude([
            prompt("2026-12-01T10:00:00.000Z"),
            assistant("2026-12-01T10:00:20.000Z", id: "m1"),
            toolResult("2026-12-01T10:04:00.000Z"),
            assistant("2026-12-01T10:06:00.000Z", id: "m2"),
            // The same response written again for another content block.
            assistant("2026-12-01T10:06:01.000Z", id: "m2"),
        ], state: &state)
        XCTAssertEqual(output.activity.filter { $0.kind == .prompt }.count, 1)
        XCTAssertEqual(Set(output.usage.map(\.id)).count, 2, "a repeated message id is one response")
        XCTAssertEqual(output.usage.first?.cacheWrite1hTokens, 500)
        XCTAssertEqual(output.usage.first?.cacheWrite5mTokens, 0)

        // Still open: the stretch is written once it has been quiet long enough.
        XCTAssertTrue(output.activity.filter { $0.kind == .agent }.isEmpty)
        ClaudeTranscript.finish(key: "s.jsonl", now: date("2026-12-01T11:00:00Z"), state: &state, into: &output)
        let stretch = output.activity.first { $0.kind == .agent }
        XCTAssertEqual(stretch?.start, date("2026-12-01T10:00:00Z"))
        XCTAssertEqual(stretch?.end, date("2026-12-01T10:06:01Z"))
        XCTAssertEqual(stretch?.cwd, "/repo")
    }

    func testLongSilenceSplitsWork() {
        var state = TranscriptState()
        let output = claude([
            prompt("2026-12-01T10:00:00.000Z"),
            assistant("2026-12-01T10:02:00.000Z", id: "a"),
            prompt("2026-12-01T13:00:00.000Z"),
            assistant("2026-12-01T13:01:00.000Z", id: "b"),
        ], state: &state)
        let stretches = output.activity.filter { $0.kind == .agent }
        XCTAssertEqual(stretches.count, 1)
        XCTAssertEqual(stretches.first?.end, date("2026-12-01T10:02:00Z"))
    }

    func testInjectedTextIsNotAPrompt() {
        var state = TranscriptState()
        let output = claude([
            prompt("2026-12-01T10:00:00.000Z", "<task-notification>done</task-notification>"),
            prompt("2026-12-01T10:01:00.000Z", "<local-command-caveat>x</local-command-caveat>"),
        ], state: &state)
        XCTAssertTrue(output.activity.filter { $0.kind == .prompt }.isEmpty)
    }

    func testSubagentTranscriptsCountTokensNotTime() {
        var state = TranscriptState()
        let output = claude([
            prompt("2026-12-01T10:00:00.000Z"),
            assistant("2026-12-01T10:00:20.000Z", id: "sub"),
        ], countsTime: false, state: &state)
        XCTAssertEqual(output.usage.count, 1)
        XCTAssertTrue(output.activity.isEmpty)
        XCTAssertNil(state.burstStart)
    }

    func testCodexUsageSplitsCachedTokensOut() {
        var state = TranscriptState()
        var output = TranscriptOutput()
        let lines = [
            #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"session_meta","payload":{"cwd":"/repo/app"}}"#,
            #"{"timestamp":"2026-12-01T10:00:00.100Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.2-sol"}}}"#,
            #"{"timestamp":"2026-12-01T10:00:01.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage"}}}"#,
            #"{"timestamp":"2026-12-01T10:00:05.000Z","type":"response_item","payload":{"type":"message"}}"#,
            #"{"timestamp":"2026-12-01T10:00:06.000Z","type":"token_usage_record","payload":{"response_id":"resp_1","usage":{"input_tokens":30000,"cached_input_tokens":20000,"cache_write_input_tokens":0,"output_tokens":200}}}"#,
            #"{"timestamp":"2026-12-01T10:00:06.100Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":30200},"last_token_usage":{"input_tokens":30000,"cached_input_tokens":20000,"output_tokens":200}}}}"#,
        ]
        for line in lines {
            CodexTranscript.consume(Substring(line), key: "r.jsonl", countsTime: true, state: &state, into: &output)
        }
        XCTAssertEqual(output.usage.count, 1, "token_count repeats the usage record")
        XCTAssertEqual(output.usage.first?.inputTokens, 10_000)
        XCTAssertEqual(output.usage.first?.cacheReadTokens, 20_000)
        XCTAssertEqual(output.usage.first?.model, "gpt-6.2-sol")
        XCTAssertEqual(output.activity.filter { $0.kind == .prompt }.count, 1)
        XCTAssertEqual(state.burstLast, date("2026-12-01T10:00:06.1Z"))
    }

    func testCodexWithoutUsageRecordsFallsBackToTokenCount() {
        var state = TranscriptState()
        var output = TranscriptOutput()
        let lines = [
            #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"turn_context","payload":{"cwd":"/repo","model":"gpt-6.1-terra"}}"#,
            #"{"timestamp":"2026-12-01T10:00:06.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":500},"last_token_usage":{"input_tokens":400,"cached_input_tokens":0,"output_tokens":100}}}}"#,
            #"{"timestamp":"2026-12-01T10:00:07.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":500},"last_token_usage":{"input_tokens":400,"cached_input_tokens":0,"output_tokens":100}}}}"#,
        ]
        for line in lines {
            CodexTranscript.consume(Substring(line), key: "r.jsonl", countsTime: true, state: &state, into: &output)
        }
        XCTAssertEqual(output.usage.count, 1)
        XCTAssertEqual(output.usage.first?.outputTokens, 100)
    }

    private func date(_ text: String) -> Date {
        TranscriptTime.parse(text) ?? ISO8601DateFormatter().date(from: text)!
    }
}

final class TranscriptImporterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("econ-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func line(_ time: String, id: String) -> String {
        #"{"type":"assistant","cwd":"/repo","timestamp":"\#(time)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":10}}}"# + "\n"
    }

    func testReadsOnlyWhatIsNewAndNeverTwice() throws {
        let root = directory.appendingPathComponent("claude")
        let folder = root.appendingPathComponent("projects/-repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcript = folder.appendingPathComponent("s.jsonl")
        // The second line is still being written: no newline yet.
        try (line("2026-12-01T10:00:00Z", id: "a") + #"{"type":"assist"#).write(to: transcript, atomically: true, encoding: .utf8)

        let databaseURL = directory.appendingPathComponent("economics.sqlite")
        let importer = TranscriptImporter(databaseURL: databaseURL, deviceID: "t", appVersion: "t") {
            [TranscriptImporter.Source(provider: .claude, root: root)]
        }
        let now = { ISO8601DateFormatter().date(from: "2026-12-01T10:01:00Z")! }
        try importer.pass(now: now)

        let database = try EconomicsDatabase(url: databaseURL, deviceID: "t", appVersion: "t")
        let all = DateInterval(start: .distantPast, end: .distantFuture)
        XCTAssertEqual(try database.tokenUsage(in: all).count, 1)

        // The half line completes, another follows; the pass reads only those.
        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"ant"}"# + "\n" + line("2026-12-01T10:00:30Z", id: "b")).utf8))
        try handle.close()
        try importer.pass(now: now)
        try importer.pass(now: now)
        XCTAssertEqual(try database.tokenUsage(in: all).map(\.id).count, 2)

        // A later pass closes the stretch of work once it has gone quiet.
        try importer.pass(now: { ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z")! })
        let work = try database.importedActivity(overlapping: all, lookback: 0)
        XCTAssertEqual(work.count, 1)
        XCTAssertEqual(work.first?.end.timeIntervalSince(work.first!.start), 30)
    }

    func testFindsSubagentAndCodexFiles() throws {
        let claude = directory.appendingPathComponent("c")
        let sub = claude.appendingPathComponent("projects/-repo/abc/subagents")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "".write(to: sub.appendingPathComponent("agent-1.jsonl"), atomically: true, encoding: .utf8)
        try "".write(to: claude.appendingPathComponent("projects/-repo/abc.jsonl"), atomically: true, encoding: .utf8)
        let codex = directory.appendingPathComponent("x/sessions/2026/12/01")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try "".write(to: codex.appendingPathComponent("rollout-1.jsonl"), atomically: true, encoding: .utf8)

        let claudeFiles = TranscriptImporter.files(in: .init(provider: .claude, root: claude))
        XCTAssertEqual(claudeFiles.map(\.countsTime).sorted { !$0 && $1 }, [false, true])
        let codexFiles = TranscriptImporter.files(in: .init(provider: .codex, root: directory.appendingPathComponent("x")))
        XCTAssertEqual(codexFiles.map(\.key), ["sessions/2026/12/01/rollout-1.jsonl"])
    }
}

final class EconomicsHistoryTests: XCTestCase {
    private let project = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testFolderResolvesToTheDeepestProject() {
        let inner = UUID()
        var resolver = ProjectPathResolver(projects: [(project, "/work/app"), (inner, "/work/app/packages/web")])
        XCTAssertEqual(resolver.project(for: "/work/app/.uncoil-worktrees/fix"), project)
        XCTAssertEqual(resolver.project(for: "/work/app/packages/web/src"), inner)
        XCTAssertEqual(resolver.project(for: "/work/application"), ProjectPathResolver.outside)
    }

    func testMeasuredTimeWinsOverImported() {
        let measured = ActivitySpan(
            actor: .agent, projectID: project, provider: .claude, state: "running",
            start: t0.addingTimeInterval(600), end: t0.addingTimeInterval(1200)
        )
        let imported = ImportedActivity(
            id: UUID(), kind: .agent, provider: .claude, model: nil, cwd: "/work/app",
            start: t0, end: t0.addingTimeInterval(1800)
        )
        var resolver = ProjectPathResolver(projects: [(project, "/work/app")])
        let merged = EconomicsHistory.merge(
            measured: EconomicsActivity(spans: [measured]), imported: [imported], usage: [], resolver: &resolver
        )
        let range = DateInterval(start: t0, end: t0.addingTimeInterval(3600))
        let summary = ActivityCalculator.summary(spans: merged.spans, signals: merged.signals, range: range)
        XCTAssertEqual(summary.agentActiveSum, 1800, "30 minutes, not 40")
    }

    func testReportPricesTokensAndTime() {
        let usage = UsageLine(
            record: TokenUsageRecord(id: UUID(), at: t0.addingTimeInterval(60), provider: .claude, model: "claude-opus-5-5", cwd: "/w", outputTokens: 1_000_000),
            projectID: project
        )
        let unknown = UsageLine(
            record: TokenUsageRecord(id: UUID(), at: t0.addingTimeInterval(60), provider: .codex, model: "mystery", cwd: "/w", outputTokens: 5),
            projectID: project
        )
        let prompt = HumanSignal(at: t0, kind: .prompt, projectID: project)
        let rate = RateRecord(scope: .global, hourly: Money(120, "USD"), effectiveFrom: .distantPast)
        let report = EconomicsReport.build(
            EconomicsActivity(signals: [prompt], usage: [usage, unknown]),
            range: DateInterval(start: t0, end: t0.addingTimeInterval(3600)),
            rates: [rate]
        )
        XCTAssertEqual(report.usage.cost, 20)
        XCTAssertEqual(report.usage.unpricedTokens, 5)
        XCTAssertEqual(report.models.first?.model, "claude-opus-5-5")
        XCTAssertEqual(report.labor.amount(in: "USD"), 10, "five minutes at 120/h")
        XCTAssertEqual(report.projects.first?.usage.cost, 20)
    }
}

final class EconomicsLedgerTests: XCTestCase {
    private let project = UUID()
    private let other = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func converter() -> CurrencyConverter {
        CurrencyConverter([
            FXRate(day: CurrencyConverter.dayString(t0.addingTimeInterval(-86_400 * 40)), currency: "USD", perEuro: 1, source: .ecb),
            FXRate(day: CurrencyConverter.dayString(t0.addingTimeInterval(-86_400 * 40)), currency: "TRY", perEuro: 40, source: .ecb),
            FXRate(day: CurrencyConverter.dayString(t0), currency: "USD", perEuro: 1, source: .ecb),
            FXRate(day: CurrencyConverter.dayString(t0), currency: "TRY", perEuro: 50, source: .ecb),
        ])
    }

    func testConverterUsesTheRateOfTheDay() {
        let fx = converter()
        XCTAssertEqual(fx.convert(1, from: "USD", to: "TRY", on: t0), 50)
        XCTAssertEqual(fx.convert(1, from: "USD", to: "TRY", on: t0.addingTimeInterval(-86_400 * 20)), 40, "the last rate before the day")
        XCTAssertEqual(fx.convert(1, from: "USD", to: "TRY", on: t0.addingTimeInterval(-86_400 * 400)), 40, "older than every rate: the oldest")
        XCTAssertNil(fx.convert(1, from: "USD", to: "JPY", on: t0))
    }

    func testPreferredSourceWinsOnItsDays() {
        let day = CurrencyConverter.dayString(t0)
        let fx = CurrencyConverter([
            FXRate(day: day, currency: "TRY", perEuro: 50, source: .ecb),
            FXRate(day: day, currency: "TRY", perEuro: 51, source: .tcmb),
        ], preferred: .tcmb)
        XCTAssertEqual(fx.perEuro("TRY", on: t0), 51)
    }

    func testSubscriptionIsSharedByUseAndComparedWithAPIValue() {
        let usage = [
            UsageLine(record: TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5", cwd: "/a", outputTokens: 3_000_000), projectID: project),
            UsageLine(record: TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5", cwd: "/b", outputTokens: 1_000_000), projectID: other),
        ]
        let range = DateInterval(start: t0.addingTimeInterval(-SubscriptionRecord.monthLength / 2), end: t0.addingTimeInterval(SubscriptionRecord.monthLength / 2))
        let plan = SubscriptionRecord(provider: .claude, name: "Max", monthly: Money(200, "USD"), start: t0.addingTimeInterval(-86_400 * 100))
        let ledger = EconomicsLedger.build(
            EconomicsActivity(usage: usage), range: range, rates: [], subscriptions: [plan],
            currency: "TRY", converter: converter(), now: range.end
        )
        // 4M output tokens at $20/M = $80 → 4,000 TRY at 50.
        XCTAssertEqual(ledger.total.apiValue, 4_000)
        XCTAssertEqual(ledger.plans.first?.cost, 10_000, "a month of $200 at 50")
        XCTAssertEqual(ledger.plans.first?.multiple ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(ledger.projects[project]?.subscriptionShare, 7_500, "three quarters of the use")
        XCTAssertEqual(ledger.projects[other]?.subscriptionShare, 2_500)
        XCTAssertFalse(ledger.isIncomplete)
    }

    func testEmployerPlanIsTrackedButNotSpentAndAccountPlanUsesOnlyItsAccount() {
        var work = TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5", cwd: "/a", outputTokens: 3_000_000)
        work.account = "company"
        let usage = [
            UsageLine(record: work, projectID: project),
            UsageLine(record: TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5", cwd: "/b", outputTokens: 1_000_000), projectID: other),
        ]
        let range = DateInterval(start: t0.addingTimeInterval(-SubscriptionRecord.monthLength / 2), end: t0.addingTimeInterval(SubscriptionRecord.monthLength / 2))
        let companyAccount = UUID()
        let mine = SubscriptionRecord(provider: .claude, name: "Mine", monthly: Money(200, "USD"), start: t0.addingTimeInterval(-86_400 * 100))
        let company = SubscriptionRecord(provider: .claude, name: "Company", monthly: Money(200, "USD"),
                                          start: t0.addingTimeInterval(-86_400 * 100), accountID: companyAccount, paidBy: .employer)
        var personal = mine
        personal.accountID = UUID()
        let ledger = EconomicsLedger.build(
            EconomicsActivity(usage: usage), range: range, rates: [], subscriptions: [personal, company],
            currency: "TRY", converter: converter(), now: range.end,
            accountKeys: [companyAccount: "company", personal.accountID!: ""]
        )
        // The company plan is compared with its own account's work only...
        XCTAssertEqual(ledger.plans.first { $0.subscription.name == "Company" }?.apiValue, 3_000)
        // ...and costs the user nothing; the personal plan falls on the default account's project alone.
        XCTAssertEqual(ledger.total.subscriptionShare, 10_000)
        XCTAssertEqual(ledger.projects[other]?.subscriptionShare, 10_000)
        XCTAssertNil(ledger.projects[project]?.subscriptionShare.nonZero)
    }

    func testUnusedPlanStaysVisible() {
        let range = DateInterval(start: t0, end: t0.addingTimeInterval(SubscriptionRecord.monthLength))
        let plan = SubscriptionRecord(provider: .codex, name: "Pro", monthly: Money(100, "USD"), start: t0.addingTimeInterval(-86_400))
        let ledger = EconomicsLedger.build(
            EconomicsActivity(), range: range, rates: [], subscriptions: [plan],
            currency: "USD", converter: converter(), now: range.end
        )
        XCTAssertEqual(ledger.unusedSubscriptions, 100)
        XCTAssertTrue(ledger.projects.isEmpty)
    }

    func testMissingRatesAreFlaggedNotZeroedSilently() {
        let usage = [UsageLine(record: TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5", cwd: "/a", outputTokens: 1_000_000), projectID: project)]
        let ledger = EconomicsLedger.build(
            EconomicsActivity(usage: usage), range: DateInterval(start: t0, duration: 60), rates: [], subscriptions: [],
            currency: "JPY", converter: converter()
        )
        XCTAssertTrue(ledger.isIncomplete)
    }

    func testDaysSplitAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = calendar.startOfDay(for: t0)
        let span = ActivitySpan(actor: .agent, projectID: project, provider: .claude, state: "running",
                                start: midnight.addingTimeInterval(-1_800), end: midnight.addingTimeInterval(3_600))
        let days = EconomicsLedger.days(
            EconomicsActivity(spans: [span]),
            range: DateInterval(start: midnight.addingTimeInterval(-86_400), end: midnight.addingTimeInterval(86_400)),
            projects: [project], currency: "USD", converter: converter(), calendar: calendar
        )
        XCTAssertEqual(days.map(\.agents), [1_800, 3_600])
    }

    func testInflationCompounds() {
        let year = 365.25 * 86_400
        XCTAssertEqual(InflationMath.factor(annualPercent: 50, from: t0, to: t0.addingTimeInterval(2 * year)), 2.25, accuracy: 0.0001)
    }
}

final class ReferenceDataParserTests: XCTestCase {
    func testECBCSV() {
        let csv = """
        KEY,FREQ,CURRENCY,CURRENCY_DENOM,EXR_TYPE,EXR_SUFFIX,TIME_PERIOD,OBS_VALUE,OBS_STATUS
        EXR.D.TRY.EUR.SP00.A,D,TRY,EUR,SP00,A,2026-12-07,55.3554,A
        EXR.D.USD.EUR.SP00.A,D,USD,EUR,SP00,A,2026-12-07,1.0865,A
        """
        let rates = ReferenceDataParser.ecbCSV(csv)
        XCTAssertEqual(rates.count, 2)
        XCTAssertEqual(rates.first { $0.currency == "USD" }?.perEuro, Decimal(string: "1.0865"))
    }

    func testTCMBXMLBecomesUnitsPerEuro() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Tarih_Date Tarih="07.12.2026" Date="12/07/2026" Bulten_No="2026/230">
        <Currency CrossOrder="0" Kod="USD" CurrencyCode="USD"><Unit>1</Unit><ForexBuying>50.0</ForexBuying></Currency>
        <Currency CrossOrder="9" Kod="EUR" CurrencyCode="EUR"><Unit>1</Unit><ForexBuying>55.0</ForexBuying></Currency>
        <Currency CrossOrder="5" Kod="JPY" CurrencyCode="JPY"><Unit>100</Unit><ForexBuying>30.0</ForexBuying></Currency>
        </Tarih_Date>
        """
        let rates = ReferenceDataParser.tcmbXML(Data(xml.utf8))
        XCTAssertEqual(rates.first { $0.currency == "TRY" }?.perEuro, 55)
        XCTAssertEqual(rates.first { $0.currency == "USD" }?.perEuro, Decimal(string: "1.1"))
        XCTAssertEqual(rates.first { $0.currency == "TRY" }?.day, "2026-12-07")
        let fx = CurrencyConverter(rates)
        let yen = fx.convert(100, from: "JPY", to: "TRY", on: ISO8601DateFormatter().date(from: "2026-12-07T12:00:00Z")!)
        XCTAssertEqual(NSDecimalNumber(decimal: yen ?? 0).doubleValue, 30, accuracy: 0.000001, "lira per 100 yen, as published")
    }

    func testWorldBankJSON() {
        let json = #"[{"page":1},[{"date":"2025","value":34.88},{"date":"2024","value":58.5},{"date":"2026","value":null}]]"#
        let rates = ReferenceDataParser.worldBankJSON(Data(json.utf8), country: "TR")
        XCTAssertEqual(rates.map(\.year), [2024, 2025])
    }

    func testSubscriptionCostIsProrated() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = SubscriptionRecord(provider: .claude, name: "Max", monthly: Money(200, "USD"), start: start, end: start.addingTimeInterval(SubscriptionRecord.monthLength / 2))
        let cost = plan.cost(in: DateInterval(start: start.addingTimeInterval(-86_400 * 10), duration: 86_400 * 60))
        XCTAssertEqual(NSDecimalNumber(decimal: cost.amount).doubleValue, 100, accuracy: 0.0001)
    }
}

final class EconomicsGroupsTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private var usage: [UsageLine] {
        [a, b, c].enumerated().map { index, id in
            UsageLine(record: TokenUsageRecord(id: UUID(), at: t0, provider: .claude, model: "claude-opus-5-5",
                                               cwd: "/\(index)", outputTokens: 1_000_000 * (index + 1)), projectID: id)
        }
    }

    func testExpensesCountInTheirProjectAndSharedOnesOnlyInTheWhole() {
        let range = DateInterval(start: t0.addingTimeInterval(-86_400), end: t0.addingTimeInterval(86_400))
        let expenses = [
            ExpenseRecord(projectID: a, title: "Domain", category: "other", provenance: .manual, amount: Money(12, "USD"), date: t0),
            ExpenseRecord(projectID: nil, title: "Font", category: "other", provenance: .manual, amount: Money(30, "USD"), date: t0),
            ExpenseRecord(projectID: a, title: "Old", category: "other", provenance: .manual, amount: Money(99, "USD"), date: t0.addingTimeInterval(-86_400 * 10)),
        ]
        let ledger = EconomicsLedger.build(EconomicsActivity(), range: range, rates: [], subscriptions: [], expenses: expenses,
                                           currency: "USD", converter: CurrencyConverter([]))
        XCTAssertEqual(ledger.projects[a]?.expenses, 12, "only the one in range")
        XCTAssertEqual(ledger.projects[a]?.totalCost, 12)
        XCTAssertEqual(ledger.sharedExpenses, 30)
        XCTAssertEqual(ledger.total.expenses, 42)
    }

    func testAGroupIsTheSumOfItsProjects() {
        let ledger = EconomicsLedger.build(EconomicsActivity(usage: usage), range: DateInterval(start: t0, duration: 60),
                                           rates: [], subscriptions: [], currency: "USD", converter: CurrencyConverter([]))
        // $20 per million output tokens: a 20, b 40, c 60.
        XCTAssertEqual(ledger.scope(for: [a, c]).apiValue, 80)
        XCTAssertEqual(ledger.scope(for: nil).apiValue, 120)
        XCTAssertEqual(ledger.scope(for: []).apiValue, 0)
    }

    func testTimeForASetOfProjects() {
        let spans = [a, b].map {
            ActivitySpan(actor: .agent, projectID: $0, provider: .claude, state: "running", start: t0, end: t0.addingTimeInterval(600))
        }
        let both = ActivityCalculator.summary(spans: spans, signals: [], range: DateInterval(start: t0, duration: 3_600), projects: [a, b])
        let one = ActivityCalculator.summary(spans: spans, signals: [], range: DateInterval(start: t0, duration: 3_600), projects: [a])
        XCTAssertEqual(both.agentActiveWall, 600, "overlapping work counts once")
        XCTAssertEqual(both.agentActiveSum, 1_200)
        XCTAssertEqual(one.agentActiveSum, 600)
    }

    func testUserPriceWinsAndPricesAnUnknownModel() {
        defer { ModelPricing.overrides = [:] }
        let record = TokenUsageRecord(id: UUID(), at: t0, provider: .codex, model: "gpt-unknown-1", cwd: "/", outputTokens: 1_000_000)
        XCTAssertNil(ModelPricing.cost(record))
        ModelPricing.overrides = ["gpt-unknown-1": ModelPrice(input: 1, output: 3)]
        XCTAssertEqual(ModelPricing.cost(record), 3)
        XCTAssertEqual(ModelPricing.entry(for: "GPT-Unknown-1")?.basis, .custom)
        XCTAssertNil(ModelPricing.tableEntry(for: "gpt-unknown-1"))
    }
}

final class EconomicsProjectGroupTests: XCTestCase {
    func testAGroupCarriesItsOwnExpensesBesideItsProjects() {
        let group = UUID()
        let a = UUID()
        let b = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let expenses = [
            ExpenseRecord(projectID: group, title: "Shared server", category: "other", provenance: .manual, amount: Money(50, "USD"), date: t0),
            ExpenseRecord(projectID: a, title: "Domain", category: "other", provenance: .manual, amount: Money(10, "USD"), date: t0),
            ExpenseRecord(projectID: b, title: "Font", category: "other", provenance: .manual, amount: Money(5, "USD"), date: t0),
        ]
        let ledger = EconomicsLedger.build(EconomicsActivity(), range: DateInterval(start: t0, duration: 60), rates: [],
                                           subscriptions: [], expenses: expenses, currency: "USD", converter: CurrencyConverter([]))
        XCTAssertEqual(ledger.scope(for: [a, b, group]).expenses, 65, "the group's own and its projects'")
        XCTAssertEqual(ledger.scope(for: [a]).expenses, 10, "a project alone does not carry the group's")
    }

    func testSelectionsSurviveStorage() {
        let id = UUID()
        for selection: EconomicsModel.Selection in [.overview, .settings, .group(personal: true), .group(personal: false), .project(id), .collection(id), .folder(id)] {
            XCTAssertEqual(EconomicsModel.Selection(storageValue: selection.storageValue), selection)
        }
    }
}

private extension Decimal {
    var nonZero: Decimal? { self == 0 ? nil : self }
}
