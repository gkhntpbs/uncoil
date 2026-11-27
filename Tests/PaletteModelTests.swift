import XCTest
@testable import Uncoil

@MainActor
final class PaletteModelTests: XCTestCase {
    private func makeProject(_ name: String, path: String) -> Project {
        Project(name: name, rootPath: path)
    }

    private func baseContext(query: String,
                             projects: [Project],
                             sessions: [SessionRecord] = [],
                             statuses: [UUID: AgentSessionStatus] = [:],
                             currentProjectID: UUID? = nil,
                             currentSessionID: UUID? = nil,
                             files: [URL] = [],
                             artifacts: [URL] = [],
                             projectRoot: String? = nil) -> PaletteContext {
        PaletteContext(
            query: query, projects: projects, sessions: sessions, statuses: statuses,
            currentProjectID: currentProjectID, currentSessionID: currentSessionID,
            files: files, artifacts: artifacts, projectRoot: projectRoot,
            settingsPanes: [("theme", "Tema"), ("accounts", "Hesaplar")])
    }

    private func items(_ groups: [PaletteGroup]) -> [PaletteItem] {
        groups.flatMap(\.items)
    }

    func testCommandsBuiltFromProjects() {
        let project = makeProject("uncoil", path: "/tmp/uncoil")
        let groups = PaletteEngine.compute(baseContext(query: "new session claude", projects: [project]))
        let titles = items(groups).map(\.title)
        XCTAssertTrue(titles.contains { $0.contains("New Session: Claude") && $0.contains("uncoil") })
    }

    func testPresetCommandsListed() {
        var context = baseContext(query: "apply preset", projects: [])
        context.interfacePresets = InterfacePreset.builtIns.map {
            PaletteInterfacePreset(id: $0.id, name: $0.displayName)
        }
        let found = items(PaletteEngine.compute(context))
        for preset in InterfacePreset.builtIns {
            let item = found.first { $0.action == .applyInterfacePreset(preset.id) }
            XCTAssertNotNil(item, preset.id)
            XCTAssertEqual(item?.title, "Apply preset: \(preset.displayName)")
            XCTAssertEqual(item?.kind, .command)
        }
        XCTAssertFalse(found.contains { $0.action == .undoInterfacePreset }, "nothing to undo")

        context.query = "quiet"
        XCTAssertEqual(
            items(PaletteEngine.compute(context)).first { $0.kind == .command }?.action,
            .applyInterfacePreset(InterfacePreset.quietID)
        )

        context.query = "undo preset"
        context.undoableInterfacePreset = "Quiet (long-lived sessions)"
        XCTAssertTrue(items(PaletteEngine.compute(context)).contains { $0.action == .undoInterfacePreset })

        // The empty palette stays a launcher, not a preset list.
        context.query = ""
        XCTAssertFalse(items(PaletteEngine.compute(context)).contains {
            if case .applyInterfacePreset = $0.action { return true }
            return false
        })
    }

    func testGlobalCommandsAlwaysPresent() {
        let groups = PaletteEngine.compute(baseContext(query: "", projects: []))
        XCTAssertTrue(items(groups).contains { $0.action == .addProject })
        XCTAssertTrue(items(groups).contains { $0.action == .openExtensions })
    }

    /// Debug tools are searchable, not part of the empty launcher.
    func testRarelyUsedCommandsAppearWhenSearched() {
        let groups = PaletteEngine.compute(baseContext(query: ">", projects: []))
        XCTAssertTrue(items(groups).contains { $0.action == .createTestWorkspace })
        XCTAssertTrue(items(groups).contains { $0.action == .createDebugBundle })
        XCTAssertTrue(items(groups).contains { $0.action == .openExtensions })
    }

    func testSessionsRankedByAttention() {
        let project = makeProject("p", path: "/tmp/p")
        let idle = SessionRecord(projectID: project.id, provider: .claude, accountID: nil, title: "claude: idle one")
        let waiting = SessionRecord(projectID: project.id, provider: .claude, accountID: nil, title: "claude: waiting one")
        let statuses: [UUID: AgentSessionStatus] = [
            idle.id: .idle, waiting.id: .waitingForPermission,
        ]
        // Empty query: sessions sorted by rank, attention first.
        let groups = PaletteEngine.compute(baseContext(
            query: "", projects: [project], sessions: [idle, waiting], statuses: statuses))
        let sessionGroup = groups.first { $0.kind == .session }
        XCTAssertEqual(sessionGroup?.items.first?.action, .focusSession(waiting.id))
    }

    func testCommandsOnlyPrefixHidesProjects() {
        let project = makeProject("uncoil", path: "/tmp/uncoil")
        let groups = PaletteEngine.compute(baseContext(query: ">uncoil", projects: [project]))
        XCTAssertFalse(items(groups).contains { $0.action == .openProject(project.id) })
    }

    private func askActions(_ groups: [PaletteGroup]) -> [PaletteAction] {
        items(groups).compactMap { if case .ask = $0.action { return $0.action }; return nil }
    }

    func testAskOffersANewSessionPerProviderForAQuestion() {
        let project = makeProject("p", path: "/tmp/p")
        let groups = PaletteEngine.compute(baseContext(
            query: "bu ne işe yarar?", projects: [project], currentProjectID: project.id))
        XCTAssertEqual(askActions(groups), AgentProvider.agents.map {
            .ask(prompt: "bu ne işe yarar?", target: .newSession($0), projectID: project.id)
        }, "every agent gets an offer; the list is derived, not written out again")
    }

    /// A live session is the first thing the keyboard lands on: continuing a
    /// conversation is the common case, starting a thread is the deliberate one.
    func testLiveSessionsComeBeforeNewOnes() {
        let project = makeProject("p", path: "/tmp/p")
        let session = SessionRecord(
            projectID: project.id, provider: .claude, accountID: nil, title: "claude: earlier")
        let groups = PaletteEngine.compute(baseContext(
            query: "? nasıl", projects: [project], sessions: [session],
            currentProjectID: project.id))
        XCTAssertEqual(
            askActions(groups).first,
            .ask(prompt: "nasıl", target: .session(session.id), projectID: project.id))
    }

    /// A leading "?" is how a question is started before it is finished, so an
    /// empty one must not offer to send nothing.
    func testBareQuestionMarkOffersNothingToSend() {
        let project = makeProject("p", path: "/tmp/p")
        let groups = PaletteEngine.compute(baseContext(
            query: "?", projects: [project], currentProjectID: project.id))
        XCTAssertTrue(askActions(groups).isEmpty)
    }

    func testAskRequiresCurrentProject() {
        let project = makeProject("p", path: "/tmp/p")
        let groups = PaletteEngine.compute(baseContext(
            query: "soru: nasıl?", projects: [project], currentProjectID: nil))
        XCTAssertTrue(askActions(groups).isEmpty)
    }

    /// Asking takes the list over, so Enter can only mean "send to this agent".
    func testAskModeHidesEverythingElse() {
        let project = makeProject("p", path: "/tmp/p")
        let groups = PaletteEngine.compute(baseContext(
            query: "? nasıl", projects: [project], currentProjectID: project.id))
        XCTAssertEqual(Set(groups.map(\.kind)), [.ask])
    }

    func testFilesOnlyWhenSearching() {
        let project = makeProject("p", path: "/tmp/p")
        let file = URL(fileURLWithPath: "/tmp/p/README.md")
        let empty = PaletteEngine.compute(baseContext(
            query: "", projects: [project], files: [file], projectRoot: "/tmp/p"))
        XCTAssertNil(empty.first { $0.kind == .file })

        let searched = PaletteEngine.compute(baseContext(
            query: "readme", projects: [project], files: [file], projectRoot: "/tmp/p"))
        XCTAssertNotNil(searched.first { $0.kind == .file })
    }

    func testSettingsPanesMatchByTitle() {
        let groups = PaletteEngine.compute(baseContext(query: "tema", projects: []))
        XCTAssertTrue(items(groups).contains { $0.action == .openSettings("theme") })
    }

    // MARK: - File indexer

    func testFileIndexerSkipsExcludedDirs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-index-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("a".utf8).write(to: root.appendingPathComponent("keep.swift"))
        for dir in [".git", "node_modules", ".build", ".uncoil-worktrees", ".hidden"] {
            let d = root.appendingPathComponent(dir)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: d.appendingPathComponent("skip.txt"))
        }
        try Data("h".utf8).write(to: root.appendingPathComponent(".dotfile"))

        let indexed = FileIndexer.index(root: root)
        let names = indexed.map(\.lastPathComponent)
        XCTAssertTrue(names.contains("keep.swift"))
        XCTAssertFalse(names.contains("skip.txt"))
        XCTAssertFalse(names.contains(".dotfile"))
    }

    func testFileIndexerRespectsCap() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cap-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for i in 0..<20 {
            try Data("x".utf8).write(to: root.appendingPathComponent("f\(i).txt"))
        }
        XCTAssertEqual(FileIndexer.index(root: root, cap: 5).count, 5)
    }

    // MARK: - Model navigation

    func testModelNavigationWraps() {
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-store-\(UUID().uuidString)"))
        store.addProject(at: URL(fileURLWithPath: "/tmp/nav-project"))
        let sessions = SessionStore()
        let model = PaletteModel()
        model.configure(projectStore: store, sessionStore: sessions,
                        settingsPanes: [("theme", "Tema")])
        model.currentProjectID = store.projects.first?.id
        model.open()
        model.query = "new"
        model.recomputeNow()

        let count = model.flatItems.count
        XCTAssertGreaterThan(count, 0)
        model.selectedIndex = 0
        model.move(-1)
        XCTAssertEqual(model.selectedIndex, count - 1)
        model.move(1)
        XCTAssertEqual(model.selectedIndex, 0)
    }

    func testSelectionClampsWhenResultsShrink() {
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-clamp-\(UUID().uuidString)"))
        store.addProject(at: URL(fileURLWithPath: "/tmp/clamp-project"))
        let sessions = SessionStore()
        let model = PaletteModel()
        model.configure(projectStore: store, sessionStore: sessions,
                        settingsPanes: [("theme", "Tema")])
        model.currentProjectID = store.projects.first?.id
        model.open()

        // Broad query → several results; select a late row.
        model.query = "new"
        model.recomputeNow()
        let broadCount = model.flatItems.count
        XCTAssertGreaterThan(broadCount, 1)
        model.selectedIndex = broadCount - 1

        // Narrow query → fewer results; selection must clamp into range.
        model.query = "add a new project"
        model.recomputeNow()
        let narrowCount = model.flatItems.count
        XCTAssertGreaterThan(narrowCount, 0)
        XCTAssertLessThan(narrowCount, broadCount)
        XCTAssertLessThan(model.selectedIndex, narrowCount)
        XCTAssertGreaterThanOrEqual(model.selectedIndex, 0)
    }

    func testSelectionResetsToZeroWhenNoResults() {
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-empty-\(UUID().uuidString)"))
        store.addProject(at: URL(fileURLWithPath: "/tmp/empty-project"))
        let sessions = SessionStore()
        let model = PaletteModel()
        model.configure(projectStore: store, sessionStore: sessions, settingsPanes: [])
        model.currentProjectID = store.projects.first?.id
        model.open()
        model.query = "new"
        model.recomputeNow()
        model.selectedIndex = max(0, model.flatItems.count - 1)

        model.query = "zzzxqqqnomatch"
        model.recomputeNow()
        XCTAssertEqual(model.flatItems.count, 0)
        XCTAssertEqual(model.selectedIndex, 0)
    }

    func testResultsFullyReplaceWhenQueryChanges() {
        // Guards the contract the view relies on: after a query change the
        // result set is the fresh computation, with no rows lingering from the
        // previous query, and selectedItem resolves into the new set.
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-replace-\(UUID().uuidString)"))
        store.addProject(at: URL(fileURLWithPath: "/tmp/replace-project"))
        let sessions = SessionStore()
        let model = PaletteModel()
        model.configure(projectStore: store, sessionStore: sessions,
                        settingsPanes: [("theme", "Tema")])
        model.currentProjectID = store.projects.first?.id
        model.open()

        model.query = "add a new project"
        model.recomputeNow()
        let projeTitles = Set(model.flatItems.map(\.title))
        XCTAssertTrue(projeTitles.contains { $0.contains("Add a New Project") })

        model.query = "worktree"
        model.recomputeNow()
        let worktreeTitles = model.flatItems.map(\.title)
        // No stale "add project"-only rows survive.
        XCTAssertFalse(worktreeTitles.contains { $0.contains("Add a New Project") })
        XCTAssertTrue(worktreeTitles.contains { $0.contains("Worktree") })
        // Selection stays within the new set.
        XCTAssertNotNil(model.selectedItem)
        XCTAssertTrue(model.flatItems.contains { $0.id == model.selectedItem?.id })
    }

    func testExecuteSetsPendingActionAndCloses() {
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-exec-\(UUID().uuidString)"))
        let sessions = SessionStore()
        let model = PaletteModel()
        model.configure(projectStore: store, sessionStore: sessions, settingsPanes: [])
        model.open()
        model.query = "add a new project"
        model.recomputeNow()
        model.selectedIndex = model.flatItems.firstIndex { $0.action == .addProject } ?? 0
        model.executeSelected()
        XCTAssertFalse(model.isOpen)
        XCTAssertEqual(model.pendingAction, .addProject)
    }
}

/// With several projects open every one of them offers the same commands, so
/// the one the user is looking at was buried among the rest in store order:
/// "new terminal" meant scrolling past four other projects to reach the
/// obvious answer.
@MainActor
final class PaletteCurrentProjectTests: XCTestCase {
    private func context(
        query: String, projects: [Project], currentProjectID: UUID?
    ) -> PaletteContext {
        PaletteContext(
            query: query, projects: projects, sessions: [], statuses: [:],
            currentProjectID: currentProjectID, currentSessionID: nil,
            files: [], artifacts: [], projectRoot: nil,
            settingsPanes: []
        )
    }

    private func newTerminalTitles(_ groups: [PaletteGroup]) -> [String] {
        groups.flatMap(\.items)
            .filter { if case .newSession(_, .terminal) = $0.action { return true }; return false }
            .map(\.title)
    }

    func testTheCurrentProjectComesFirstInAnEmptyPalette() {
        let first = Project(name: "alpha", rootPath: "/tmp/alpha")
        let second = Project(name: "beta", rootPath: "/tmp/beta")
        let groups = PaletteEngine.compute(
            context(query: "", projects: [first, second], currentProjectID: second.id)
        )
        let titles = newTerminalTitles(groups)
        // Only assert the ordering between the two, not the whole palette: what
        // is being fixed is which project wins, not the list around it.
        if let a = titles.firstIndex(where: { $0.contains("alpha") }),
           let b = titles.firstIndex(where: { $0.contains("beta") }) {
            XCTAssertLessThan(b, a, "the current project should be reachable first")
        }
    }

    /// A query that matches both equally has to break the tie the same way,
    /// otherwise typing makes the ordering worse rather than better.
    func testTheCurrentProjectWinsTiesUnderAQuery() {
        let first = Project(name: "alpha", rootPath: "/tmp/alpha")
        let second = Project(name: "beta", rootPath: "/tmp/beta")
        let groups = PaletteEngine.compute(
            context(query: "New Session: Terminal", projects: [first, second],
                    currentProjectID: second.id)
        )
        let titles = newTerminalTitles(groups)
        if let a = titles.firstIndex(where: { $0.contains("alpha") }),
           let b = titles.firstIndex(where: { $0.contains("beta") }) {
            XCTAssertLessThan(b, a)
        }
    }

    /// With no current project nothing is promoted — the palette must not
    /// invent a favourite.
    func testNoProjectIsPromotedWithoutOne() {
        let first = Project(name: "alpha", rootPath: "/tmp/alpha")
        let second = Project(name: "beta", rootPath: "/tmp/beta")
        let groups = PaletteEngine.compute(
            context(query: "", projects: [first, second], currentProjectID: nil)
        )
        let ranks = groups.flatMap(\.items)
            .filter { if case .newSession = $0.action { return true }; return false }
            .map(\.rank)
        XCTAssertTrue(ranks.allSatisfy { $0 == 0 }, "\(ranks)")
    }
}
