import XCTest
@testable import Uncoil

/// 4.6 — Antigravity's camelCase hook payloads, the routing that keeps them
/// off other agents' rows, the status table, and the installer's guarantees.
///
/// The payloads are written from the documented shape (common fields
/// `conversationId`, `workspacePaths`, `transcriptPath`, `modelName`,
/// `lastUserInput`; `Stop` carries `fullyIdle`), plus the two fields the helper
/// stamps: `hook_event_name` and `uncoil_provider`.
final class AntigravityHookEventTests: XCTestCase {
    static func payload(_ event: String, _ extra: [String: Any] = [:], cwd: String = "/tmp/agy-demo") -> Data {
        var object: [String: Any] = [
            "hook_event_name": event,
            "uncoil_provider": "antigravity",
            "cwd": cwd,
            "conversationId": "conv-1",
            "workspacePaths": [cwd],
            "transcriptPath": "/Users/x/.gemini/antigravity-cli/brain/conv-1/transcript.jsonl",
            "modelName": "some-model",
        ]
        object.merge(extra) { $1 }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func testEveryEventDecodesOntoTheSameShape() throws {
        for name in AntigravityHookInstaller.managedEvents {
            let event = try XCTUnwrap(HookEvent(jsonLine: Self.payload(name)), name)
            XCTAssertEqual(event.kind.rawValue, name)
            XCTAssertEqual(event.provider, .antigravity)
            XCTAssertEqual(event.sessionID, "conv-1", "conversationId is the provider session id")
            XCTAssertEqual(event.cwd, "/tmp/agy-demo")
            XCTAssertEqual(event.model, "some-model")
            XCTAssertNotNil(event.transcriptPath)
        }
    }

    func testTheWorkspacePathStandsInForAMissingCwd() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Self.payload("SessionStart")) as? [String: Any]
        )
        object.removeValue(forKey: "cwd")
        object["workspacePaths"] = ["/tmp/workspace"]
        let event = try XCTUnwrap(HookEvent(jsonLine: JSONSerialization.data(withJSONObject: object)))
        XCTAssertEqual(event.cwd, "/tmp/workspace")
    }

    func testPreInvocationCarriesTheUsersInputAndStopItsIdleFlag() throws {
        let invocation = try XCTUnwrap(HookEvent(jsonLine: Self.payload(
            "PreInvocation", ["lastUserInput": "Fix the login bug"]
        )))
        XCTAssertEqual(invocation.prompt, "Fix the login bug")
        XCTAssertEqual(SessionStore.titleCandidate(from: invocation), "Fix the login bug")

        let stop = try XCTUnwrap(HookEvent(jsonLine: Self.payload("Stop", ["fullyIdle": false])))
        XCTAssertEqual(stop.fullyIdle, false)
        let tool = try XCTUnwrap(HookEvent(jsonLine: Self.payload("PreToolUse", ["toolName": "run_command"])))
        XCTAssertEqual(tool.toolName, "run_command")
    }

    func testClaudesPayloadIsReadExactlyAsBefore() throws {
        let line = Data(#"{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/tmp","tool_name":"Bash"}"#.utf8)
        let event = try XCTUnwrap(HookEvent(jsonLine: line))
        XCTAssertNil(event.provider)
        XCTAssertEqual(event.sessionID, "s1")
        XCTAssertEqual(event.toolName, "Bash")
        XCTAssertNil(event.fullyIdle)
    }

    func testAnInvocationEventThatDoesNotSayWhereItCameFromIsDropped() {
        let line = Data(#"{"hook_event_name":"PreInvocation","session_id":"s1","cwd":"/tmp"}"#.utf8)
        XCTAssertNil(HookEvent(jsonLine: line))
    }
}

@MainActor
final class AntigravityHookRoutingTests: XCTestCase {
    private var tempDir: URL!
    private var projects: ProjectStore!
    private var sessions: SessionStore!
    private var project: Project!

    override func setUp() async throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("uncoil-agy-routing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        projects = ProjectStore(directory: tempDir)
        projects.addProject(at: URL(fileURLWithPath: "/tmp/agy-demo"))
        project = projects.projects[0]
        sessions = SessionStore()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func session(_ provider: AgentProvider) -> SessionRecord {
        let record = projects.createSession(
            projectID: project.id, provider: provider, accountID: nil, title: provider.rawValue
        )
        sessions.setStatus(.idle, for: record.id)
        return record
    }

    private func resolve(_ event: HookEvent) -> UUID? {
        sessions.sessionID(
            forProviderSessionID: event.sessionID,
            cwd: event.cwd,
            projectSessions: projects.sessions(for: project.id),
            project: project,
            eventProvider: event.provider
        )
    }

    func testAnAntigravityEventNeverLandsOnAClaudeRow() throws {
        _ = session(.claude)
        let event = try XCTUnwrap(HookEvent(jsonLine: AntigravityHookEventTests.payload("SessionStart")))
        XCTAssertNil(resolve(event))
    }

    func testAClaudeEventNeverLandsOnAnAntigravityRow() throws {
        _ = session(.antigravity)
        let line = Data(#"{"hook_event_name":"PreToolUse","cwd":"/tmp/agy-demo","tool_name":"Bash"}"#.utf8)
        XCTAssertNil(resolve(try XCTUnwrap(HookEvent(jsonLine: line))))
        let named = Data(#"{"hook_event_name":"PreToolUse","session_id":"conv-1","cwd":"/tmp/agy-demo"}"#.utf8)
        let agy = session(.antigravity)
        projects.updateSession(agy.id) { $0.providerSessionID = "conv-1" }
        XCTAssertNil(
            resolve(try XCTUnwrap(HookEvent(jsonLine: named))),
            "even an id match does not cross providers"
        )
    }

    func testTheEventFindsItsOwnSessionAmongBoth() throws {
        let claude = session(.claude)
        let agy = session(.antigravity)
        let event = try XCTUnwrap(HookEvent(jsonLine: AntigravityHookEventTests.payload("SessionStart")))
        XCTAssertEqual(resolve(event), agy.id)
        let line = Data(#"{"hook_event_name":"Stop","cwd":"/tmp/agy-demo"}"#.utf8)
        XCTAssertEqual(resolve(try XCTUnwrap(HookEvent(jsonLine: line))), claude.id)
    }
}

/// The status table in 4.6, through the reducer.
@MainActor
final class AntigravitySessionStatusTransitionTests: XCTestCase {
    private var tempDir: URL!
    private var projects: ProjectStore!
    private var sessions: SessionStore!
    private var record: SessionRecord!
    private var boundID: String?

    override func setUp() async throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("uncoil-agy-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        projects = ProjectStore(directory: tempDir)
        projects.addProject(at: URL(fileURLWithPath: "/tmp/agy-demo"))
        record = projects.createSession(
            projectID: projects.projects[0].id, provider: .antigravity, accountID: nil, title: "agy"
        )
        sessions = SessionStore()
        sessions.setStatus(.idle, origin: .lifecycle, for: record.id)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func send(_ name: String, _ extra: [String: Any] = [:]) throws {
        let event = try XCTUnwrap(HookEvent(jsonLine: AntigravityHookEventTests.payload(name, extra)))
        var prefs = NotificationPrefs()
        prefs.enabled = false
        sessions.reduce(
            event,
            projectResolver: { [projects] path in projects!.project(containing: path) },
            sessionResolver: { [projects, sessions] project, event in
                sessions!.sessionID(
                    forProviderSessionID: event.sessionID, cwd: event.cwd,
                    projectSessions: projects!.sessions(for: project.id), project: project,
                    eventProvider: event.provider
                )
            },
            touchSession: { _ in },
            notificationPrefs: { prefs },
            applyMeta: { [weak self] _, id, _ in if let id { self?.boundID = id } }
        )
    }

    private var status: AgentSessionStatus { sessions.status(of: record.id) }

    func testTheDocumentedTable() throws {
        try send("SessionStart")
        XCTAssertEqual(status, .idle)
        XCTAssertEqual(boundID, "conv-1", "SessionStart captures the conversation id")

        try send("PreInvocation")
        XCTAssertEqual(status, .thinking)

        try send("PreToolUse", ["toolName": "run_command"])
        XCTAssertEqual(status, .running)
        XCTAssertEqual(sessions.detail(of: record.id), "tool: run_command")

        try send("PostToolUse")
        XCTAssertEqual(status, .thinking)

        try send("Stop", ["fullyIdle": false])
        XCTAssertEqual(status, .waitingForBackground)

        try send("Stop", ["fullyIdle": true])
        XCTAssertEqual(status, .waitingForInput)
    }

    /// No event means permission, so nothing reads as one — a `PreToolUse`
    /// arrives before the CLI decides whether to ask.
    func testNothingEverReadsAsWaitingForPermission() throws {
        for name in AntigravityHookInstaller.managedEvents {
            try send(name, ["fullyIdle": true, "message": "permission required"])
            XCTAssertNotEqual(status, .waitingForPermission, name)
        }
        XCTAssertEqual(AntigravityHookInstaller.unmappedUncoilEvents, ["Notification"])
        XCTAssertNotNil(AgentProvider.antigravity.descriptor.permissionSignalNote)
        XCTAssertTrue(AgentDescriptor.withoutPermissionSignal.map(\.provider).contains(.antigravity))
        XCTAssertNil(AgentProvider.claude.descriptor.permissionSignalNote)
    }
}

/// The installer: foreign hooks preserved, idempotent, stale paths repaired,
/// and an uninstall that restores the original bytes.
final class AntigravityHookInstallerTests: XCTestCase {
    private var home: URL!
    private var data: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-hooks-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    private var hooksURL: URL { AntigravityHookInstaller.hooksURL(home: home) }

    private func root() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any])
    }

    private func install(helper: String = "/Apps/Uncoil.app/Contents/Helpers/uncoil-hook") throws {
        try AntigravityHookInstaller.install(
            helperPath: helper, socketPath: "/tmp/hook.sock", home: home, dataDirectory: data
        )
    }

    private let foreign = """
    {
      "linter": {
        "PostToolUse": [{"matcher": "edit_file", "hooks": [{"type": "command", "command": "lint.sh", "timeout": 5}]}]
      }
    }
    """

    func testInstallWritesTheDocumentedShapeAndPreservesForeignHooks() throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(foreign.utf8).write(to: hooksURL)
        try install()
        let root = try root()
        XCTAssertNotNil(root["linter"], "the user's group is kept")
        let group = try XCTUnwrap(root["uncoil"] as? [String: Any])
        XCTAssertEqual(Set(group.keys), Set(AntigravityHookInstaller.managedEvents))
        let pre = try XCTUnwrap((group["PreToolUse"] as? [[String: Any]])?.first)
        XCTAssertEqual(pre["matcher"] as? String, "*")
        let hook = try XCTUnwrap((pre["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(hook["type"] as? String, "command")
        XCTAssertEqual(hook["timeout"] as? Int, 10)
        XCTAssertTrue((hook["command"] as? String)?.hasSuffix("\"PreToolUse\" \"antigravity\"") == true)
        XCTAssertEqual(AntigravityHookInstaller.status(in: root), .installed)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/settings.json").path),
            "never the CLI's settings.json"
        )
    }

    func testInstallingTwiceIsInstallingOnce() throws {
        try install()
        let first = try Data(contentsOf: hooksURL)
        try install()
        XCTAssertEqual(try Data(contentsOf: hooksURL), first)
    }

    func testAStalePathIsRepairedInPlace() throws {
        try install(helper: "/Old/Uncoil.app/Contents/Helpers/uncoil-hook")
        let stale = AntigravityHookInstaller.staleCommands(
            in: try root(), helperPath: "/New/Uncoil.app/Contents/Helpers/uncoil-hook", socketPath: "/tmp/hook.sock"
        )
        XCTAssertEqual(stale.count, AntigravityHookInstaller.managedEvents.count)
        try install(helper: "/New/Uncoil.app/Contents/Helpers/uncoil-hook")
        XCTAssertTrue(AntigravityHookInstaller.staleCommands(
            in: try root(), helperPath: "/New/Uncoil.app/Contents/Helpers/uncoil-hook", socketPath: "/tmp/hook.sock"
        ).isEmpty)
    }

    func testUninstallRestoresTheOriginalFileByteForByte() throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(foreign.utf8)
        try original.write(to: hooksURL)
        try install()
        XCTAssertNotEqual(try Data(contentsOf: hooksURL), original)
        try AntigravityHookInstaller.uninstall(home: home, dataDirectory: data)
        XCTAssertEqual(try Data(contentsOf: hooksURL), original)
    }

    func testUninstallRemovesAFileUncoilCreated() throws {
        try install()
        try AntigravityHookInstaller.uninstall(home: home, dataDirectory: data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooksURL.path))
    }

    func testUninstallKeepsWhatTheUserAddedAfterwards() throws {
        try install()
        var root = try root()
        root["later"] = ["Stop": [["hooks": [["type": "command", "command": "notify.sh"]]]]]
        try JSONSerialization.data(withJSONObject: root).write(to: hooksURL)
        try AntigravityHookInstaller.uninstall(home: home, dataDirectory: data)
        let after = try self.root()
        XCTAssertNil(after["uncoil"])
        XCTAssertNotNil(after["later"])
    }

    func testBrokenJSONIsNeverOverwritten() throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: hooksURL)
        XCTAssertThrowsError(try install())
        XCTAssertEqual(try String(contentsOf: hooksURL, encoding: .utf8), "{ not json")
    }
}
