import XCTest
@testable import Uncoil

/// 4.11 — the plan is exactly the list of what would change.
final class ProviderMigrationPlanTests: XCTestCase {
    private func input(
        sessions: [SessionRecord] = [],
        running: Set<UUID> = [],
        keepByDefault: Bool = false
    ) -> ProviderMigrationPlan.Input {
        ProviderMigrationPlan.Input(
            migrationID: ProviderMigrationID.geminiToAntigravity,
            from: .gemini,
            to: .antigravity,
            defaultProvider: .gemini,
            providerBehaviors: ["gemini": ProviderBehavior(shiftEnterNewline: true)],
            extraArguments: ["gemini": "--yolo --sandbox", "claude": "--verbose"],
            presets: [
                SessionPreset(id: "g", name: "Gemini Helper", provider: .gemini),
                SessionPreset(id: "c", name: "Claude Worker", provider: .claude),
            ],
            launcherOrder: [.claude, .gemini, .terminal],
            uncoilAutoAllowedAgents: ["claude", "gemini"],
            sessions: sessions,
            runningSessionIDs: running,
            keepSessionsByDefault: keepByDefault,
            successorHooksInstalled: false,
            legacyMCPServers: ProviderMigrationPlan.legacyGeminiMCPServers(fromSettings: """
            {"mcpServers": {
              "local": {"command": "my-mcp", "args": ["--x"]},
              "streamy": {"httpUrl": "https://a.example/mcp"},
              "events": {"url": "https://b.example/sse"},
              "imported": {"command": "already-there"}
            }}
            """),
            successorMCPServerNames: ["imported"],
            projectsWithLegacySkills: []
        )
    }

    private func session(_ provider: AgentProvider, _ title: String) -> SessionRecord {
        SessionRecord(projectID: UUID(), provider: provider, accountID: nil, title: title)
    }

    func testThePlanListsExactlyTheExpectedItems() {
        let idle = session(.gemini, "gemini: idle work")
        let live = session(.gemini, "gemini: live work")
        let claude = session(.claude, "claude: untouched")
        let plan = ProviderMigrationPlan.make(input(sessions: [idle, live, claude], running: [live.id]))
        XCTAssertEqual(plan.items.map(\.id), [
            "hooks",
            "mcp-refused.events",
            "mcp.local",
            "mcp.streamy",
            "defaultProvider",
            "providerBehavior",
            "extraArguments",
            "preset.g",
            "launcher",
            "uncoilAuto",
            "session.\(idle.id.uuidString)",
            "session.\(live.id.uuidString)",
        ])
        XCTAssertFalse(plan.items.contains { $0.id == "mcp.imported" }, "diffed against the destination")
        XCTAssertFalse(plan.items.contains { $0.id == "preset.c" })
        XCTAssertFalse(plan.items.contains { $0.id == "session.\(claude.id.uuidString)" })
    }

    func testExtraArgumentsAreFlaggedNotCopied() throws {
        let plan = ProviderMigrationPlan.make(input())
        let item = try XCTUnwrap(plan.items.first { $0.id == "extraArguments" })
        XCTAssertFalse(item.isChange)
        XCTAssertEqual(item, .extraArguments("--yolo --sandbox"))
        XCTAssertTrue(item.summary(in: plan).contains("re-enter"))
    }

    func testRunningSessionsAreDeferredAndAPIKeyUsersKeepByDefault() {
        let idle = session(.gemini, "gemini: a")
        let live = session(.gemini, "gemini: b")
        let plan = ProviderMigrationPlan.make(input(sessions: [idle, live], running: [live.id]))
        XCTAssertTrue(plan.changes.contains(.convertSession(id: idle.id, title: "a")))
        XCTAssertTrue(plan.reportOnly.contains(.deferSession(id: live.id, title: "b")))
        let keep = ProviderMigrationPlan.make(input(sessions: [idle], keepByDefault: true))
        XCTAssertTrue(keep.reportOnly.contains(.keepSession(id: idle.id, title: "a")))
        var chosen = input(sessions: [idle], keepByDefault: true)
        chosen.sessionChoices = [idle.id: .convert]
        XCTAssertTrue(ProviderMigrationPlan.make(chosen).changes.contains(.convertSession(id: idle.id, title: "a")))
    }

    func testSSEIsRefusedWithAReason() throws {
        let plan = ProviderMigrationPlan.make(input())
        guard case .refuseMCPServer(let name, let reason) = try XCTUnwrap(
            plan.items.first { $0.id == "mcp-refused.events" }
        ) else { return XCTFail("SSE must be refused") }
        XCTAssertEqual(name, "events")
        XCTAssertTrue(reason.contains("SSE"))
    }

    func testWorkspaceSkillsAreReportedNeverBundledIntoMigrate() {
        var withSkills = input()
        withSkills.projectsWithLegacySkills = [(id: UUID(), path: "/tmp/p")]
        let plan = ProviderMigrationPlan.make(withSkills)
        let item = plan.items.first { $0.id.hasPrefix("skills.") }
        XCTAssertNotNil(item)
        XCTAssertFalse(item?.isChange ?? true)
    }

    func testSummariesNameTheProvidersFromThePlan() {
        let plan = ProviderMigrationPlan.make(input())
        let text = plan.items.map { $0.summary(in: plan) }.joined(separator: "\n")
        XCTAssertTrue(text.contains("Make Antigravity the default agent"))
        XCTAssertTrue(text.contains("Replace Gemini with Antigravity in the launcher"))
    }
}

/// Apply, undo, failure and re-run, against real stores in a temporary folder.
@MainActor
final class ProviderMigrationServiceTests: XCTestCase {
    private var root: URL!
    private var data: URL!
    private var home: URL!
    private var settings: SettingsStore!
    private var projects: ProjectStore!
    private var hooksInstalled = 0
    private var hooksRemoved = 0
    private var geminiSession: SessionRecord!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-migration-\(UUID().uuidString)", isDirectory: true)
        data = root.appendingPathComponent("data", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers": {"local": {"command": "my-mcp"}, "events": {"url": "https://x/sse"}}}"#.utf8)
            .write(to: home.appendingPathComponent(".gemini/settings.json"))

        settings = SettingsStore(directory: data)
        settings.defaultProvider = .gemini
        settings.providerBehaviors = ["gemini": ProviderBehavior(shiftEnterNewline: true)]
        settings.extraArguments = ["gemini": "--flag"]
        settings.configuredPresets = [SessionPreset(id: "g", name: "G", provider: .gemini)]
        settings.restoreLauncherOrder([.claude, .gemini])
        settings.updateUncoilAuto { $0.allowedAgents = ["claude", "gemini"] }
        settings.save()

        projects = ProjectStore(directory: data)
        projects.addProject(at: root)
        geminiSession = projects.createSession(
            projectID: projects.projects[0].id, provider: .gemini, accountID: nil, title: "gemini: work"
        )
        projects.updateSession(geminiSession.id) { $0.providerSessionID = "gemini-123" }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func service(failAfter: Int? = nil) -> ProviderMigrationService {
        var service = ProviderMigrationService(settings: settings, projects: projects, dataDirectory: data, home: home)
        service.installHooks = { [weak self] in self?.hooksInstalled += 1 }
        service.uninstallHooks = { [weak self] in self?.hooksRemoved += 1 }
        service.failAfterStoreChanges = failAfter
        return service
    }

    private func plan(_ service: ProviderMigrationService) -> ProviderMigrationPlan {
        service.plan(
            migrationID: ProviderMigrationID.geminiToAntigravity, from: .gemini, to: .antigravity,
            runningSessionIDs: []
        )
    }

    private func files() throws -> [String: Data] {
        var result: [String: Data] = [:]
        for name in ["settings.json", "sessions.json"] {
            result[name] = try Data(contentsOf: data.appendingPathComponent(name))
        }
        return result
    }

    private var mcpConfig: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }

    func testApplyThenUndoReturnsEveryStoreToItsEarlierState() throws {
        let before = try files()
        let service = service()
        let entry = try service.apply(plan(service))

        XCTAssertEqual(settings.defaultProvider, .antigravity)
        XCTAssertEqual(settings.configuredPresets?.first?.provider, .antigravity)
        XCTAssertEqual(settings.launcher.order, [.claude, .antigravity])
        XCTAssertEqual(settings.uncoilAuto.allowedAgents, ["claude", "gemini", "antigravity"])
        XCTAssertEqual(settings.providerBehaviors["antigravity"]?.shiftEnterNewline, true)
        XCTAssertNil(settings.extraArguments["antigravity"], "arguments are not copied")
        let converted = try XCTUnwrap(projects.sessions.first { $0.id == geminiSession.id })
        XCTAssertEqual(converted.provider, .antigravity)
        XCTAssertNil(converted.providerSessionID, "a Gemini id is never resumed in Antigravity")
        XCTAssertEqual(hooksInstalled, 1)
        let carried = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: mcpConfig)) as? [String: Any])
        XCTAssertEqual(Set(((carried["mcpServers"] as? [String: Any]) ?? [:]).keys), ["local"], "SSE not carried")
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.appendingPathComponent(entry.backupFile).path))
        XCTAssertTrue(settings.appliedProviderMigrations.contains(ProviderMigrationID.geminiToAntigravity))

        try service.undo(migrationID: ProviderMigrationID.geminiToAntigravity)
        XCTAssertEqual(settings.defaultProvider, .gemini)
        XCTAssertEqual(projects.sessions.first { $0.id == geminiSession.id }?.providerSessionID, "gemini-123")
        XCTAssertEqual(hooksRemoved, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcpConfig.path), "the file the migration created is gone")
        XCTAssertFalse(settings.appliedProviderMigrations.contains(ProviderMigrationID.geminiToAntigravity))

        let after = try files()
        for (name, original) in before {
            let restored = try XCTUnwrap(after[name])
            let lhs = try JSONSerialization.jsonObject(with: original) as? NSDictionary
            let rhs = try JSONSerialization.jsonObject(with: restored) as? NSDictionary
            XCTAssertEqual(lhs, rhs, "\(name) is back as it was")
        }
    }

    func testAFailureMidwayRollsBackToTheSnapshot() throws {
        let before = try files()
        let service = service(failAfter: 2)
        XCTAssertThrowsError(try service.apply(plan(service)))
        XCTAssertEqual(settings.defaultProvider, .gemini)
        XCTAssertEqual(projects.sessions.first { $0.id == geminiSession.id }?.provider, .gemini)
        XCTAssertEqual(hooksRemoved, 1, "what was installed is removed again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcpConfig.path))
        XCTAssertTrue(ProviderMigrationLedger.load(dataDirectory: data).entries.isEmpty)
        XCTAssertEqual(try files(), before, "the snapshot is restored byte for byte")
    }

    func testASecondApplyIsANoOp() throws {
        let service = service()
        try service.apply(plan(service))
        let again = plan(service)
        XCTAssertTrue(again.isEmpty, "re-planning an applied migration finds nothing")
        XCTAssertThrowsError(try service.apply(plan(service))) { error in
            XCTAssertEqual(error as? ProviderMigrationService.Failure, .alreadyApplied)
        }
        XCTAssertEqual(hooksInstalled, 1)
    }

    func testTheLedgerRoundTrips() throws {
        let service = service()
        // A whole second: the ledger stores ISO 8601 dates, without fractions.
        var entry = try service.apply(plan(service), now: Date(timeIntervalSince1970: 1_800_000_000))
        entry.mcpTransaction?.createdAt = ProviderMigrationLedger.load(dataDirectory: data)
            .entries.first?.mcpTransaction?.createdAt ?? .now
        entry.mcpTransaction?.appliedAt = ProviderMigrationLedger.load(dataDirectory: data)
            .entries.first?.mcpTransaction?.appliedAt
        let ledger = ProviderMigrationLedger.load(dataDirectory: data)
        XCTAssertEqual(ledger.schemaVersion, 1)
        XCTAssertEqual(ledger.entries, [entry])
        XCTAssertNil(ledger.entries.first?.mcpTransaction?.pendingContent, "no config contents in the ledger")
        try service.undo(migrationID: ProviderMigrationID.geminiToAntigravity)
        let undone = ProviderMigrationLedger.load(dataDirectory: data)
        XCTAssertNotNil(undone.entries.first?.undoneAt)
        XCTAssertTrue(undone.appliedMigrationIDs.isEmpty)
        XCTAssertThrowsError(try service.undo(migrationID: ProviderMigrationID.geminiToAntigravity))
    }

    func testUninstallTakesTheLedgerButNotTheAgentsFiles() throws {
        let service = service()
        try service.apply(plan(service))
        let plan = UninstallService(
            dataDirectory: data,
            extensionLayout: ExtensionStoreLayout(root: root.appendingPathComponent("ext")),
            agentSkillDirectories: [],
            managedSkillNames: [],
            homeDirectory: home
        ).plan()
        XCTAssertTrue(plan.removals.contains { $0.path.hasSuffix("provider-migrations.json") })
        XCTAssertTrue(plan.kept.contains { $0.path.hasSuffix(".gemini/config/mcp_config.json") })
        XCTAssertTrue(plan.kept.contains { $0.path.hasSuffix(".gemini/settings.json") })
    }
}
