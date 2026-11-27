import XCTest
@testable import Uncoil

private func attempt(_ source: UsageSource, ok: Bool = false, skipped: Bool = false, _ kind: UsageFetchError.Kind? = nil) -> UsageAttempt {
    UsageAttempt(
        source: source, skipped: skipped, succeeded: ok,
        error: kind.map { UsageFetchError($0) }, duration: 0
    )
}

final class UsageProbeHealthTests: XCTestCase {
    private let claude = UsageKey(provider: .claude, accountID: nil)

    private func entry(_ attempts: [UsageAttempt], unavailable: UsageUnavailability? = nil) -> UsageEntry {
        var entry = UsageEntry()
        entry.attempts = attempts
        if let unavailable {
            entry.snapshot = .unavailable(provider: .claude, reason: unavailable, source: .cache, updatedAt: .init())
        }
        return entry
    }

    func testTheCLIAnsweringIsOK() {
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([attempt(.claudeCLIProbe, ok: true)]), key: claude), .ok)
    }

    func testTheTrustQuestionIsNamedForItsAccount() {
        let health = UsageProbeHealth.evaluate(entry([
            attempt(.claudeCLIProbe, .workspaceTrustRequired),
            attempt(.claudeOAuthAPI, .credentialsMissing),
        ]), key: claude)
        XCTAssertEqual(health, .trustRequired(claude))
        XCTAssertTrue(health.needsTrustFix)
        XCTAssertEqual(health.code, "trustRequired")
    }

    /// The seeded fixture has a reason and no attempts.
    func testTheTrustReasonAloneIsEnough() {
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([], unavailable: .workspaceTrustRequired), key: claude), .trustRequired(claude))
    }

    func testASkippedCLIIsMissing() {
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([
            attempt(.claudeCLIProbe, skipped: true, .notApplicable),
            attempt(.claudeOAuthAPI, ok: true),
        ]), key: claude), .cliMissing)
    }

    func testOnlyTheKeychainRouteAnswering() {
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([
            attempt(.claudeCLIProbe, .malformedResponse),
            attempt(.claudeOAuthAPI, ok: true),
        ]), key: claude), .keychainOnly)
    }

    func testNoLoginIsNotSignedIn() {
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([
            attempt(.claudeCLIProbe, .malformedResponse),
            attempt(.claudeOAuthAPI, .credentialsMissing),
        ], unavailable: .noCredentials), key: claude), .notSignedIn)
    }

    func testNeverReadIsUnknown() {
        XCTAssertEqual(UsageProbeHealth.evaluate(UsageEntry(), key: claude), .unknown)
    }

    func testOtherProvidersAreOKWhenAnyRouteAnswers() {
        let codex = UsageKey(provider: .codex, accountID: nil)
        XCTAssertEqual(UsageProbeHealth.evaluate(entry([
            attempt(.codexOAuthAPI, .timedOut), attempt(.codexAppServerRPC, ok: true),
        ]), key: codex), .ok)
    }

    func testTheFixGoesStraightToTheTerminalOnlyWhileStillBlocked() {
        XCTAssertEqual(UsageTrustRepair.nextStep(after: .trustRequired(claude)), .openTerminal)
        XCTAssertEqual(UsageTrustRepair.nextStep(after: .ok), .resolved)
        XCTAssertEqual(UsageTrustRepair.nextStep(after: .keychainOnly), .resolved)
    }

    func testTheCopiedCommandRunsClaudeInTheProbeFolderUnderTheAccount() {
        let command = UsageTrustRepair.command(
            probeDirectory: URL(fileURLWithPath: "/Users/someone/Library/Application Support/Uncoil/usage-probe"),
            configDirectory: URL(fileURLWithPath: "/Users/someone/profiles/it's work")
        )
        XCTAssertEqual(
            command,
            "cd '/Users/someone/Library/Application Support/Uncoil/usage-probe' && CLAUDE_CONFIG_DIR='/Users/someone/profiles/it'\\''s work' claude"
        )
        XCTAssertEqual(
            UsageTrustRepair.command(probeDirectory: URL(fileURLWithPath: "/p"), configDirectory: nil),
            "cd '/p' && claude"
        )
    }
}

/// The read-only hint from Claude's own config file.
final class ClaudeConfigPeekTests: XCTestCase {
    private let probe = URL(fileURLWithPath: "/Users/someone/Library/Application Support/Uncoil/usage-probe")

    func testAnAcceptedRecordIsRead() {
        let json = #"{"projects":{"/Users/someone/Library/Application Support/Uncoil/usage-probe":{"hasTrustDialogAccepted":true,"allowedTools":[]}}}"#
        XCTAssertEqual(ClaudeConfigPeek.trustAccepted(inConfig: Data(json.utf8), probeDirectory: probe), true)
    }

    func testAProjectWithoutTheFlagIsNotAccepted() {
        let json = #"{"projects":{"/Users/someone/Library/Application Support/Uncoil/usage-probe":{"allowedTools":[]}}}"#
        XCTAssertEqual(ClaudeConfigPeek.trustAccepted(inConfig: Data(json.utf8), probeDirectory: probe), false)
    }

    func testNoRecordIsNil() {
        XCTAssertNil(ClaudeConfigPeek.trustAccepted(inConfig: Data(#"{"projects":{"/elsewhere":{}}}"#.utf8), probeDirectory: probe))
        XCTAssertNil(ClaudeConfigPeek.trustAccepted(inConfig: Data("not json".utf8), probeDirectory: probe))
        XCTAssertNil(ClaudeConfigPeek.trustAccepted(inConfig: Data("{}".utf8), probeDirectory: probe))
    }

    /// Per account: an isolated profile's record lives in its own config
    /// directory, the default account's in the home folder.
    func testTheConfigFileIsPerAccount() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(ClaudeConfigPeek.configFile(configDirectory: nil, home: home).path, "/Users/someone/.claude.json")
        XCTAssertEqual(
            ClaudeConfigPeek.configFile(configDirectory: URL(fileURLWithPath: "/profiles/work"), home: home).path,
            "/profiles/work/.claude.json"
        )
    }

    /// Reads from disk without changing the file.
    func testReadingLeavesTheFileUntouched() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("uncoil-peek-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(".claude.json")
        let json = Data(#"{"projects":{"/Users/someone/Library/Application Support/Uncoil/usage-probe":{"hasTrustDialogAccepted":true}}}"#.utf8)
        try json.write(to: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date

        XCTAssertEqual(ClaudeConfigPeek.trustAccepted(configDirectory: directory, home: directory, probeDirectory: probe), true)
        XCTAssertEqual(try Data(contentsOf: file), json)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, before)
    }
}

/// The "Usage reading: …" line under a Claude login in onboarding.
final class OnboardingAccountsUsageRowTests: XCTestCase {
    private let key = UsageKey(provider: .claude, accountID: nil)

    func testAWorkingReadingIsReady() {
        let row = OnboardingAccountsUsageRow(health: .ok, isRefreshing: false)
        XCTAssertEqual(row.text, "Usage reading: Ready")
        XCTAssertFalse(row.showsFix)
        XCTAssertTrue(row.isReady)
    }

    func testTheTrustQuestionOffersFix() {
        let row = OnboardingAccountsUsageRow(health: .trustRequired(key), isRefreshing: false)
        XCTAssertEqual(row.text, "Usage reading: Needs one-time approval")
        XCTAssertTrue(row.showsFix)
        XCTAssertFalse(row.isReady)
        // A reading in flight does not hide the Fix it is about to need.
        XCTAssertTrue(OnboardingAccountsUsageRow(health: .trustRequired(key), isRefreshing: true).showsFix)
    }

    func testABackgroundProbeSaysSo() {
        XCTAssertEqual(OnboardingAccountsUsageRow(health: .unknown, isRefreshing: true).text, "Usage reading: Checking…")
        XCTAssertEqual(OnboardingAccountsUsageRow(health: .unknown, isRefreshing: false).text, "Usage reading: Not checked yet")
    }
}
