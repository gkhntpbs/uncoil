import XCTest
@testable import Uncoil

/// 4.7 — resume through `--conversation <id>`, checked against the brain folder.
final class AntigravityResumeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-brain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("brain"), withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func decide(_ id: String?, provider: AgentProvider = .antigravity) -> AgentResumeDecision {
        AgentResume.decide(provider: provider, providerSessionID: id) {
            AntigravitySessionStore.state(conversationID: $0, root: self.root)
        }
    }

    func testResumesWhenTheBrainFolderExists() throws {
        try FileManager.default.createDirectory(
            at: AntigravitySessionStore.conversationURL(root: root, conversationID: "conv-1"),
            withIntermediateDirectories: true
        )
        XCTAssertEqual(decide("conv-1"), .resume("conv-1"))
    }

    func testStartsFreshAndSaysWhyWhenItIsGone() {
        XCTAssertEqual(decide("conv-missing"), .fresh(.gone))
        XCTAssertEqual(decide(nil), .fresh(nil))
    }

    /// A Gemini conversation id carried over is never handed to Antigravity:
    /// no brain folder answers to it, and the migration clears it anyway.
    func testNeverResumesAGeminiIDInAntigravity() {
        XCTAssertEqual(decide("gemini-session-1234"), .fresh(.gone))
        XCTAssertEqual(decide("../escape"), .fresh(.gone))
        XCTAssertEqual(decide("gemini-session-1234", provider: .gemini), .fresh(nil), "Gemini does not resume at all")
    }

    func testTheLaunchCommandNamesTheConversationNeverContinue() throws {
        let record = SessionRecord(projectID: UUID(), provider: .antigravity, accountID: nil, title: "t")
        let resumed = try XCTUnwrap(TerminalRegistry.launchCommand(
            for: record, binaryPath: "/Users/x/.local/bin/agy", resume: .resume("conv-1"), extraArguments: nil
        ))
        XCTAssertEqual(resumed, "\"/Users/x/.local/bin/agy\" --conversation 'conv-1'")
        XCTAssertFalse(resumed.contains("--continue"))
        let fresh = try XCTUnwrap(TerminalRegistry.launchCommand(for: record, resume: .fresh(nil), extraArguments: nil))
        XCTAssertEqual(fresh, "agy")
    }
}

/// 4.9 — usage is best effort, and honest when it has nothing.
final class AntigravityUsageTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".gemini/antigravity-cli"), withIntermediateDirectories: true
        )
        addTeardownBlock { [home] in try? FileManager.default.removeItem(at: home!) }
    }

    private func run() async -> UsageFetchOutcome {
        let provider = AntigravityUsageProvider(homeDirectory: home, environment: [:])
        return await UsageFetchPipeline.run(
            provider: .antigravity,
            accountID: nil,
            strategies: provider.strategies(for: UsageAccountContext(accountID: nil, label: nil, configDirectory: nil))
        )
    }

    /// Until a real `/usage` screen is recorded there is no parser, and the
    /// answer is "not supported" — never a figure, never 0 %.
    func testWithoutARecordedLayoutTheAnswerIsUnsupportedNotZero() async throws {
        XCTAssertTrue(AntigravityUsagePanelParser.recordedLayouts.isEmpty)
        let outcome = await run()
        let snapshot = try XCTUnwrap(outcome.snapshot)
        XCTAssertEqual(snapshot.unavailable, .providerUnsupported)
        XCTAssertTrue(snapshot.allWindows.isEmpty, "no window is invented")
        XCTAssertNil(UsageDisplay.headlineRemaining(snapshot))
        XCTAssertEqual(snapshot.source, .antigravityCLIPanel)
    }

    func testAnUnknownScreenIsUnavailableNotZero() {
        XCTAssertNil(AntigravityUsagePanelParser.snapshot(
            fromScreen: "Usage\n  Daily  ████░░  40% used\n", accountID: nil, now: .now
        ))
    }

    func testAPIKeyModeIsReportedAsUnsupportedAuthentication() async throws {
        try Data(#"{"modelProvider": "gemini"}"#.utf8).write(
            to: home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        )
        let outcome = await run()
        XCTAssertEqual(outcome.snapshot?.unavailable, .authenticationTypeUnsupported)
    }

    func testTheProbeTypesOnlyReadOnlyCommands() {
        final class Scripted: ProbeTerminal {
            var output = ""
            var typed: [String] = []
            func read(until isDone: (String) -> Bool, deadline: Date) -> Bool {
                output += "> "
                return isDone(output)
            }
            func write(_ text: String) { typed.append(text) }
        }
        let terminal = Scripted()
        _ = AntigravityUsageProbe.converse(on: terminal, timeout: 0.01, quietPeriod: 0.001)
        XCTAssertEqual(terminal.typed, ["/usage\r", "/credits\r", "/exit\r"])
    }

    func testTheSourceIsBestEffortAndSaysSo() {
        XCTAssertTrue(UsageSource.antigravityCLIPanel.isBestEffort)
        XCTAssertFalse(UsageSource.claudeOAuthAPI.isBestEffort)
        XCTAssertEqual(UsageDisplay.sourceLabel(.antigravityCLIPanel), "best effort — read from the CLI's screen")
    }

    func testAnUnknownSourceFromANewerBuildDecodesAsTheCache() throws {
        let source = try JSONDecoder().decode([UsageSource].self, from: Data(#"["somethingNew"]"#.utf8))
        XCTAssertEqual(source, [.cache])
    }

    func testTheGeminiExplanationPointsAtTheSuccessor() {
        let text = UsageDisplay.explanation(.accountTierUnsupported, provider: .gemini)
        XCTAssertTrue(text.contains("Antigravity CLI"))
        XCTAssertTrue(text.contains("unaffected"))
    }
}

/// A best-effort figure is advisory: it never ranks a handoff destination as
/// having room.
@MainActor
final class BestEffortHandoffTests: XCTestCase {
    func testABestEffortSourceNeverClaimsRoomForAHandoff() {
        let from = UsageKey(provider: .claude, accountID: nil)
        let agy = UsageKey(provider: .antigravity, accountID: nil)
        let codex = UsageKey(provider: .codex, accountID: nil)
        var bestEffort = UsageSnapshot(
            provider: .antigravity,
            primaryWindow: UsageWindow(id: "d", title: "Daily", usedPercent: 1),
            source: .antigravityCLIPanel, updatedAt: .now
        )
        bestEffort.stale = false
        let measured = UsageSnapshot(
            provider: .codex,
            primaryWindow: UsageWindow(id: "p", title: "5h", usedPercent: 60),
            source: .codexOAuthAPI, updatedAt: .now
        )
        var agyEntry = UsageEntry()
        agyEntry.snapshot = bestEffort
        var codexEntry = UsageEntry()
        codexEntry.snapshot = measured
        let destinations = HandoffService.destinations(
            from: from,
            accounts: [],
            installedProviders: [.antigravity, .codex],
            usage: [agy: agyEntry, codex: codexEntry],
            threshold: 15
        )
        XCTAssertNil(destinations.first { $0.provider == .antigravity }?.remainingPercent)
        XCTAssertEqual(destinations.first?.provider, .codex, "the measured account ranks first")
    }
}
