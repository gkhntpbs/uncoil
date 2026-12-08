import Foundation
import SwiftUI

/// Deterministic UI-testing launch configuration.
///
/// Supported arguments:
///   -ui-testing            isolate all state under a temp directory
///   -reset-state           wipe that directory before start
///   -fixture <name>        seed data ("demo" is the only fixture today)
///   -tests-run <suite id>  start that suite as soon as the Tests screen opens
///   -tests-step <suite id> open that suite's leading step in its detail window
///   -run-start <config id> start that run configuration when the Run screen opens
///   -issues-expand <number> open that issue's details when the Issues screen opens
///   -route <route>         "project" (default) | "session" | "extensions" | "onboarding"
///   -chat-fixture          Uncoil Auto sessions play a scripted conversation
///   -notes-fixture         the demo project has three notes (fields, a link,
///                          a snippet, a checklist)
///   -vault-fixture         the demo project has vault items, one per access
///                          policy (values live in memory only)
///   -legacy-provider-fixture  the demo project also has a closed Gemini CLI
///                          session, so the legacy notice and the migration
///                          preview can be reached (needs `gemini` on PATH)
///   -onboarding-step <id>  step the first-run window opens on
///   -companion-fixture <green|yellow|red>  turns the Watch & iPhone bridge on
///                          in a seeded state (no socket is opened), so the
///                          sidebar dot, the menu-bar section and the settings
///                          page can be seen without real devices
///   -extensions-section <name>  section to show when routing to extensions
///   -extensions-query <text>    prefills the Extensions search bar
///   -extensions-expand <id>     expands that package's detail panel
///   -extensions-action <name>   runs a quick action on open (healthCheck, …)
///   -window-width <pt> / -window-height <pt>
///   -disable-animations
struct LaunchConfig {
    static let shared = LaunchConfig(arguments: ProcessInfo.processInfo.arguments)

    let isUITesting: Bool
    let resetState: Bool
    let fixture: String?
    let route: String?
    /// Which Extensions screen to open with `-route extensions`.
    let extensionsSection: String?
    /// Settings page to open at launch (`SettingsView.Pane.id`), with the
    /// Settings window — a page has no route of its own in the main window.
    let settingsPane: String?
    /// Pinned page the main window opens on (`SidebarPinnedPrefs.Page`).
    let shellPage: String?
    /// The Economics page to open: `overview`, `settings`, or `project` for
    /// the first project.
    let economicsSelection: String?
    /// Text the Extensions search bar starts with, for a deterministic run.
    let extensionsQuery: String?
    /// Package whose detail panel starts expanded.
    let extensionsExpand: String?
    /// Quick action to run as the Extensions window opens.
    let extensionsAction: String?
    /// Project dashboard area to open (overview|tasks|run|tests).
    let projectArea: String?
    /// A test suite to start as soon as the Tests screen appears, so the live
    /// step stream can be watched without a click.
    let testsRun: String?
    /// A suite whose first step opens its detail window as the screen appears.
    let testsStep: String?
    /// A run configuration to start as soon as the Run screen appears.
    let runStart: String?
    /// An issue number whose detail drawer opens with the screen.
    let issuesExpand: String?
    /// Onboarding step the first-run window opens on, by step id.
    let onboardingStep: String?
    let windowWidth: Double?
    let windowHeight: Double?
    let disableAnimations: Bool
    let runtimeMismatchFixture: Bool
    let codexAppServerEnabled: Bool
    /// Claude sessions over `claude -p` stream-json instead of the TUI.
    let claudeStructuredEnabled: Bool
    let codexApprovalFixture: Bool
    /// Uncoil Auto sessions play a script instead of waiting for routing, so
    /// every row the chat draws — streaming, commands, a diff, a plan, an
    /// approval, a failed turn — can be looked at and driven.
    let chatFixture: Bool
    let attentionFixture: Bool
    /// Seeds synthetic usage snapshots and opens the usage card.
    let usageFixture: Bool
    /// Seeds synthetic activity into the Economics page and opens it — UI-test
    /// launches never record, so it would otherwise be empty.
    let economicsFixture: Bool
    /// Seeds a Claude account whose CLI is waiting for the one-time folder
    /// approval, and opens the card on it — the state the Fix button is for.
    /// A separate boolean rather than a value for `-usage-fixture`, which is
    /// value-less and is read wherever it appears.
    let usageFixtureTrust: Bool
    /// Seeds a closed Gemini CLI session into the demo project — the state the
    /// legacy-provider banner and the migration preview are for.
    let legacyProviderFixture: Bool
    /// Seeds notes into the demo project, so the notes panel, the editor and
    /// the session picker have something to show.
    let notesFixture: Bool
    /// Seeds vault items into the demo project. UI-test launches keep vault
    /// values in memory, so this never touches the real keychain.
    let vaultFixture: Bool
    /// Answers the handoff's "ask the outgoing agent" step with a stub script
    /// instead of a real CLI, so the whole ask-and-merge path runs in a test
    /// without a login or a quota. The path everything else takes is
    /// unchanged; only the executable differs.
    let handoffAgentStub: Bool
    /// Checks notification authorization and delivery, prints the result, exits.
    let notificationSelfTest: Bool
    /// `-companion-fixture <green|yellow|red>`: the Watch & iPhone state to seed.
    let companionFixture: CompanionHealth?

    /// Isolated data root when UI testing; nil = normal App Support.
    var dataDirectoryOverride: URL? {
        guard isUITesting else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilUITest", isDirectory: true)
    }

    init(arguments: [String]) {
        isUITesting = arguments.contains("-ui-testing")
        resetState = arguments.contains("-reset-state")
        disableAnimations = arguments.contains("-disable-animations")
        runtimeMismatchFixture = isUITesting
            && arguments.contains("-runtime-mismatch-fixture")
        // Codex sessions run the Codex CLI, the way Claude sessions run theirs.
        // The app-server path speaks JSON instead, which means Uncoil has to
        // supply the prompt, the history and the editing that the CLI's own TUI
        // already does — and a session opened onto a bare cursor with none of it
        // is not the tool the user expects. The protocol client stays behind
        // this flag rather than being deleted: it is what structured approvals
        // and turn state are built on, and it is still covered by tests.
        codexAppServerEnabled = arguments.contains("-codex-app-server")
        // The same bargain for Claude: its structured interface is what puts
        // Claude's turns, tool calls and approvals on the AgentSession model,
        // and it trades away the TUI's own prompt, slash commands and
        // rendering. Opt-in until a surface of Uncoil's own replaces them.
        claudeStructuredEnabled = arguments.contains("-claude-structured")
        codexApprovalFixture = isUITesting
            && arguments.contains("-codex-approval-fixture")
        chatFixture = isUITesting && arguments.contains("-chat-fixture")
        attentionFixture = isUITesting
            && arguments.contains("-attention-fixture")
        // Usage figures come from the provider's own account, so on a machine
        // with no login — or with a plan that reports nothing — the populated
        // chip and its card cannot be reached at all. This seeds one snapshot
        // per band so both can be looked at without a subscription, and opens
        // the card, since a popover has no other way to be shown on demand.
        usageFixture = isUITesting && arguments.contains("-usage-fixture")
        economicsFixture = isUITesting && arguments.contains("-economics-fixture")
        usageFixtureTrust = isUITesting && arguments.contains("-usage-fixture-trust")
        legacyProviderFixture = isUITesting && arguments.contains("-legacy-provider-fixture")
        notesFixture = isUITesting && arguments.contains("-notes-fixture")
        vaultFixture = isUITesting && arguments.contains("-vault-fixture")
        handoffAgentStub = isUITesting && arguments.contains("-handoff-agent-stub")
        notificationSelfTest = arguments.contains("-notification-selftest")
        companionFixture = isUITesting
            ? Self.value(after: "-companion-fixture", in: arguments).flatMap(Self.companionHealth)
            : nil
        fixture = Self.value(after: "-fixture", in: arguments)
        route = Self.value(after: "-route", in: arguments)
        extensionsSection = Self.value(after: "-extensions-section", in: arguments)
        settingsPane = isUITesting ? Self.value(after: "-settings-pane", in: arguments) : nil
        shellPage = isUITesting ? Self.value(after: "-shell-page", in: arguments) : nil
        economicsSelection = isUITesting ? Self.value(after: "-economics-selection", in: arguments) : nil
        extensionsQuery = Self.value(after: "-extensions-query", in: arguments)
        extensionsExpand = Self.value(after: "-extensions-expand", in: arguments)
        extensionsAction = Self.value(after: "-extensions-action", in: arguments)
        projectArea = Self.value(after: "-project-area", in: arguments)
        testsRun = isUITesting ? Self.value(after: "-tests-run", in: arguments) : nil
        testsStep = isUITesting ? Self.value(after: "-tests-step", in: arguments) : nil
        runStart = isUITesting ? Self.value(after: "-run-start", in: arguments) : nil
        issuesExpand = isUITesting ? Self.value(after: "-issues-expand", in: arguments) : nil
        onboardingStep = Self.value(after: "-onboarding-step", in: arguments)
        windowWidth = Self.value(after: "-window-width", in: arguments).flatMap(Double.init)
        windowHeight = Self.value(after: "-window-height", in: arguments).flatMap(Double.init)
    }

    /// The fixture names are the dot's colours, which is what a person asks for.
    static func companionHealth(_ name: String) -> CompanionHealth? {
        switch name.lowercased() {
        case "green": .good
        case "yellow": .degraded
        case "red": .failed
        default: nil
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag),
              arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static let testDefaultsSuite = "com.gokhantopbas.uncoil.ui-testing"

    /// Where per-user choices go: the user's own defaults, or under a test
    /// launch a separate domain, so a test never edits the installed app's.
    var appDefaults: UserDefaults {
        isUITesting ? (UserDefaults(suiteName: Self.testDefaultsSuite) ?? .standard) : .standard
    }

    /// Call before any store is created.
    func prepareEnvironment() {
        guard let root = dataDirectoryOverride else { return }
        if resetState {
            try? FileManager.default.removeItem(at: root)
            // Window chrome lives in user defaults, not the data directory, so
            // a test that hides the sidebar would otherwise hide it for every
            // launch after — including the user's own copy, which shares the
            // defaults domain. Shown is the default.
            UserDefaults.standard.removeObject(forKey: "sidebarVisible")
            // A test launch keeps the Economics page's choices in a domain of
            // its own (see `appDefaults`), so wiping it never reaches the
            // projects, groups and prices of the user's own copy.
            UserDefaults.standard.removePersistentDomain(forName: Self.testDefaultsSuite)
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if handoffAgentStub {
            writeHandoffStub(into: root)
        }
    }

    /// Where the handoff's stub agent lives, when it was asked for.
    var handoffStubPath: String? {
        guard handoffAgentStub, let root = dataDirectoryOverride else { return nil }
        return root.appendingPathComponent("handoff-agent-stub.sh").path
    }

    /// A script that answers exactly the way a logged-in `claude -p` does:
    /// reads the prompt from stdin, prints an envelope whose `result` carries
    /// the handover JSON. Everything downstream of the executable — the shell
    /// invocation, the parsing, the merge, the wording shown to the user — is
    /// the production path.
    private func writeHandoffStub(into root: URL) {
        let handover = #"{\"objective\": \"Finish the demo feature\", \"workDone\": [\"wrote the parser\"], \"decisions\": [\"kept the tolerant reader\"], \"openItems\": [\"wire the UI\"], \"knownProblems\": [\"the first approach deadlocked\"], \"suggestedNextStep\": \"run the tests\"}"#
        let script = """
        #!/bin/sh
        cat - > /dev/null
        printf '%s' '{"result": "\(handover)", "is_error": false}'
        """
        let url = root.appendingPathComponent("handoff-agent-stub.sh")
        try? script.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path
        )
    }

    /// Three notes covering every block kind, one of them pinned and one
    /// hidden from agents.
    @MainActor
    static func seedFixtureNotes(projectID: UUID, dataDirectory: URL) {
        let store = ProjectNotesStore(projectID: projectID, dataDirectory: dataDirectory, saveDelay: .zero)
        guard store.notes.isEmpty else { return }
        if var staging = try? store.create(title: "Staging setup", blocks: [
            NoteBlock(kind: .field(label: "API base", value: "https://staging.example.com", monospaced: true)),
            NoteBlock(kind: .field(label: "Admin user", value: "qa-admin", monospaced: true)),
            NoteBlock(kind: .link(title: "Dashboard", url: "https://dashboard.example.com")),
            NoteBlock(kind: .text("Staging is reset every night at 02:00 UTC.")),
        ]) {
            staging.tags = ["env", "qa"]
            staging.isPinned = true
            try? store.update(staging)
        }
        _ = try? store.create(title: "Prompt: review style", blocks: [
            NoteBlock(kind: .snippet(
                label: "Review",
                body: "Review this diff for race conditions and missing tests. Answer with a short list."
            )),
        ])
        if var release = try? store.create(title: "Release checklist", blocks: [
            NoteBlock(kind: .checklist([
                ChecklistItem(text: "Bump the version", done: true),
                ChecklistItem(text: "Close the CHANGELOG section", done: true),
                ChecklistItem(text: "Run the unit suite"),
                ChecklistItem(text: "Tag the release"),
            ])),
        ]) {
            release.agentVisible = false
            try? store.update(release)
        }
        store.flush()
    }

    /// Vault items covering each access policy. Values are fixture strings,
    /// stored in whatever backend the store has — memory under UI testing.
    @MainActor
    static func seedFixtureVault(into store: VaultStore, allowedSession: UUID?) {
        guard store.items.isEmpty else { return }
        let password = VaultField(label: "Password", kind: .password)
        let code = VaultField(label: "2FA", kind: .totp)
        store.add(VaultItem(
            title: "Staging admin", kind: .login, url: "https://staging.example.com",
            username: "qa-admin", fields: [password, code], agentAccess: .ask
        ), values: [password.id: "fixture-password-1", code.id: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"])
        let key = VaultField(label: "Secret key", kind: .secret)
        store.add(VaultItem(
            title: "Stripe test key", kind: .apiKey, fields: [key],
            agentAccess: .projectSessions
        ), values: [key.id: "sk_test_fixture"])
        let token = VaultField(label: "Token", kind: .secret)
        store.add(VaultItem(
            title: "Analytics token", kind: .apiKey, fields: [token],
            agentAccess: .specificSessions, allowedSessionIDs: allowedSession.map { [$0] } ?? []
        ), values: [token.id: "analytics-fixture"])
        let root = VaultField(label: "Password", kind: .password)
        store.add(VaultItem(
            title: "Production root", kind: .login, username: "root", fields: [root],
            agentAccess: .never
        ), values: [root.id: "never-share-me"])
    }

    /// Seeds fixture data. Runs on first launch of a UI-testing session.
    @MainActor
    func seedFixture(projectStore: ProjectStore) {
        guard isUITesting, fixture == "demo", projectStore.projects.isEmpty,
              let root = dataDirectoryOverride else { return }
        let projectDir = root.appendingPathComponent("demo-project", isDirectory: true)
        try? FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try? Data("# Demo\n".utf8).write(to: projectDir.appendingPathComponent("README.md"))
        // A small task file so the Tasks tab is exercisable in UI runs, with a
        // numbered item because those were once silently dropped by the parser.
        try? Data("""
        # Demo TODO

        ## Interface
        - [ ] Add search to the session list
        - [x] Fix dark-theme contrast
        1. [ ] Add a shortcut for the settings window

        ## Infrastructure
        - [ ] Log the daemon heartbeat
        """.utf8).write(to: projectDir.appendingPathComponent("TODO.md"))
        projectStore.addProject(at: projectDir)
        guard let project = projectStore.projects.first else { return }
        if ProcessInfo.processInfo.arguments.contains("-project-folder-fixture") {
            let folder = ProjectFolder(name: "Demo Folder", sortIndex: 0)
            projectStore.saveProjectFolder(folder)
            projectStore.moveSidebarItem(.project(project.id), into: folder.id, at: -1, siblings: [])
        }
        projectStore.createSession(
            projectID: project.id, provider: .terminal, accountID: nil, title: "terminal"
        )
        let main = projectStore.createSession(
            projectID: project.id, provider: .claude, accountID: nil, title: "claude: demo task"
        )
        // A sub-agent, so the sidebar's nested session row is reachable without
        // a live control-plane `create_child`.
        let sub = projectStore.createSession(
            projectID: project.id, provider: .claude, accountID: nil, title: "claude: sub-agent"
        )
        projectStore.updateSession(sub.id) { $0.parentSessionID = main.id }
        // A hibernated session, so its screen and its sidebar orb are reachable
        // without waiting out a real agent.
        let asleep = projectStore.createSession(
            projectID: project.id, provider: .claude, accountID: nil, title: "claude: parked"
        )
        projectStore.updateSession(asleep.id) { $0.providerSessionID = "demo-resume-id" }
        projectStore.markSessionAsleep(asleep.id, mode: .hibernated)
        let history = projectStore.createSession(
            projectID: project.id,
            provider: .codex,
            accountID: nil,
            title: "codex: past task"
        )
        projectStore.updateSession(history.id) {
            $0.providerSessionID = "019efe2f-5276-77c2-bd90-5191ecd4b7a0"
        }
        projectStore.markSessionEnded(history.id, exitCode: 0)
        if notesFixture {
            Self.seedFixtureNotes(projectID: project.id, dataDirectory: root)
        }
        if vaultFixture {
            Self.seedFixtureVault(
                into: VaultStore.shared(for: project.id),
                allowedSession: main.id
            )
        }
        if legacyProviderFixture {
            let legacy = projectStore.createSession(
                projectID: project.id, provider: .gemini, accountID: nil, title: "gemini: old task"
            )
            projectStore.markSessionEnded(legacy.id, exitCode: 0)
        }
        // A test suite plus a result, so the Tests screen shows what a run
        // looks like without one having to be waited out.
        try? TestConfigFile.save([
            TestSuiteConfiguration(
                id: "unit", name: "Unit tests", command: "swift test",
                framework: .swift, isDefault: true
            ),
            TestSuiteConfiguration(
                id: "stream", name: "Streaming suite", command: "sh stream-tests.sh",
                framework: .swift,
                notes: "prints XCTest-shaped lines slowly, so the live view has something to show"
            ),
            TestSuiteConfiguration(
                id: "e2e", name: "End-to-end flows",
                command: "maestro test .maestro --debug-output build/screenshots",
                framework: .maestro,
                notes: "a Maestro flow, the way a mobile or web end-to-end suite reports",
                artifacts: "build/screenshots"
            ),
        ], projectRoot: projectDir)
        let shot = Self.seedFixtureScreenshot(projectRoot: projectDir)
        Self.seedFixtureStreamingSuite(projectRoot: projectDir)
        Self.seedFixtureRunConfigurations(projectRoot: projectDir)
        Self.seedFixtureRepository(projectRoot: projectDir)
        seedFixtureIssues(project: project)
        TestRegistry.saveRecord(
            TestRunRecord(
                id: "demo-unit", suiteID: "unit",
                startedAt: Date(timeIntervalSinceNow: -95),
                finishedAt: Date(timeIntervalSinceNow: -90),
                exitCode: 1,
                summary: TestRunSummary(passed: 128, failed: 2, skipped: 1, isDetailed: true),
                cases: [
                    TestCaseResult(
                        suite: "SidebarChildSessionTests", name: "testACycleLosesNoSession",
                        outcome: .failed, duration: 0.184,
                        message: "XCTAssertEqual failed: (\"2\") is not equal to (\"3\")"
                    ),
                    TestCaseResult(
                        suite: "DockerStatusTests", name: "testEmptyOutputIsNoContainers",
                        outcome: .failed, duration: 0.021,
                        message: "XCTAssertTrue failed — the parser read a blank line as a container"
                    ),
                    TestCaseResult(
                        suite: "TodoParserTests", name: "testFrontmatterIsRead",
                        outcome: .passed, duration: 0.003
                    ),
                    TestCaseResult(
                        suite: "HandoffTests", name: "testPromptIsBuilt",
                        outcome: .passed, duration: 0.012
                    ),
                    TestCaseResult(
                        suite: "UsageAttentionTests", name: "testAnAccountIsWarnedOnce",
                        outcome: .skipped
                    ),
                ],
                logTail: "XCTAssertEqual failed: (\"2\") is not equal to (\"3\")"
            ),
            directory: TestRegistry.shared.resultsDirectory(projectID: project.id)
        )
        TestRegistry.saveRecord(
            TestRunRecord(
                id: "demo-e2e", suiteID: "e2e",
                startedAt: Date(timeIntervalSinceNow: -400),
                finishedAt: Date(timeIntervalSinceNow: -380),
                exitCode: 0,
                summary: TestRunSummary(passed: 5, failed: 1, isDetailed: true),
                cases: [
                    TestCaseResult(
                        suite: "smoke", name: "Launch app \"com.example.app\"", outcome: .passed
                    ),
                    TestCaseResult(
                        suite: "smoke", name: "Tap on \"Sign in\"", outcome: .passed
                    ),
                    TestCaseResult(
                        suite: "smoke", name: "Take screenshot smoke-01-home",
                        outcome: .passed, artifacts: shot.map { [$0] } ?? []
                    ),
                    TestCaseResult(
                        suite: "smoke", name: "Assert that \"Welcome back\" is visible",
                        outcome: .failed,
                        message: "Assertion is false: \"Welcome back\" is visible"
                    ),
                    TestCaseResult(
                        suite: "checkout", name: "Open https://example.com", outcome: .passed
                    ),
                    TestCaseResult(
                        suite: "checkout", name: "Tap on \"Buy\"", outcome: .passed
                    ),
                ],
                logTail: "Running on iPhone 16 Pro\n"
            ),
            directory: TestRegistry.shared.resultsDirectory(projectID: project.id)
        )
        // A group with something in it, and a pinned session: the sidebar's
        // nesting and its pin marker are otherwise only reachable by hand.
        if let group = projectStore.createGroup(projectID: project.id, name: "arka plan") {
            projectStore.moveSessions(
                [history.id], toGroup: group.id, inProject: project.id, at: -1
            )
        }
        if let pinned = projectStore.sessions(for: project.id)
            .first(where: { $0.provider == .terminal }) {
            projectStore.togglePin(pinned.id)
        }
    }

    /// Makes the demo project a repository with a GitHub remote.
    ///
    /// Without one the Issues area does not exist: whether the tab is offered
    /// is decided by the remotes on disk, not by the network, so a fixture that
    /// wants to show issues has to be a repository the way a real project is.
    static func seedFixtureRepository(projectRoot: URL) {
        for arguments in [
            ["init", "--quiet"],
            ["remote", "add", "origin", "https://github.com/uncoil/demo.git"],
        ] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git"] + arguments
            process.currentDirectoryURL = projectRoot
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// Issues for the demo project, without the network or a GitHub account.
    ///
    /// The store takes its fetcher as a value precisely so this is possible:
    /// everything downstream — sorting, the label filter, the hand-off to an
    /// agent — is the production path, and only the round trip is replaced.
    @MainActor
    func seedFixtureIssues(project: Project) {
        let store = IssueStores.store(projectID: project.id, projectRoot: project.rootPath)
        store.discoverSlugs = { _ in ["uncoil/demo"] }
        store.fetch = { _ in
            .success([
                GitHubIssue(
                    apiID: 1, number: 42,
                    title: "Sessions lose their scroll position when the window is resized",
                    body: "Steps: open a session with a long history, drag the window edge, and the terminal jumps to the bottom.\n\nExpected: the view stays where it was.",
                    author: "aylin", state: "open",
                    labels: [
                        GitHubIssue.Label(name: "bug", color: "d73a4a"),
                        GitHubIssue.Label(name: "terminal", color: "5319e7"),
                    ],
                    assignees: ["gkhntpbs"], commentCount: 3,
                    updatedAt: Date(timeIntervalSinceNow: -3600),
                    htmlURL: URL(string: "https://github.com/uncoil/demo/issues/42"),
                    repository: "uncoil/demo"
                ),
                GitHubIssue(
                    apiID: 2, number: 41,
                    title: "Add a keyboard shortcut for the command palette",
                    body: "Cmd-K, the way every other tool does it.",
                    author: "deniz", state: "open",
                    labels: [GitHubIssue.Label(name: "enhancement", color: "a2eeef")],
                    assignees: [], commentCount: 0,
                    updatedAt: Date(timeIntervalSinceNow: -86_400),
                    htmlURL: URL(string: "https://github.com/uncoil/demo/issues/41"),
                    repository: "uncoil/demo"
                ),
            ])
        }
        Task { await store.refresh() }
    }

    /// Two run configurations, so the Run area can be looked at.
    ///
    /// One of them actually runs — it prints a line a second and stays up —
    /// because a dev server that cannot be started is a card with only one of
    /// its two states reachable.
    static func seedFixtureRunConfigurations(projectRoot: URL) {
        let script = """
        #!/bin/sh
        echo "listening on http://localhost:5173"
        i=0
        while true; do
          i=$((i+1))
          echo "[dev] rebuilt in ${i}ms"
          sleep 1
        done
        """
        try? script.write(
            to: projectRoot.appendingPathComponent("dev-server.sh"),
            atomically: true, encoding: .utf8
        )
        try? RunConfigFile.save([
            RunConfiguration(
                id: "web-dev", name: "Web dev server", command: "sh dev-server.sh",
                // No ports: the fixture's script prints, it does not listen,
                // and a port nobody opens would leave the card "starting…"
                // forever.
                previewURL: "http://localhost:5173",
                isDefault: true, source: .detected, notes: "seeded by the demo fixture"
            ),
            RunConfiguration(
                id: "api", name: "API", command: "sh api-server.sh",
                ports: [8080], source: .user,
                notes: "there is no such script — this one is here to show a failure"
            ),
        ], projectRoot: projectRoot)
    }

    /// A suite that actually runs, and takes long enough to be watched.
    ///
    /// The Tests screen's other two fixtures are results without runs — enough
    /// to show what a finished suite looks like, and no use at all for the part
    /// that streams. This one prints XCTest's own line shape, one test at a
    /// time, so pressing Run shows the steps arriving.
    static func seedFixtureStreamingSuite(projectRoot: URL) {
        let script = """
        #!/bin/sh
        for name in testTheParserReadsFrontmatter testASleepingSessionWakes \
                    testTheQueueDrains testABranchChangeIsAnnounced \
                    testTheCacheSurvivesRestart testNothingIsLostOnCancel; do
          echo "Test Case 'StreamingTests.$name' started."
          sleep 1
          echo "Test Case 'StreamingTests.$name' passed (1.0 seconds)."
        done
        echo "Test Case 'StreamingTests.testTheOneThatBreaks' started."
        sleep 1
        echo "\(projectRoot.lastPathComponent)/Stream.swift:12: error: -[StreamingTests testTheOneThatBreaks] : XCTAssertEqual failed: (\"7\") is not equal to (\"8\")"
        echo "Test Case 'StreamingTests.testTheOneThatBreaks' failed (1.0 seconds)."
        exit 1
        """
        try? script.write(
            to: projectRoot.appendingPathComponent("stream-tests.sh"),
            atomically: true, encoding: .utf8
        )
    }

    /// Writes one small image into the demo project, so the Tests screen has a
    /// real artifact to open rather than a row pointing at nothing.
    ///
    /// Drawn rather than bundled: a fixture image shipped in the app would be
    /// weight every user carries for a screen only a UI test opens.
    static func seedFixtureScreenshot(projectRoot: URL) -> TestArtifact? {
        let directory = projectRoot.appendingPathComponent("build/screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent("smoke-01-home.png")
        let size = NSSize(width: 480, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor(calibratedRed: 0.47, green: 0.34, blue: 0.85, alpha: 1).setFill()
        NSRect(x: 24, y: 200, width: 300, height: 56).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        try? png.write(to: url, options: .atomic)
        return TestArtifact(
            path: url.path, name: url.lastPathComponent, kind: .image, modifiedAt: Date()
        )
    }

    /// Seeds one row per Attention Center source so the panel can be driven
    /// deterministically, without a real permission prompt or failing test.
    @MainActor
    func seedAttentionFixture(projectStore: ProjectStore, sessionStore: SessionStore) {
        guard attentionFixture,
              let project = projectStore.projects.first,
              let session = projectStore.sessions(for: project.id).first(where: {
                  $0.provider == .claude
              }) else { return }
        sessionStore.setStatus(
            .waitingForPermission, detail: "Bash(rm -rf build)", for: session.id
        )
        // One session per attention rule, so every mark is visible in one
        // launch: waiting for a reply, an unread finished turn on an idle
        // session, and a turn waiting on a background command.
        let waiting = Self.fixtureSession(
            "claude: needs a reply", provider: .claude, project: project, store: projectStore
        )
        sessionStore.setStatus(.waitingForInput, detail: "Which branch should I use?", for: waiting.id)
        let unread = Self.fixtureSession(
            "codex: unread result", provider: .codex, project: project, store: projectStore
        )
        sessionStore.setStatus(.idle, for: unread.id)
        sessionStore.recordEventOccurrence(.turnCompleted, for: unread.id)
        let background = Self.fixtureSession(
            "claude: background build", provider: .claude, project: project, store: projectStore
        )
        sessionStore.setStatus(.waitingForBackground, detail: "Waiting on: npm run build", for: background.id)
        AttentionStore.shared.report(
            kind: .testFailure,
            title: "\(project.name) › \(session.displayTitle)",
            detail: "3 tests failing",
            projectID: project.id,
            sessionID: session.id,
            id: "test:fixture"
        )
        AttentionRefresher.shared.refresh(
            projectStore: projectStore, sessionStore: sessionStore
        )
    }

    /// The fixture session with this title, created once.
    @MainActor
    private static func fixtureSession(
        _ title: String,
        provider: AgentProvider,
        project: Project,
        store: ProjectStore
    ) -> SessionRecord {
        if let existing = store.sessions(for: project.id).first(where: { $0.title == title }) {
            return existing
        }
        return store.createSession(projectID: project.id, provider: provider, accountID: nil, title: title)
    }

}

/// A usage snapshot for `-usage-fixture`, so the chip and its card can be
/// inspected without a subscription, a login, or the network.
///
/// Applied by `UsageStore` as it is built, not from a view. Seeding it from
/// `onAppear` cost a morning: mutating the store while the first window is
/// being assembled leaves the app running with no window at all — no crash, no
/// log, nothing to search for.
///
/// The account is deliberately in trouble. The state this whole feature exists
/// for is the one hardest to reach on purpose, and a picture of a healthy
/// account proves the least. The windows also disagree with one another — a
/// comfortable session, a tight week, an exhausted model — because "which limit
/// binds first" is the question the card answers, and a uniform fixture would
/// never show it being answered.
enum UsageFixture {
    static func snapshot(now: Date, provider: AgentProvider = .claude) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            identity: UsageIdentity(email: "you@example.com", plan: "Max", organization: nil),
            primaryWindow: UsageWindow(
                id: "fixture.session", title: "Session limit", usedPercent: 34,
                resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60), windowMinutes: 300
            ),
            secondaryWindow: UsageWindow(
                id: "fixture.week", title: "Weekly limit", usedPercent: 78,
                resetsAt: now.addingTimeInterval(3 * 86_400), windowMinutes: 10080
            ),
            extraWindows: [
                UsageWindow(
                    id: "fixture.opus", title: "Weekly limit · Opus", usedPercent: 92,
                    resetsAt: now.addingTimeInterval(3 * 86_400), modelID: "opus"
                ),
            ],
            credits: UsageCredits(balance: 12.5, currency: "USD", summary: nil),
            source: .claudeOAuthAPI,
            updatedAt: now.addingTimeInterval(-140)
        )
    }

    /// The default Claude account, stopped on the folder trust question.
    static func trustRequired(now: Date) -> UsageSnapshot {
        .unavailable(
            provider: .claude,
            reason: .workspaceTrustRequired,
            source: .claudeCLIProbe,
            updatedAt: now.addingTimeInterval(-40),
            error: "workspaceTrustRequired: fixture"
        )
    }

    static let key = UsageKey(provider: .claude, accountID: nil)
}

/// Animation helper honoring -disable-animations.
func uncoilAnimation(_ animation: Animation?) -> Animation? {
    LaunchConfig.shared.disableAnimations ? nil : animation
}
