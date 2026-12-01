import XCTest
@testable import Uncoil

final class HookEventTests: XCTestCase {
    private func event(_ json: [String: Any]) -> HookEvent? {
        let data = try! JSONSerialization.data(withJSONObject: json)
        return HookEvent(jsonLine: data)
    }

    func testDecodesKnownEvent() {
        let decoded = event([
            "hook_event_name": "PreToolUse",
            "session_id": "abc",
            "cwd": "/tmp/proj",
            "tool_name": "Bash",
        ])
        XCTAssertEqual(decoded?.kind, .preToolUse)
        XCTAssertEqual(decoded?.sessionID, "abc")
        XCTAssertEqual(decoded?.cwd, "/tmp/proj")
        XCTAssertEqual(decoded?.toolName, "Bash")
    }

    func testUnknownEventIgnored() {
        XCTAssertNil(event(["hook_event_name": "SomethingNew"]))
        XCTAssertNil(HookEvent(jsonLine: Data("not json".utf8)))
    }
}

@MainActor
final class HookInstallerStalePathTests: XCTestCase {
    private func settings(command: String, event: String = "PreToolUse") -> [String: Any] {
        [
            "hooks": [
                event: [
                    ["matcher": "*", "hooks": [["type": "command", "command": command]]],
                ],
            ],
        ]
    }

    func testDetectsCommandPointingAtAnotherBundle() {
        let stale = HookInstaller.staleCommands(
            in: settings(command: "\"/old/Uncoil.app/Contents/Resources/uncoil-hook\" \"/tmp/hook.sock\""),
            helperPath: "/new/Uncoil.app/Contents/Helpers/uncoil-hook"
        )
        XCTAssertEqual(stale.count, 1)
    }

    func testCurrentCommandIsNotStale() {
        let helper = "/new/Uncoil.app/Contents/Helpers/uncoil-hook"
        XCTAssertTrue(
            HookInstaller.staleCommands(
                in: settings(command: HookInstaller.command(helperPath: helper)),
                helperPath: helper
            ).isEmpty
        )
    }

    func testForeignHooksAreNeverReportedAsStale() {
        XCTAssertTrue(
            HookInstaller.staleCommands(
                in: settings(command: "\"/usr/local/bin/my-own-hook\""),
                helperPath: "/new/Uncoil.app/Contents/Helpers/uncoil-hook"
            ).isEmpty
        )
        XCTAssertTrue(
            HookInstaller.staleCommands(in: [:], helperPath: "/x/uncoil-hook").isEmpty
        )
    }

    func testUnmanagedEventIsIgnored() {
        XCTAssertTrue(
            HookInstaller.staleCommands(
                in: settings(command: "\"/old/uncoil-hook\"", event: "PreCompact"),
                helperPath: "/new/uncoil-hook"
            ).isEmpty
        )
    }
}

@MainActor
final class HookReducerTests: XCTestCase {
    private var tempDir: URL!
    private var projects: ProjectStore!
    private var sessions: SessionStore!
    private var project: Project!
    private var record: SessionRecord!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uncoil-hook-tests-\(UUID().uuidString)", isDirectory: true)
        projects = ProjectStore(directory: tempDir)
        projects.addProject(at: URL(fileURLWithPath: "/tmp/demo"))
        project = projects.projects[0]
        sessions = SessionStore()
        record = projects.createSession(
            projectID: project.id,
            provider: .claude,
            accountID: nil,
            title: "test"
        )
        sessions.setStatus(.running, for: record.id)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func send(_ json: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: json)
        guard let event = HookEvent(jsonLine: data) else { return }
        sessions.reduce(
            event,
            projectResolver: { [projects] path in projects!.project(containing: path) },
            sessionResolver: { [projects, sessions] project, event in
                sessions!.sessionID(
                    forProviderSessionID: event.sessionID,
                    cwd: event.cwd,
                    projectSessions: projects!.sessions(for: project.id),
                    project: project
                )
            },
            touchSession: { _ in }
        )
    }

    /// H2: the sidebar still reads "waiting" from the words, but a reply
    /// from a device needs Claude Code's own idle-prompt notification.
    func testOnlyAnIdlePromptNotificationIsEvidenceOfAPlainPrompt() {
        send(["hook_event_name": "Notification", "cwd": "/tmp/demo",
              "message": "Claude is waiting for your input", "notification_type": "idle_prompt"])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForInput)
        XCTAssertTrue(sessions.isAtPlainInputPrompt(record.id))

        send(["hook_event_name": "Notification", "cwd": "/tmp/demo", "message": "Waiting for the dialog to close"])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForInput, "attention unchanged")
        XCTAssertFalse(sessions.isAtPlainInputPrompt(record.id), "ambiguous: not a prompt to type into")

        send(["hook_event_name": "Notification", "cwd": "/tmp/demo", "message": "Claude is waiting for your input"])
        XCTAssertTrue(sessions.isAtPlainInputPrompt(record.id), "an older build without the type: the exact message")

        send(["hook_event_name": "UserPromptSubmit", "cwd": "/tmp/demo", "prompt": "go"])
        XCTAssertFalse(sessions.isAtPlainInputPrompt(record.id), "any status change clears it")
        sessions.setStatus(.waitingForInput, for: record.id)
        XCTAssertFalse(sessions.isAtPlainInputPrompt(record.id), "a status without the notification is not evidence")

        send(["hook_event_name": "Notification", "cwd": "/tmp/demo",
              "message": "Claude is waiting for your input", "notification_type": "elicitation_dialog"])
        XCTAssertFalse(sessions.isAtPlainInputPrompt(record.id))
    }

    func testPermissionNotificationSetsAttentionState() {
        send([
            "hook_event_name": "Notification",
            "cwd": "/tmp/demo/sub/dir",
            "message": "Claude needs your permission to use Bash",
        ])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForPermission)
    }

    func testStatusMachine_thinkingRunningIdle() {
        // Prompt submitted -> the agent is thinking.
        send(["hook_event_name": "UserPromptSubmit", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .thinking)
        // Tool started -> actively working.
        send(["hook_event_name": "PreToolUse", "cwd": "/tmp/demo", "tool_name": "Bash"])
        XCTAssertEqual(sessions.status(of: record.id), .running)
        // Tool finished -> back to thinking (composing).
        send(["hook_event_name": "PostToolUse", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .thinking)
        // Turn done -> idle, NOT "running" while waiting for the human.
        send(["hook_event_name": "Stop", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .idle)
    }

    // MARK: - Sub-agents

    func testStopWhileABackgroundSubagentRunsIsNotDone() {
        send(["hook_event_name": "UserPromptSubmit", "cwd": "/tmp/demo"])
        send(["hook_event_name": "SubagentStart", "cwd": "/tmp/demo", "agent_id": "a1"])
        send(["hook_event_name": "Stop", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForSubagents)
        XCTAssertEqual(sessions.detail(of: record.id), "1 sub-agent working")

        // The sub-agent's own tool calls keep the wait, not flip to Running.
        send(["hook_event_name": "PreToolUse", "cwd": "/tmp/demo", "tool_name": "Read"])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForSubagents)

        send(["hook_event_name": "SubagentStop", "cwd": "/tmp/demo", "agent_id": "a1"])
        XCTAssertEqual(sessions.status(of: record.id), .idle)
    }

    func testForegroundSubagentInsideTheTurnLeavesNormalFlow() {
        send(["hook_event_name": "UserPromptSubmit", "cwd": "/tmp/demo"])
        send(["hook_event_name": "SubagentStart", "cwd": "/tmp/demo", "agent_id": "a1"])
        send(["hook_event_name": "PreToolUse", "cwd": "/tmp/demo", "tool_name": "Grep"])
        XCTAssertEqual(sessions.status(of: record.id), .running)
        send(["hook_event_name": "SubagentStop", "cwd": "/tmp/demo", "agent_id": "a1"])
        send(["hook_event_name": "Stop", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .idle)
    }

    func testWaitCountsEverySubagentDown() {
        send(["hook_event_name": "SubagentStart", "cwd": "/tmp/demo", "agent_id": "a1"])
        send(["hook_event_name": "SubagentStart", "cwd": "/tmp/demo", "agent_id": "a2"])
        send(["hook_event_name": "Stop", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.detail(of: record.id), "2 sub-agents working")
        send(["hook_event_name": "SubagentStop", "cwd": "/tmp/demo", "agent_id": "a2"])
        XCTAssertEqual(sessions.status(of: record.id), .waitingForSubagents)
        send(["hook_event_name": "SubagentStop", "cwd": "/tmp/demo", "agent_id": "a1"])
        XCTAssertEqual(sessions.status(of: record.id), .idle)
    }

    func testEventOutsideRegisteredProjectsIgnored() {
        send(["hook_event_name": "Stop", "cwd": "/somewhere/else"])
        XCTAssertEqual(sessions.status(of: record.id), .running)
    }

    func testPromptBecomesTitleAndProviderSessionIDCaptured() {
        var capturedSID: String?
        var capturedTitle: String?
        let data = try! JSONSerialization.data(withJSONObject: [
            "hook_event_name": "UserPromptSubmit",
            "session_id": "prov-123",
            "cwd": "/tmp/demo",
            "prompt": "Login ekranındaki hatayı düzelt\nDetaylar: ...",
        ])
        let event = HookEvent(jsonLine: data)!
        sessions.reduce(
            event,
            projectResolver: { [projects] path in projects!.project(containing: path) },
            sessionResolver: { [projects, sessions] project, event in
                sessions!.sessionID(
                    forProviderSessionID: event.sessionID,
                    cwd: event.cwd,
                    projectSessions: projects!.sessions(for: project.id),
                    project: project
                )
            },
            touchSession: { _ in },
            applyMeta: { _, sid, title in
                capturedSID = sid
                capturedTitle = title
            }
        )
        XCTAssertEqual(capturedSID, "prov-123")
        XCTAssertEqual(capturedTitle, "Login ekranındaki hatayı düzelt")
    }

    func testLongPromptTitlePreserved() {
        let long = String(repeating: "a", count: 80)
        let data = try! JSONSerialization.data(withJSONObject: [
            "hook_event_name": "UserPromptSubmit",
            "cwd": "/tmp/demo",
            "prompt": long,
        ])
        let title = SessionStore.titleCandidate(from: HookEvent(jsonLine: data)!)
        XCTAssertEqual(title, long)
    }

    func testEventWithNoLiveSessionIgnored() {
        sessions.setStatus(.terminated, for: record.id)
        send(["hook_event_name": "UserPromptSubmit", "cwd": "/tmp/demo"])
        XCTAssertEqual(sessions.status(of: record.id), .terminated)
    }
}
