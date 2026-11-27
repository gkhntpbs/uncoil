import XCTest
@testable import Uncoil

final class LaunchConfigTests: XCTestCase {
    func testRuntimeMismatchFixtureRequiresUITesting() {
        XCTAssertTrue(LaunchConfig(arguments: [
            "Uncoil",
            "-ui-testing",
            "-runtime-mismatch-fixture",
        ]).runtimeMismatchFixture)
        XCTAssertFalse(LaunchConfig(arguments: [
            "Uncoil",
            "-runtime-mismatch-fixture",
        ]).runtimeMismatchFixture)
    }

    /// A Codex session runs the Codex CLI. The app-server protocol client is
    /// still there — structured approvals and turn state are built on it — but
    /// nothing reaches for it unless it is asked for by name.
    func testCodexAppServerAndApprovalFixturesRequireExplicitOptIn() {
        let regular = LaunchConfig(arguments: ["Uncoil"])
        XCTAssertFalse(regular.codexAppServerEnabled)
        XCTAssertFalse(regular.codexApprovalFixture)

        let uiDefault = LaunchConfig(arguments: ["Uncoil", "-ui-testing"])
        XCTAssertFalse(uiDefault.codexAppServerEnabled)
        XCTAssertFalse(uiDefault.codexApprovalFixture)

        let optIn = LaunchConfig(arguments: ["Uncoil", "-codex-app-server"])
        XCTAssertTrue(optIn.codexAppServerEnabled)

        let uiOptIn = LaunchConfig(arguments: [
            "Uncoil",
            "-ui-testing",
            "-codex-app-server",
            "-codex-approval-fixture",
        ])
        XCTAssertTrue(uiOptIn.codexAppServerEnabled)
        XCTAssertTrue(uiOptIn.codexApprovalFixture)
    }

    /// Claude sessions run the TUI unless the structured interface is asked
    /// for by name, and asking for it does not change Codex.
    func testStructuredClaudeRequiresExplicitOptIn() {
        XCTAssertFalse(LaunchConfig(arguments: ["Uncoil"]).claudeStructuredEnabled)
        XCTAssertFalse(LaunchConfig(arguments: ["Uncoil", "-codex-app-server"]).claudeStructuredEnabled)
        let optIn = LaunchConfig(arguments: ["Uncoil", "-claude-structured"])
        XCTAssertTrue(optIn.claudeStructuredEnabled)
        XCTAssertFalse(optIn.codexAppServerEnabled)
    }

    /// One launch shows every rule: a permission request, a session waiting
    /// for a reply, an unread finished turn and a background wait.
    @MainActor
    func testAttentionFixtureSeedsEveryRule() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilAttentionFixture-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            AttentionStore.shared.resolveAll()
        }
        let folder = root.appendingPathComponent("demo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let projects = ProjectStore(directory: root)
        let project = try XCTUnwrap(projects.addProject(at: folder))
        projects.createSession(projectID: project.id, provider: .claude, accountID: nil, title: "claude: demo task")
        let sessions = SessionStore()
        sessions.attentionSettings = { .default }
        sessions.appIsActive = { false }

        let config = LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-attention-fixture"])
        config.seedAttentionFixture(projectStore: projects, sessionStore: sessions)
        config.seedAttentionFixture(projectStore: projects, sessionStore: sessions)

        let triggers = Set(projects.sessions(for: project.id).compactMap {
            sessions.attentionAppearance(for: $0.id).trigger
        })
        XCTAssertEqual(triggers, [.permission, .input, .turnDone, .backgroundWait])
        XCTAssertEqual(projects.sessions(for: project.id).count, 4, "seeding twice adds nothing")
    }

    func testAttentionFixtureRequiresUITesting() {
        XCTAssertFalse(
            LaunchConfig(arguments: ["Uncoil", "-attention-fixture"]).attentionFixture
        )
        XCTAssertTrue(
            LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-attention-fixture"])
                .attentionFixture
        )
    }

    /// Its own boolean: `-usage-fixture` stays value-less and is not switched
    /// on by the longer flag, and neither works outside a UI-testing launch.
    func testTrustUsageFixtureFlag() {
        XCTAssertFalse(LaunchConfig(arguments: ["Uncoil", "-usage-fixture-trust"]).usageFixtureTrust)
        let trust = LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-route", "session", "-usage-fixture-trust"])
        XCTAssertTrue(trust.usageFixtureTrust)
        XCTAssertFalse(trust.usageFixture)
        XCTAssertEqual(trust.route, "session")
        let plain = LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-usage-fixture"])
        XCTAssertTrue(plain.usageFixture)
        XCTAssertFalse(plain.usageFixtureTrust)

        let snapshot = UsageFixture.trustRequired(now: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(snapshot.unavailable, .workspaceTrustRequired)
        XCTAssertEqual(snapshot.provider, .claude)
    }
}
