import XCTest
@testable import Uncoil

/// 4.3 — the Antigravity descriptor states facts only, and every flag it uses
/// is in a fixture under `Tests/Fixtures/antigravity/`.
final class AntigravityDescriptorTests: XCTestCase {
    private static let fixtureDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/antigravity", isDirectory: true)

    /// Every `agy` help fixture, recorded or transcribed, joined.
    private func helpText() throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtureDirectory.path)
            .filter { $0.hasPrefix("agy-help.") }
        XCTAssertFalse(names.isEmpty, "a help fixture must exist")
        return try names.map {
            try String(contentsOf: Self.fixtureDirectory.appendingPathComponent($0), encoding: .utf8)
        }.joined(separator: "\n")
    }

    func testTheDescriptorStatesWhatIsKnownAndNothingElse() {
        let descriptor = AgentProvider.antigravity.descriptor
        XCTAssertEqual(descriptor.displayName, "Antigravity")
        XCTAssertEqual(descriptor.fullName, "Antigravity CLI")
        XCTAssertEqual(descriptor.launchCommand, "agy")
        XCTAssertEqual(descriptor.cliBinaryName, "agy")
        XCTAssertEqual(descriptor.defaultConfigDirectory, ".gemini/antigravity-cli")
        XCTAssertNil(descriptor.loginCommand, "no verified non-interactive login")
        XCTAssertFalse(descriptor.hasBuiltInUpdater, "update command unknown")
        XCTAssertFalse(descriptor.defaultShiftEnterNewline)
        XCTAssertTrue(descriptor.resumesConversation)
        XCTAssertEqual(descriptor.statusSource, .hooks)
        XCTAssertFalse(descriptor.reportsPermissionWaits)
        XCTAssertEqual(descriptor.controlPlane, .none)
        XCTAssertEqual(descriptor.extensionAgentID, .antigravity)
        XCTAssertTrue(descriptor.lifecycle.isCurrent)
        XCTAssertNil(
            AccountProfile(provider: .antigravity, name: "Work", directoryName: "work").isolationEnvironmentKey,
            "no verified variable relocates ~/.gemini, so no isolation is claimed"
        )
    }

    func testEachWorkingModeHasItsArgumentVector() {
        let expected: [AgentWorkingMode: [String]] = [
            .providerDefault: [],
            .plan: ["--mode", "plan"],
            .acceptEdits: ["--mode", "accept-edits"],
            .auto: ["--mode", "auto"],
            .dangerouslySkipPermissions: ["--dangerously-skip-permissions"],
        ]
        XCTAssertEqual(Set(AgentWorkingMode.options(for: .antigravity)), Set(expected.keys))
        for (mode, arguments) in expected {
            XCTAssertEqual(mode.launchArguments(for: .antigravity), arguments, mode.rawValue)
        }
    }

    func testModelAndEffortPassThroughAsFreeValues() {
        let arguments = AgentLaunchCatalog.launchArguments(
            for: .antigravity,
            selection: AgentLaunchSelection(model: "some-model", effort: "high")
        )
        XCTAssertEqual(arguments, ["--model", "some-model", "--effort", "high"])
        let capabilities = AgentLaunchCatalog.capabilities(for: .antigravity, helpText: try? helpText())
        XCTAssertTrue(capabilities.models.isEmpty, "no model names are hard-coded")
    }

    /// A flag the descriptor uses that no fixture documents fails here.
    func testEveryFlagTheDescriptorUsesIsInTheHelpFixture() throws {
        let help = try helpText()
        var flags = Set<String>()
        for mode in AgentWorkingMode.options(for: .antigravity) {
            flags.formUnion(mode.launchArguments(for: .antigravity).filter { $0.hasPrefix("-") })
        }
        flags.formUnion(
            AgentLaunchCatalog.launchArguments(
                for: .antigravity, selection: AgentLaunchSelection(model: "m", effort: "e")
            ).filter { $0.hasPrefix("-") }
        )
        let record = SessionRecord(projectID: UUID(), provider: .antigravity, accountID: nil, title: "t")
        let command = try XCTUnwrap(TerminalRegistry.launchCommand(
            for: record, resume: .resume("abc"), extraArguments: nil
        ))
        flags.formUnion(command.split(separator: " ").map(String.init).filter { $0.hasPrefix("--") })
        XCTAssertFalse(flags.isEmpty)
        for flag in flags {
            XCTAssertTrue(help.contains(flag), "\(flag) is not in any agy help fixture")
        }
        // Mode values too, not only the flag names.
        for value in ["plan", "accept-edits", "auto"] {
            XCTAssertTrue(help.contains(value), value)
        }
    }
}

/// 4.4 — the remote install script needs approval every time.
final class AgentInstallScriptTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-script-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testOnlyAntigravityInstallsThroughAScriptAndItShowsTheDocumentedCommand() {
        let script = try? XCTUnwrap(AgentInstallScript.script(for: .antigravity))
        XCTAssertEqual(script?.documentedCommand, "curl -fsSL https://antigravity.google/cli/install.sh | bash")
        XCTAssertEqual(script?.origin, "antigravity.google")
        for provider in AgentProvider.allCases where provider != .antigravity {
            XCTAssertNil(AgentInstallScript.script(for: provider), provider.rawValue)
        }
    }

    func testNothingRunsWithoutTheApprovalToken() async throws {
        let directory = try temporaryDirectory()
        let body = Data("#!/bin/bash\necho installed\n".utf8)
        let downloaded = try await AgentInstallScriptRunner.download(
            .antigravity, into: directory, fetch: { _ in body }
        )
        XCTAssertEqual(downloaded.size, body.count)
        XCTAssertEqual(downloaded.sha256, DownloadedInstallScript.digest(of: body))

        XCTAssertNil(AgentInstallScriptRunner.command(for: downloaded, approval: nil))
        let approval = AgentInstallScriptRunner.approve(downloaded)
        let command = try XCTUnwrap(AgentInstallScriptRunner.command(for: downloaded, approval: approval))
        XCTAssertEqual(command, "/bin/bash '\(downloaded.fileURL.path)'")
        XCTAssertFalse(command.contains("curl"), "the downloaded file runs, never a blind pipe")
    }

    func testAnApprovalDoesNotCarryOverToADifferentFile() async throws {
        let directory = try temporaryDirectory()
        let first = try await AgentInstallScriptRunner.download(
            .antigravity, into: directory, fetch: { _ in Data("echo one\n".utf8) }
        )
        let approval = AgentInstallScriptRunner.approve(first)
        let second = try await AgentInstallScriptRunner.download(
            .antigravity, into: directory, fetch: { _ in Data("echo two\n".utf8) }
        )
        XCTAssertNil(AgentInstallScriptRunner.command(for: second, approval: approval))
    }

    func testAFileChangedAfterApprovalIsNotRun() async throws {
        let directory = try temporaryDirectory()
        let downloaded = try await AgentInstallScriptRunner.download(
            .antigravity, into: directory, fetch: { _ in Data("echo fine\n".utf8) }
        )
        let approval = AgentInstallScriptRunner.approve(downloaded)
        try Data("echo tampered\n".utf8).write(to: downloaded.fileURL)
        XCTAssertNil(AgentInstallScriptRunner.command(for: downloaded, approval: approval))
    }

    func testAnEmptyOrOversizedDownloadIsRefused() async throws {
        let directory = try temporaryDirectory()
        do {
            _ = try await AgentInstallScriptRunner.download(.antigravity, into: directory, fetch: { _ in Data() })
            XCTFail("an empty script must be refused")
        } catch let failure as AgentInstallScriptRunner.Failure {
            XCTAssertEqual(failure, .empty)
        }
        do {
            _ = try await AgentInstallScriptRunner.download(
                .antigravity, into: directory,
                fetch: { _ in Data(count: AgentInstallScriptRunner.maximumSize + 1) }
            )
            XCTFail("an oversized script must be refused")
        } catch let failure as AgentInstallScriptRunner.Failure {
            XCTAssertEqual(failure, .tooLarge(AgentInstallScriptRunner.maximumSize + 1))
        }
    }

    func testABinaryInLocalBinIsAnInstallScriptInstall() {
        let source = AgentCLIInstall.source(
            path: "/Users/someone/.local/bin/agy", resolvedPath: nil, provider: .antigravity
        )
        XCTAssertEqual(source, .installScript)
        XCTAssertEqual(
            AgentCLIInstall.updatePlan(provider: .antigravity, source: source, hasNpm: { _ in true }),
            .cannot(String(localized: "Update command not verified — see the Antigravity documentation."))
        )
    }

    func testNoUpdateIsOfferedWhileTheCommandIsUnknown() {
        let source = AgentInstallSource.installScript
        let plan = AgentCLIInstall.updatePlan(provider: .antigravity, source: source, hasNpm: { _ in false })
        XCTAssertEqual(AgentUpdateCheck.versionSource(provider: .antigravity, source: source), .none)
        let availability = AgentUpdateCheck.availability(
            installed: "1.0.0", latest: "2.0.0", plan: plan,
            versionSource: AgentUpdateCheck.versionSource(provider: .antigravity, source: source),
            isNewer: { _, _ in true }
        )
        XCTAssertFalse(availability.isActionable)
        XCTAssertFalse(availability.isPending)
    }
}

/// 4.5 — Antigravity's MCP config file.
@MainActor
final class AntigravityMCPAdapterTests: XCTestCase {
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var configURL: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }

    private func adapter() -> JSONMCPAdapter {
        JSONMCPAdapter(layout: .antigravity, homeDirectory: home, binaryPathOverride: "/usr/local/bin/agy")
    }

    func testTheLayoutIsAntigravitysOwnFile() {
        let layout = JSONMCPConfigLayout.antigravity
        XCTAssertEqual(layout.configRelativePath, ".gemini/config/mcp_config.json")
        XCTAssertEqual(layout.directoryRelativePath, ".gemini")
        XCTAssertEqual(layout.serversKeyPath, ["mcpServers"])
        XCTAssertEqual(layout.binaryName, "agy")
        XCTAssertEqual(layout.remoteURLKey, "serverUrl")
        XCTAssertEqual(layout.workspaceConfigRelativePath, ".agents/mcp_config.json")
        XCTAssertTrue(JSONMCPConfigLayout.all.contains(layout))
        XCTAssertNotEqual(layout.configRelativePath, JSONMCPConfigLayout.geminiCLI.configRelativePath)
    }

    func testReadWriteRemoveKeepsTheUsersEntriesAndWritesServerUrl() throws {
        try Data("""
        {"mcpServers": {"mine": {"command": "my-server", "args": ["--x"], "cwd": "/tmp"}}, "other": 1}
        """.utf8).write(to: configURL)
        let adapter = adapter()
        let installation = try XCTUnwrap(adapter.detectInstallations().first)
        let configuration = try adapter.readConfiguration(installation)
        XCTAssertEqual(configuration.mcpServers.map(\.name), ["mine"])

        let remote = MCPServerDefinition(
            id: "x", name: "remote", transport: .http, command: nil, arguments: [],
            url: "https://example.com/mcp", environmentKeys: [], environment: [:], isEnabled: true
        )
        let added = try adapter.plan([.addMCPServer(remote)], for: configuration)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(XCTUnwrap(added.pendingContent).utf8)) as? [String: Any]
        )
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        XCTAssertEqual((servers["remote"] as? [String: Any])?["serverUrl"] as? String, "https://example.com/mcp")
        XCTAssertNil((servers["remote"] as? [String: Any])?["url"], "never `url`")
        XCTAssertNil((servers["remote"] as? [String: Any])?["httpUrl"], "never `httpUrl`")
        XCTAssertEqual((servers["mine"] as? [String: Any])?["cwd"] as? String, "/tmp", "user keys preserved")
        XCTAssertEqual(root["other"] as? Int, 1)

        let removed = try JSONMCPAdapter.applying(
            [.removeMCPServer(name: "remote")], to: XCTUnwrap(added.pendingContent), layout: .antigravity
        )
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(removed.utf8)) as? [String: Any])
        XCTAssertEqual(Set((after["mcpServers"] as? [String: Any])?.keys ?? [:].keys), ["mine"])
    }

    func testHTTPUrlAndSSEEntriesAreRefusedWithAReason() throws {
        try Data("""
        {"mcpServers": {"streamy": {"httpUrl": "https://a.example/mcp"}, "events": {"url": "https://b.example/sse"}, "fine": {"serverUrl": "https://c.example/mcp"}}}
        """.utf8).write(to: configURL)
        let adapter = adapter()
        let configuration = try adapter.readConfiguration(try XCTUnwrap(adapter.detectInstallations().first))
        let issues = adapter.validate(configuration).filter { $0.id.hasSuffix(".remoteKey") }
        XCTAssertEqual(Set(issues.map(\.id)), [
            "antigravity.mcp.streamy.remoteKey", "antigravity.mcp.events.remoteKey",
        ])
        XCTAssertTrue(issues.allSatisfy { $0.severity == .error && $0.message.contains("serverUrl") })
        XCTAssertEqual(configuration.mcpServers.first { $0.name == "fine" }?.url, "https://c.example/mcp")
    }

    func testTheHookupRowReachesLiveEventsForAntigravity() {
        let support = AgentIntegrationSupport.forAgent(.antigravity)
        XCTAssertEqual(support.ceiling, .hooks)
        XCTAssertTrue(support.isAutomatic)
        let state = AgentIntegrationState.forHookCapableAgent(
            .antigravity,
            installation: AgentInstallation(
                agent: .antigravity, binaryPath: "/x/agy", configDirectory: "/x", skillsDirectory: nil,
                mcpConfigPath: nil, version: nil, isAuthenticated: nil, detectedAt: .now
            ),
            hookStatus: .notInstalled,
            hasStaleCommands: false
        )
        XCTAssertEqual(state.pendingAction, .installHooks)
    }
}
