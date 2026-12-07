import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The project screen's Tasks area.
///
/// `TODO.md` stays the source of truth: every change here is a byte-range patch
/// through `TodoEditor`, and external edits arrive through the watcher rather
/// than being overwritten.
struct ProjectTasksView: View {
    let project: Project
    @Binding var selection: MainSelection?

    @EnvironmentObject private var projectStore: ProjectStore
    /// Read, never observed. Statuses change several times a second while
    /// agents work, and observing them re-rendered the whole task list —
    /// hundreds of rows — on every hook event. This screen only consults the
    /// store when the user acts.
    private var sessionStore: SessionStore { AppServices.shared.sessionStore }
    @EnvironmentObject private var settings: SettingsStore
    // Observed rather than owned: the stores outlive this view so returning to
    // the Tasks screen shows the last scan instead of re-reading every file.
    @ObservedObject private var sources: TodoSourceStore
    @ObservedObject private var metadata: ProjectTaskMetadataStore
    @ObservedObject private var results: TaskResultStore
    @State private var watcher: TodoSourceWatcher?
    @State private var message: String?
    @State private var conflictTaskIDs: Set<String> = []
    /// Git state per source file, and the tracker that notices a conflict
    /// clearing so the file is reparsed instead of staying frozen.
    @State private var gitStatuses: [String: TaskFileGitStatus] = [:]
    @State private var conflictTracker = TaskConflictTracker()
    @State private var editingTaskID: String?
    @State private var editingText = ""
    /// Task awaiting a dispatch decision, with the document it came from.
    @State private var dispatchTarget: (task: ProjectTask, document: TaskDocument)?
    /// Plan the orchestrator proposes, shown before anything is dispatched.
    @State private var orchestratorPlan: OrchestratorPlan?
    /// Task whose merge screen is open. Merging never happens without it.
    @State private var mergeTarget: ProjectTask?
    /// Task whose quick-commit sheet is open, and the repo it commits into.
    @State private var commitTarget: (task: ProjectTask, repoRoot: String)?
    @State private var isCreatingTask = false
    /// What the search field holds, before it is allowed to filter anything.
    ///
    /// Filtering fuzzy-scores every task in the project and re-lays out the
    /// whole screen, and it used to do both on every keystroke. The field stays
    /// immediate; the work it causes waits for a pause in the typing.
    @State private var queryDraft = ""
    /// Board column a card is currently hovering over.
    @State private var targetedColumn: String?
    /// Diffs of the patches this screen wrote, newest per task, so "Show Diff"
    /// shows what actually changed rather than a list of touched files.
    @State private var writtenDiffs: [String: String] = [:]
    @State private var diffPreview: (task: ProjectTask, diff: String)?
    /// An edit that could not be applied because the file changed inside the
    /// task's own block. The user decides what happens to it.
    @State private var staleEdit: (task: ProjectTask, detail: String, attempted: String)?

    init(project: Project, selection: Binding<MainSelection?>) {
        self.project = project
        _selection = selection
        _sources = ObservedObject(wrappedValue: ProjectTaskStores.sources(
            projectID: project.id, projectRoot: project.rootPath
        ))
        _metadata = ObservedObject(wrappedValue: ProjectTaskStores.metadata(projectID: project.id))
        _results = ObservedObject(wrappedValue: ProjectTaskStores.results(projectID: project.id))
    }

    private var preferences: ProjectTaskViewPreferences { metadata.preferences }

    /// Tasks for the selected source, or every source when aggregating.
    private var visibleTasks: [ProjectTask] {
        guard let path = preferences.selectedSourcePath else { return sources.allTasks }
        return sources.document(for: path)?.tasks ?? []
    }

    private var selectedDocuments: [TaskDocument] {
        if let path = preferences.selectedSourcePath {
            return sources.document(for: path).map { [$0] } ?? []
        }
        return sources.sources.compactMap { sources.document(for: $0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            if let message {
                banner(message)
            }
            if sources.sources.isEmpty {
                // Before the first scan finishes there is nothing to say yet;
                // "not found" belongs only to a scan that actually came back empty.
                if !sources.hasLoadedOnce {
                    // The shape of what is coming — a list of tasks — instead of
                    // a spinner that says only that something is happening.
                    VStack(alignment: .leading, spacing: 14) {
                        SkeletonBlock(width: 180, height: 13)
                        SkeletonListRows(count: 5)
                    }
                    .padding(16)
                    .panel()
                    .accessibilityIdentifier("tasks.loading")
                } else {
                    emptyState
                }
            } else {
                switch preferences.mode {
                case .document: documentView
                case .list: listView
                case .kanban: kanbanView
                case .sessions: sessionsView
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tasks.container")
        .task(id: project.id) {
            // The store survives this view, so a return does not have to rescan:
            // the watcher reports real edits, and a stale scan is only rebuilt
            // once the freshness window has passed.
            if ProjectPageFreshness.needsRefresh(loadedAt: sources.lastRefreshAt) {
                await refreshNow()
            }
            let watcher = TodoSourceWatcher { refresh() }
            watcher.start(
                paths: sources.sources.map(\.path) + [project.rootPath],
                subtreeRoot: project.rootPath
            )
            self.watcher = watcher
        }
        .onDisappear { watcher?.stop() }
        .task(id: queryDraft) {
            guard queryDraft != preferences.filter.query else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            metadata.preferences.filter.query = queryDraft
        }
        // A query restored from preferences, or cleared from elsewhere, has to
        // reach the field too — otherwise the two drift apart.
        .onChange(of: preferences.filter.query) { _, query in
            if query != queryDraft { queryDraft = query }
        }
        .onAppear { queryDraft = preferences.filter.query }
        .sheet(
            isPresented: Binding(
                get: { orchestratorPlan != nil },
                set: { if !$0 { orchestratorPlan = nil } }
            )
        ) {
            if let plan = orchestratorPlan {
                TaskOrchestratorSheet(
                    plan: plan,
                    tasks: visibleTasks.filter { !$0.isDone },
                    onStart: { tasks, provider, launch, autoStart in
                        orchestratorPlan = nil
                        startPlanned(tasks, provider: provider, launch: launch, autoStart: autoStart)
                    },
                    onCancel: { orchestratorPlan = nil }
                )
                .environmentObject(settings)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { staleEdit != nil },
                set: { if !$0 { staleEdit = nil } }
            )
        ) {
            if let stale = staleEdit {
                TaskStaleEditSheet(
                    taskText: stale.task.text,
                    detail: stale.detail,
                    onChoose: { choice in resolveStaleEdit(stale, choice: choice) }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { diffPreview != nil },
                set: { if !$0 { diffPreview = nil } }
            )
        ) {
            if let preview = diffPreview {
                TaskDiffSheet(
                    taskText: preview.task.text,
                    diff: preview.diff,
                    onClose: { diffPreview = nil }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { mergeTarget != nil },
                set: { if !$0 { mergeTarget = nil } }
            )
        ) {
            if let task = mergeTarget {
                TaskMergeSheet(
                    task: task,
                    project: project,
                    worktreePath: metadata.assignments(for: task.id)
                        .compactMap(\.worktreePath).first,
                    results: results,
                    onFinished: { note in
                        mergeTarget = nil
                        message = note + completeAfterMerge(task)
                        refresh()
                    },
                    onCancel: { mergeTarget = nil }
                )
            }
        }
        .sheet(isPresented: $isCreatingTask) {
            TaskCreateSheet(
                documents: selectedDocuments,
                displayName: { document in
                    TaskSourceLabel.displayPath(
                        forSourcePath: document.path,
                        knownSources: sources.sources,
                        projectRoot: project.rootPath
                    )
                },
                onCreate: { document, headingPath, text in
                    isCreatingTask = false
                    createTask(text, under: headingPath, in: document)
                },
                onCancel: { isCreatingTask = false }
            )
        }
        .sheet(
            isPresented: Binding(
                get: { commitTarget != nil },
                set: { if !$0 { commitTarget = nil } }
            )
        ) {
            if let target = commitTarget {
                TaskCommitSheet(
                    task: target.task,
                    repoRoot: target.repoRoot,
                    onDone: { note in
                        commitTarget = nil
                        message = note
                    },
                    onCancel: { commitTarget = nil }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { dispatchTarget != nil },
                set: { if !$0 { dispatchTarget = nil } }
            )
        ) {
            if let target = dispatchTarget {
                TaskDispatchSheet(
                    task: target.task,
                    document: target.document,
                    project: project,
                    onSend: { request in
                        dispatchTarget = nil
                        dispatch(request, task: target.task, document: target.document)
                    },
                    onCancel: { dispatchTarget = nil }
                )
                .environmentObject(projectStore)
                .environmentObject(sessionStore)
                .environmentObject(settings)
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("", selection: Binding(
                    get: { preferences.mode },
                    set: { metadata.preferences.mode = $0; metadata.savePreferences() }
                )) {
                    ForEach(ProjectTaskViewPreferences.Mode.displayOrder) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("tasks.modePicker")

                Menu {
                    Button("All Sources (Aggregate)") {
                        metadata.preferences.selectedSourcePath = nil
                        metadata.savePreferences()
                    }
                    Divider()
                    ForEach(sources.sources) { source in
                        Button(sourceLabel(source)) {
                            metadata.preferences.selectedSourcePath = source.path
                            metadata.savePreferences()
                        }
                    }
                } label: {
                    Text(
                        preferences.selectedSourcePath
                            .flatMap { path in sources.sources.first { $0.path == path } }
                            .map(\.displayPath) ?? "All sources"
                    )
                    .font(Theme.mono(.body, .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("tasks.sourcePicker")

                Spacer()

                Text("\(visibleTasks.filter { !$0.isDone }.count) open / \(visibleTasks.count)")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)

                Button {
                    isCreatingTask = true
                } label: {
                    HStack(spacing: 5) {
                        TablerIcon(name: "plus", size: 12, color: Theme.text)
                        Text("New task")
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.text)
                    }
                }
                .buttonStyle(.plain)
                .disabled(selectedDocuments.isEmpty)
                .help("Add a new task line to the TODO file")
                .accessibilityIdentifier("tasks.newTask")

                Button {
                    previewOrchestratorPlan()
                } label: {
                    HStack(spacing: 5) {
                        TablerIcon(name: "sitemap", size: 12, color: Theme.highlight)
                        Text("Start tasks…")
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.highlight)
                    }
                }
                .buttonStyle(.plain)
                .help("Pick the open tasks, pick an agent, start them together")
                .accessibilityIdentifier("tasks.runOrchestrator")

                Button {
                    refresh()
                } label: {
                    TablerIcon(name: "refresh", size: 12, color: Theme.textDim)
                }
                .buttonStyle(.plain)
                .help("Rescan sources")
                .accessibilityIdentifier("tasks.refresh")
            }

            sourceStatusStrip
        }
    }

    private func sourceLabel(_ source: ProjectTaskSource) -> String {
        let status = sources.status(for: source.path)
        return status.isMissing
            ? "\(source.displayPath) — \(status.label)"
            : "\(source.displayPath) (\(source.openTaskCount)/\(source.taskCount))"
    }

    /// Git state, last change and any parser or conflict warnings for the
    /// selected sources.
    private var sourceStatusStrip: some View {
        let shown = preferences.selectedSourcePath
            .flatMap { path in sources.sources.filter { $0.path == path } }
            ?? sources.sources
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { source in
                HStack(spacing: 8) {
                    TablerIcon(
                        name: sources.status(for: source.path).isMissing ? "file-off" : "file-text",
                        size: 11,
                        color: sources.status(for: source.path).isMissing ? Theme.danger : Theme.textDim
                    )
                    Text(source.displayPath)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.text)
                    if sources.status(for: source.path).isMissing {
                        Text(sources.status(for: source.path).label)
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(Theme.danger)
                    }
                    if let change = sources.lastChanges[source.path] {
                        Text(changeLabel(change))
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textFaint)
                    }
                    Text("changed \(RelativeClock.short(since: source.lastReadAt))")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                    if let status = gitStatuses[source.path] {
                        Text(status.label.lowercased())
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(status.isEditable ? Theme.textFaint : Theme.warn)
                            .accessibilityIdentifier("tasks.git.\(source.displayPath)")
                    }
                    if conflictTaskIDs.contains(where: { id in
                        sources.document(for: source.path)?.task(id: id) != nil
                    }) {
                        Text("conflict — the file is read-only")
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(Theme.warn)
                    }
                    Spacer()
                }
                if let status = gitStatuses[source.path], !status.conflicts.isEmpty {
                    conflictStrip(source: source, regions: status.conflicts)
                }
            }
        }
    }

    /// Where the conflict is, and the two ways out: the editor, or a terminal in
    /// the project to run the merge tool.
    private func conflictStrip(
        source: ProjectTaskSource,
        regions: [TaskFileGitStatus.ConflictRegion]
    ) -> some View {
        HStack(spacing: 8) {
            TablerIcon(name: "git-merge", size: 11, color: Theme.warn)
            Text(
                regions
                    .prefix(3)
                    .map { "\($0.startLine)–\($0.endLine) (\($0.ourLabel)/\($0.theirLabel))" }
                    .joined(separator: ", ")
                    + (regions.count > 3 ? " +\(regions.count - 3)" : "")
            )
            .font(Theme.mono(.micro))
            .foregroundStyle(Theme.warn)
            Button("Open in Editor") {
                settings.preferredEditor.open(URL(fileURLWithPath: source.path))
                message = String(localized: "\(source.displayPath):\(regions.first?.startLine ?? 1)")
            }
            .buttonStyle(.plain)
            .font(Theme.mono(.micro, .semibold))
            .foregroundStyle(Theme.highlight)
            .accessibilityIdentifier("tasks.conflict.open")
            Spacer()
        }
        .padding(.leading, 19)
    }

    private func changeLabel(_ change: TodoSourceChange) -> String {
        switch change {
        case .added: String(localized: "added")
        case .unchanged: String(localized: "unchanged")
        case .checkboxesChanged(let ids): String(localized: "\(ids.count) checkbox")
        case .structureChanged: String(localized: "the layout changed")
        case .missing: String(localized: "lost")
        case .restored: String(localized: "restored")
        case .moved(let from):
            String(localized: "moved: \(URL(fileURLWithPath: from).lastPathComponent)")
        }
    }

    private func banner(_ text: String) -> some View {
        HStack(spacing: 8) {
            TablerIcon(name: "info-circle", size: 12, color: Theme.highlight)
            Text(text)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textDim)
            Spacer()
            Button {
                message = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.textFaint)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .accessibilityIdentifier("tasks.message")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            TablerIcon(name: "list-check", size: 22, color: Theme.textFaint)
            Text("No TODO.md found in this project")
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textFaint)
            Text("Add a TODO.md to the root or a subfolder and it shows up here.")
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
        .panel()
        .accessibilityIdentifier("tasks.empty")
    }

    // MARK: - Document view

    private var documentView: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(selectedDocuments, id: \.path) { document in
                VStack(alignment: .leading, spacing: 6) {
                    if selectedDocuments.count > 1 {
                        Text(
                            sources.sources.first { $0.path == document.path }?.displayPath
                                ?? document.path
                        )
                        .font(Theme.mono(.body, .semibold))
                        .foregroundStyle(Theme.textDim)
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(documentRows(document), id: \.id) { row in
                            switch row.kind {
                            case .heading(let level, let text):
                                Text(text)
                                    .font(Theme.mono(level <= 1 ? 13 : 11.5, .semibold))
                                    .foregroundStyle(Theme.text)
                                    .padding(.leading, CGFloat(max(0, level - 1)) * 10)
                                    .padding(.top, 10)
                                    .padding(.bottom, 3)
                                    .padding(.horizontal, 12)
                            case .task(let task):
                                taskRow(task, in: document)
                            }
                        }
                    }
                    .panel()
                }
            }
        }
    }

    private struct DocumentRow: Identifiable {
        enum Kind {
            case heading(level: Int, text: String)
            case task(ProjectTask)
        }

        let id: String
        let kind: Kind
    }

    /// Headings and tasks in the file's own order.
    ///
    /// Cached against the file's own content hash: the interleave is a sort
    /// over every heading and every task, and it was redone on every redraw of
    /// a screen that redraws for anything.
    private static let rowCache = NSCache<NSString, RowBox>()

    private final class RowBox {
        let rows: [DocumentRow]
        fileprivate init(_ rows: [DocumentRow]) { self.rows = rows }
    }

    private func documentRows(_ document: TaskDocument) -> [DocumentRow] {
        let key = "\(document.path)#\(document.contentHash)" as NSString
        if let cached = Self.rowCache.object(forKey: key) { return cached.rows }
        let rows = Self.buildRows(document)
        Self.rowCache.setObject(RowBox(rows), forKey: key)
        return rows
    }

    private static func buildRows(_ document: TaskDocument) -> [DocumentRow] {
        var rows: [(startByte: Int, row: DocumentRow)] = []
        for heading in document.headings {
            rows.append((
                heading.range.startByte,
                DocumentRow(
                    id: "h-\(document.path)-\(heading.range.startByte)",
                    kind: .heading(level: heading.level, text: heading.text)
                )
            ))
        }
        for task in document.tasks {
            rows.append((
                task.blockRange.startByte,
                DocumentRow(id: task.id, kind: .task(task))
            ))
        }
        return rows.sorted { $0.startByte < $1.startByte }.map(\.row)
    }

    private func taskRow(_ task: ProjectTask, in document: TaskDocument) -> some View {
        let isExpanded = preferences.expandedTaskIDs.contains(task.id)
        let hasBody = hasBody(task)
        let state = metadata.executionState(for: task.id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    toggle(task, in: document)
                } label: {
                    Image(systemName: task.isDone ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12))
                        .foregroundStyle(task.isDone ? Theme.ok : Theme.textFaint)
                }
                .buttonStyle(.plain)
                .disabled(conflictTaskIDs.contains(task.id))
                .accessibilityIdentifier("tasks.toggle.\(task.id)")

                if editingTaskID == task.id {
                    TextField("", text: $editingText, onCommit: { commitRename(task, in: document) })
                        .textFieldStyle(.plain)
                        .font(Theme.mono(.body))
                        .foregroundStyle(Theme.text)
                        .accessibilityIdentifier("tasks.rename.\(task.id)")
                } else {
                    Text(task.displayText)
                        .font(Theme.mono(.body))
                        .foregroundStyle(task.isDone ? Theme.textDim : Theme.text)
                        .strikethrough(task.isDone, color: Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture(count: 2) {
                            editingTaskID = task.id
                            editingText = task.text
                        }
                }

                if state != .unassigned {
                    StatusBadge(
                        text: state.label,
                        level: state.needsAttention ? .warning : .accent(Theme.highlight)
                    )
                }

                Spacer(minLength: 4)

                if hasBody {
                    Button {
                        toggleExpansion(task)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tasks.expand.\(task.id)")
                }

                Button {
                    revealSource(task)
                } label: {
                    TablerIcon(name: "external-link", size: 11, color: Theme.textFaint)
                }
                .buttonStyle(.plain)
                .help("Open source line: \(task.lineRange.startLine)")
                .accessibilityIdentifier("tasks.reveal.\(task.id)")
            }
            .padding(.leading, CGFloat(task.depth) * 16)

            if isExpanded, hasBody {
                taskBody(task)
                    .padding(.leading, CGFloat(task.depth) * 16 + 20)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    // MARK: - List view

    private var listView: some View {
        VStack(alignment: .leading, spacing: 10) {
            filterBar
            let filtered = preferences.filter.apply(
                to: visibleTasks, assignments: metadata.assignmentsByTask
            )
            if filtered.isEmpty {
                EmptyTaskList(isFiltered: preferences.filter.isActive)
            } else if preferences.selectedSourcePath == nil, sources.sources.count > 1 {
                // Every file is a TODO.md, so the aggregate list is split by
                // file: one panel per source, titled with its path from the
                // project root, in the same order as the source picker.
                ForEach(groupedBySource(filtered), id: \.path) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            TablerIcon(name: "file-text", size: 12, color: Theme.textDim)
                            Text(group.displayPath)
                                .font(Theme.mono(.body, .semibold))
                                .foregroundStyle(Theme.textDim)
                            Text("\(group.tasks.filter { !$0.isDone }.count)/\(group.tasks.count)")
                                .font(Theme.mono(.small))
                                .foregroundStyle(Theme.textFaint)
                            Spacer()
                            Button("Show only this file") {
                                metadata.preferences.selectedSourcePath = group.path
                                metadata.savePreferences()
                            }
                            .buttonStyle(.plain)
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                        }
                        taskPanel(group.tasks)
                    }
                    .accessibilityIdentifier("tasks.list.group")
                }
            } else {
                taskPanel(filtered)
            }
        }
    }

    private func taskPanel(_ tasks: [ProjectTask]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                listRow(task)
                if index != tasks.count - 1 {
                    Divider().overlay(Theme.border)
                }
            }
        }
        .panel()
    }

    private struct SourceGroup {
        let path: String
        let displayPath: String
        let tasks: [ProjectTask]
    }

    private func groupedBySource(_ tasks: [ProjectTask]) -> [SourceGroup] {
        let byPath = Dictionary(grouping: tasks, by: \.sourcePath)
        return sources.sources.compactMap { source in
            guard let tasks = byPath[source.path], !tasks.isEmpty else { return nil }
            return SourceGroup(path: source.path, displayPath: source.displayPath, tasks: tasks)
        }
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TablerIcon(name: "search", size: 12, color: Theme.textFaint)
                TextField("Search tasks…", text: $queryDraft)
                .textFieldStyle(.plain)
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.text)
                .onSubmit { metadata.savePreferences() }
                .accessibilityIdentifier("tasks.search")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .panel(radius: Theme.Radius.chip)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TaskFilter.Status.allCases) { status in
                        let isOn = preferences.filter.status == status
                        Button {
                            metadata.preferences.filter.status = status
                            metadata.savePreferences()
                        } label: {
                            Text(status.title)
                                .font(Theme.mono(.small, isOn ? .semibold : .regular))
                                .foregroundStyle(isOn ? Theme.bg : Theme.textDim)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    isOn ? Theme.highlight : Theme.panel,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("tasks.filter.\(status.rawValue)")
                    }
                }
            }
        }
    }

    /// A project can hold several task files, all of them named `TODO.md`, so a
    /// task is named by its path from the project root rather than by its file
    /// name — otherwise every row reads the same.
    private func sourceDisplayPath(of task: ProjectTask) -> String {
        TaskSourceLabel.displayPath(
            forSourcePath: task.sourcePath,
            knownSources: sources.sources,
            projectRoot: project.rootPath
        )
    }

    private func sourceLabel(of task: ProjectTask) -> String {
        TaskSourceLabel.short(displayPath: sourceDisplayPath(of: task))
    }

    private func listRow(_ task: ProjectTask) -> some View {
        let state = metadata.executionState(for: task.id)
        let assignments = metadata.assignments(for: task.id)
        let isExpanded = preferences.expandedTaskIDs.contains(task.id)
        let hasBody = hasBody(task)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 9) {
            Image(systemName: task.isDone ? "checkmark.square.fill" : "square")
                .font(.system(size: 11))
                .foregroundStyle(task.isDone ? Theme.ok : Theme.textFaint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.displayText)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(task.headingPath.joined(separator: " › "))
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                    Text(sourceLabel(of: task))
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                    if state != .unassigned {
                        Text(state.label)
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(state.needsAttention ? Theme.warn : Theme.highlight)
                    }
                    if assignments.contains(where: \.needsRelinking) {
                        Text("Needs relinking")
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            Spacer()
            ForEach(assignments) { assignment in
                Button {
                    selection = .session(assignment.sessionID)
                } label: {
                    Text(assignment.role.label)
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.highlight)
                }
                .buttonStyle(.plain)
            }
            // Starting a task must not require finding the context menu: the
            // play button says which agent it will use before it is clicked.
            if !task.isDone, assignments.isEmpty {
                Menu {
                    ForEach(settings.offeredAgents, id: \.self) { provider in
                        Button("Start With \(provider.displayName)") {
                            sendToAgent(task, role: .implementer, reuseSession: false, provider: provider)
                        }
                    }
                    Button("Send with Details…") { dispatchTarget = (task, documentFor(task)) }
                } label: {
                    HStack(spacing: 4) {
                        TablerIcon(name: "player-play", size: 10, color: Theme.highlight)
                        Text("Start")
                            .font(Theme.mono(.micro, .medium))
                            .foregroundStyle(Theme.highlight)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("tasks.row.start.\(task.id)")
            }
            if hasBody {
                Button {
                    toggleExpansion(task)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                        .foregroundStyle(Theme.textFaint)
                }
                .buttonStyle(.plain)
                .help("Show the rest of this task")
                .accessibilityIdentifier("tasks.row.expand.\(task.id)")
            }
            }
            if isExpanded, hasBody {
                taskBody(task)
                    .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contextMenu { cardActions(task, in: documentFor(task)) }
        .accessibilityIdentifier("tasks.row.\(task.id)")
    }

    /// Everything a task says after its first line.
    ///
    /// A task written across several lines is one task, and the lines after the
    /// first are usually where the actual instruction is. They were reachable
    /// only in the document view, only behind a chevron — so most of what a
    /// task said simply did not appear.
    private func taskBody(_ task: ProjectTask) -> some View {
        Text(task.body)
            .font(Theme.mono(.small))
            .foregroundStyle(Theme.textDim)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Whether the task says anything beyond its own sentence. The lines that
    /// are only the sentence wrapped are drawn as the sentence, so they are not
    /// something to expand.
    private func hasBody(_ task: ProjectTask) -> Bool {
        !task.body.isEmpty
    }

    private func toggleExpansion(_ task: ProjectTask) {
        var expanded = preferences.expandedTaskIDs
        if expanded.contains(task.id) { expanded.remove(task.id) } else { expanded.insert(task.id) }
        metadata.preferences.expandedTaskIDs = expanded
        metadata.savePreferences()
    }

    /// The document a task belongs to, needed by actions that patch the file.
    private func documentFor(_ task: ProjectTask) -> TaskDocument {
        sources.document(for: task.sourcePath)
            ?? TodoParser.parse("", path: task.sourcePath)
    }

    // MARK: - Kanban view

    private var kanbanView: some View {
        let document = selectedDocuments.first
        return VStack(alignment: .leading, spacing: 8) {
            if selectedDocuments.count != 1 {
                Text("Kanban works on a single source; pick a TODO.md above.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
            }
            if let document {
                let columns = TaskBoardMapping.columns(
                    for: document,
                    overrides: preferences.headingOverrides,
                    columnOrder: preferences.columnOrder
                )
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(columns) { column in
                            kanbanColumn(column, in: document)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .uncoilScrollers()
            }
        }
    }

    private func kanbanColumn(
        _ column: TaskBoardMapping.Column,
        in document: TaskDocument
    ) -> some View {
        let tasks = TaskBoardMapping.tasks(in: column, of: document)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(column.title)
                    .font(Theme.mono(.body, .semibold))
                    .foregroundStyle(Theme.text)
                Text("\(tasks.count)")
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                if column.isCustom {
                    Menu {
                        ForEach(TaskBoardMapping.Lane.allCases) { lane in
                            Button(lane.title) {
                                metadata.preferences.headingOverrides[column.heading] = lane
                                metadata.savePreferences()
                            }
                        }
                    } label: {
                        TablerIcon(name: "settings", size: 10, color: Theme.textFaint)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Map this heading to a board state")
                }
            }
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(tasks) { task in
                    kanbanCard(task, in: document)
                }
            }
            if tasks.isEmpty {
                Text("empty")
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 240, alignment: .topLeading)
        .padding(10)
        .panel()
        // Which column is about to take the card, before the write happens:
        // the drop used to be silent until the file had already changed.
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel)
                .strokeBorder(
                    targetedColumn == column.heading ? Theme.highlight : .clear,
                    lineWidth: 1.5
                )
        )
        .onDrop(
            of: [.text],
            isTargeted: Binding(
                get: { targetedColumn == column.heading },
                set: { targetedColumn = $0 ? column.heading : nil }
            )
        ) { providers in
            targetedColumn = nil
            return handleDrop(providers, to: column, in: document)
        }
        .accessibilityIdentifier("tasks.column.\(column.heading)")
    }

    private func kanbanCard(_ task: ProjectTask, in document: TaskDocument) -> some View {
        let state = metadata.executionState(for: task.id)
        let assignments = metadata.assignments(for: task.id)
        let children = task.childIDs.compactMap { document.task(id: $0) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: task.isDone ? "checkmark.square.fill" : "square")
                    .font(.system(size: 10))
                    .foregroundStyle(task.isDone ? Theme.ok : Theme.textFaint)
                Text(task.displayText)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.text)
                    .lineLimit(3)
            }
            if !children.isEmpty {
                ForEach(children) { child in
                    HStack(spacing: 5) {
                        Image(systemName: child.isDone ? "checkmark" : "circle")
                            .font(.system(size: 7))
                            .foregroundStyle(child.isDone ? Theme.ok : Theme.textFaint)
                        Text(child.displayText)
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textDim)
                            .lineLimit(1)
                    }
                    .padding(.leading, 12)
                }
            }
            HStack(spacing: 6) {
                Text(sourceLabel(of: task))
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
                if state != .unassigned {
                    Text(state.label)
                        .font(Theme.mono(.micro, .semibold))
                        .foregroundStyle(state.needsAttention ? Theme.warn : Theme.highlight)
                }
                if !assignments.isEmpty {
                    Text("\(assignments.count) session")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.highlight)
                }
                if gitTouched(task) {
                    TablerIcon(name: "git-commit", size: 9, color: Theme.warn)
                }
                resultChips(task)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Theme.panelActive, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        .onDrag { NSItemProvider(object: task.id as NSString) }
        .contextMenu { cardActions(task, in: document) }
        .accessibilityIdentifier("tasks.card.\(task.id)")
    }

    /// Test verdict and review state for a task, as small chips.
    @ViewBuilder
    private func resultChips(_ task: ProjectTask) -> some View {
        if let test = results.latestTest(for: task.id) {
            HStack(spacing: 3) {
                TablerIcon(
                    name: test.passed ? "flask" : "flask-off",
                    size: 9,
                    color: test.passed ? Theme.ok : Theme.danger
                )
                Text(test.summary)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(test.passed ? Theme.ok : Theme.danger)
                    .lineLimit(1)
            }
            .accessibilityIdentifier("tasks.test.\(task.id)")
        }
        if let review = results.latestReview(for: task.id) {
            StatusBadge(
                text: review.verdict.label,
                level: review.verdict == .changesRequested ? .warning : .success
            )
            .accessibilityIdentifier("tasks.review.\(task.id)")
        }
    }

    /// Whether the task's source file has uncommitted changes — a cheap "this
    /// area is being worked on" hint rather than a per-task diff.
    private func gitTouched(_ task: ProjectTask) -> Bool {
        gitChangedPaths.contains { task.sourcePath.hasSuffix($0) }
    }

    @State private var gitChangedPaths: [String] = []

    // MARK: - Sessions view

    private var sessionsView: some View {
        let grouped = Dictionary(grouping: metadata.document.assignments, by: \.sessionID)
        return LazyVStack(alignment: .leading, spacing: 12) {
            if grouped.isEmpty {
                Text("No session has been assigned to a task yet.")
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.textFaint)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .panel()
            }
            ForEach(grouped.keys.sorted(), id: \.self) { sessionID in
                let assignments = grouped[sessionID] ?? []
                let record = projectStore.sessions.first { $0.id == sessionID }
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        selection = .session(sessionID)
                    } label: {
                        HStack(spacing: 8) {
                            if let record {
                                ProviderMark(provider: record.provider, size: 11)
                            }
                            Text(record?.displayTitle ?? String(sessionID.uuidString.prefix(8)))
                                .font(Theme.mono(.body, .semibold))
                                .foregroundStyle(Theme.text)
                            Text("\(assignments.count) tasks")
                                .font(Theme.mono(.micro))
                                .foregroundStyle(Theme.textFaint)
                            Spacer()
                            TablerIcon(name: "arrow-right", size: 11, color: Theme.textFaint)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tasks.session.\(sessionID.uuidString)")

                    ForEach(assignments) { assignment in
                        Divider().overlay(Theme.border)
                        HStack(spacing: 8) {
                            Text(assignment.role.label)
                                .font(Theme.mono(.micro, .semibold))
                                .foregroundStyle(Theme.highlight)
                                .frame(width: 70, alignment: .leading)
                            Text(taskText(assignment))
                                .font(Theme.mono(.small))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Spacer()
                            Text(assignment.state.label)
                                .font(Theme.mono(.micro, .semibold))
                                .foregroundStyle(
                                    assignment.state.needsAttention ? Theme.warn : Theme.textDim
                                )
                            if assignment.needsRelinking {
                                Text("Needs relinking")
                                    .font(Theme.mono(.micro, .semibold))
                                    .foregroundStyle(Theme.danger)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                    }
                }
                .panel()
            }
        }
    }

    private func taskText(_ assignment: TaskSessionAssignment) -> String {
        sources.document(for: assignment.sourcePath)?
            .task(id: assignment.taskID)?.text
            ?? "task not found"
    }


    // MARK: - Card actions

    /// The actions a task offers, in one place so the list row and the kanban
    /// card cannot drift apart.
    @ViewBuilder
    private func cardActions(_ task: ProjectTask, in document: TaskDocument) -> some View {
        Button("Send to Agent…") { dispatchTarget = (task, document) }
        Button("Start with \(settings.defaultProvider.displayName) (Quick)") {
            sendToAgent(task, role: .implementer, reuseSession: true)
        }
        Menu("Start in a new session") {
            ForEach(settings.offeredAgents, id: \.self) { provider in
                Button(provider.displayName) {
                    sendToAgent(task, role: .implementer, reuseSession: false, provider: provider)
                }
            }
        }
        Menu("Assign Existing Session") {
            let candidates = projectStore.sessions(for: project.id)
            if candidates.isEmpty {
                Text("No session")
            }
            ForEach(candidates) { record in
                Menu(record.displayTitle) {
                    ForEach(TaskAgentRole.allCases) { role in
                        Button(role.label) {
                            metadata.assign(
                                taskID: task.id, sourcePath: task.sourcePath,
                                sessionID: record.id, role: role,
                                fingerprint: task.fingerprint
                            )
                        }
                    }
                }
            }
        }
        let assignments = metadata.assignments(for: task.id)
        if !assignments.isEmpty {
            Menu("Open Session") {
                ForEach(assignments) { assignment in
                    Button(sessionLabel(assignment)) {
                        selection = .session(assignment.sessionID)
                    }
                }
            }
        }
        Button("Run with Orchestrator") {
            sendToAgent(task, role: .orchestrator, reuseSession: false)
        }

        Divider()

        Button("Request Review") {
            reviewOrTest(task, role: .reviewer, state: .reviewRequested)
        }
        Button("Run Tests") {
            reviewOrTest(task, role: .tester, state: .testsFailing)
        }
        Button("Mark Blocked") {
            metadata.setState(.blocked, taskID: task.id, detail: String(localized: "You marked it blocked"))
        }
        if task.isDone {
            Button("Reopen") {
                metadata.setState(.queued, taskID: task.id)
                toggle(task, in: document)
            }
        } else {
            Button("Complete") { complete(task, in: document) }
        }
        if let review = results.latestReview(for: task.id), !review.findings.isEmpty {
            Button("Send the Review Findings to the Session") {
                sendReviewFeedback(review, task: task)
            }
        }
        if assignments.contains(where: { $0.worktreePath != nil }) {
            Button("Merge…") { mergeTarget = task }
        }
        Button("Commit / PR…") {
            let root = metadata.assignments(for: task.id)
                .compactMap(\.worktreePath).first ?? project.rootPath
            commitTarget = (task, root)
        }

        Divider()

        Button("Show Source") { revealSource(task) }
        Button("Show Diff") { showDiff(task) }
        if assignments.contains(where: \.needsRelinking) {
            Divider()
            Button("Reattach to This Task") {
                for assignment in assignments where assignment.needsRelinking {
                    metadata.rebind(assignmentID: assignment.id, to: task)
                }
            }
        }
    }


    /// Performs a dispatch the sheet configured: creates a worktree if asked,
    /// finds or creates the session, records the assignment, raises an attention
    /// row, and delivers the full task context.
    private func dispatch(
        _ request: TaskDispatchRequest,
        task: ProjectTask,
        document: TaskDocument
    ) {
        // `git worktree add` is a blocking shell-out; run it off the main thread
        // so the click never freezes the window, then finish on the main actor.
        let repoPath = project.rootPath
        Task {
            var worktreePath = request.worktreePath
            if request.createsWorktree, worktreePath == nil {
                let name = request.worktreeName ?? TaskPromptBuilder.worktreeName(for: task)
                let result = await Task.detached(priority: .userInitiated) {
                    GitService.createWorktree(repoPath: repoPath, name: name)
                }.value
                switch result {
                case .success(let worktree):
                    worktreePath = worktree.path
                case .failure(let error):
                    message = String(localized: "The worktree could not be created: \(error.message)")
                    return
                }
            }
            finishDispatch(request, task: task, document: document, worktreePath: worktreePath)
        }
    }

    private func finishDispatch(
        _ request: TaskDispatchRequest,
        task: ProjectTask,
        document: TaskDocument,
        worktreePath: String?
    ) {
        let record: SessionRecord
        if let sessionID = request.existingSessionID,
           let existing = projectStore.sessions.first(where: { $0.id == sessionID }) {
            record = existing
        } else {
            record = projectStore.createSession(
                projectID: project.id,
                provider: request.provider,
                accountID: request.accountID,
                title: String(localized: "\(request.provider.rawValue): \(task.displayText)"),
                worktreePath: worktreePath,
                launchSelection: AgentLaunchSelection(
                    model: request.model,
                    effort: request.effort,
                    workingMode: request.workingMode
                )
            )
        }

        let assignment = metadata.assign(
            taskID: task.id,
            sourcePath: task.sourcePath,
            sessionID: record.id,
            role: request.role,
            worktreePath: worktreePath ?? record.worktreePath,
            fingerprint: task.fingerprint
        )
        metadata.setState(.agentStarting, assignmentID: assignment.id)

        // The assignment is worth surfacing: an agent just started on the user's
        // behalf, and the Attention Center is where that belongs.
        AttentionStore.shared.report(
            kind: .input,
            title: String(localized: "\(project.name) › \(task.displayText)"),
            detail: String(localized: "Assigned to the \(record.displayTitle) session as \(request.role.label)"),
            projectID: project.id,
            sessionID: record.id,
            id: "task-assigned:\(assignment.id.uuidString)"
        )

        selection = .session(record.id)
        let prompt = TaskPromptBuilder.prompt(TaskPromptBuilder.context(
            for: task,
            in: document,
            project: project,
            role: request.role,
            worktreePath: worktreePath ?? record.worktreePath,
            permissionProfile: request.permissionProfile,
            language: settings.language.resolvedAgent()
        ))
        deliver(prompt: prompt, to: record, autoStart: request.autoStart)
        if !request.autoStart {
            message = String(localized: "The prompt is typed in; press Enter in the session to start it.")
        }
    }

    private func sessionLabel(_ assignment: TaskSessionAssignment) -> String {
        let title = projectStore.sessions.first { $0.id == assignment.sessionID }?.displayTitle
            ?? String(assignment.sessionID.uuidString.prefix(8))
        return "\(assignment.role.label): \(title)"
    }

    /// Starts (or reuses) a session and hands it the task as a prompt. The task
    /// text and its heading chain are all the agent is told — Uncoil writes
    /// nothing of its own into the file.
    /// Starts every selected task on its own session with the chosen provider.
    /// Selection stays put — jumping to the last of ten sessions helps nobody —
    /// and the message says exactly what was started where.
    private func startPlanned(
        _ tasks: [ProjectTask],
        provider: AgentProvider,
        launch: AgentLaunchSelection = .providerDefault,
        autoStart: Bool = true
    ) {
        guard !tasks.isEmpty else { return }
        for task in tasks {
            sendToAgent(task, role: .implementer, reuseSession: false,
                        provider: provider, switchToSession: false,
                        launch: launch, autoStart: autoStart)
        }
        message = autoStart
            ? "\(tasks.count) tasks were sent to \(provider.displayName) sessions."
            : "\(tasks.count) sessions opened; the prompts are typed in, starting them is up to you."
    }

    private func sendToAgent(
        _ task: ProjectTask,
        role: TaskAgentRole,
        reuseSession: Bool,
        provider overrideProvider: AgentProvider? = nil,
        switchToSession: Bool = true,
        launch: AgentLaunchSelection = .providerDefault,
        autoStart: Bool = true
    ) {
        let provider = overrideProvider ?? settings.defaultProvider
        let existing = reuseSession
            ? projectStore.sessions(for: project.id).first(where: {
                $0.provider == provider && sessionStore.status(of: $0.id) != .terminated
            })
            : nil
        let record = existing ?? projectStore.createSession(
            projectID: project.id,
            provider: provider,
            accountID: settings.defaultAccount(for: provider)?.id,
            title: String(localized: "\(provider.rawValue): \(task.displayText)"),
            launchSelection: launch
        )
        metadata.assign(
            taskID: task.id, sourcePath: task.sourcePath, sessionID: record.id,
            role: role, fingerprint: task.fingerprint
        )
        if let assignment = metadata.assignments(for: task.id)
            .first(where: { $0.sessionID == record.id && $0.role == role }) {
            metadata.setState(.agentStarting, assignmentID: assignment.id)
        }
        if switchToSession { selection = .session(record.id) }
        // Which agent took the task is the first thing the user asks; say it
        // instead of leaving a silent screen switch.
        let launchNote = launch.summary.map { " · \($0)" } ?? ""
        message = String(localized: "\(task.displayText.prefix(60)) → \(provider.displayName) (\(record.displayTitle))\(launchNote)")
        deliver(prompt: prompt(for: task, role: role), to: record, autoStart: autoStart)
    }

    private func reviewOrTest(
        _ task: ProjectTask,
        role: TaskAgentRole,
        state: ProjectTaskExecutionState
    ) {
        // Requesting a review or a test run is a state change plus a prompt; the
        // failing/awaiting state itself is set by whatever reports back.
        sendToAgent(task, role: role, reuseSession: false)
        if let assignment = metadata.assignments(for: task.id).first(where: { $0.role == role }) {
            metadata.setState(
                role == .reviewer ? .reviewRequested : .running,
                assignmentID: assignment.id
            )
        }
        _ = state
    }

    private func prompt(for task: ProjectTask, role: TaskAgentRole) -> String {
        let location = task.headingPath.isEmpty
            ? sourceDisplayPath(of: task)
            : "\(sourceDisplayPath(of: task)) › \(task.headingPath.joined(separator: " › "))"
        let body = task.rawBlock.trimmingCharacters(in: .whitespacesAndNewlines)
        switch role {
        case .reviewer:
            return """
            Review the task below, under \(location). Do not implement anything; report your findings.

            \(body)
            """
        case .tester:
            return """
            Run the tests for the task below, under \(location), and report the result.

            \(body)
            """
        case .orchestrator:
            return """
            Carry out the task below, under \(location), by breaking it into subtasks. Open child sessions if needed and report the results back to me.

            \(body)
            """
        case .owner, .implementer, .observer:
            return """
            Carry out the task below, under \(location). Tick the checkbox in TODO.md when you are done.

            \(body)
            """
        }
    }

    private func deliver(prompt: String, to record: SessionRecord, autoStart: Bool = true) {
        guard let project = projectStore.projects.first(where: { $0.id == record.projectID }) else {
            return
        }
        SessionPromptDelivery.deliver(
            prompt, to: record, project: project,
            settings: settings, sessionStore: sessionStore, projectStore: projectStore,
            autoStart: autoStart, namesTheSession: true
        )
    }

    /// The task's own change first — the patch Uncoil wrote — and the worktree's
    /// git state underneath it.
    private func showDiff(_ task: ProjectTask) {
        let worktree = metadata.assignments(for: task.id).compactMap(\.worktreePath).first
        let path = worktree ?? project.rootPath
        var sections: [String] = []
        if let written = writtenDiffs[task.id] {
            sections.append("# TODO.md change\n\(written)")
        }
        let git = worktreeDiff(path: path)
        if !git.isEmpty {
            sections.append("# \(URL(fileURLWithPath: path).lastPathComponent) worktree\n\(git)")
        }
        diffPreview = (
            task,
            sections.isEmpty
                ? "No recorded change for this task."
                : sections.joined(separator: "\n\n")
        )
    }

    /// Reads the worktree diff. Blocking git call kept short by the line cap in
    /// `GitService.diff`; the sheet is opened from a user action, not a refresh.
    private func worktreeDiff(path: String) -> String {
        GitService.diff(repoPath: path)
    }

    // MARK: - Actions

    /// Builds a dispatch plan and shows it. Nothing is started here: the plan is
    /// a preview the user reads before any agent is spawned.
    private func previewOrchestratorPlan() {
        let store = OrchestratorStore(projectID: project.id)
        let claimStates = Dictionary(
            uniqueKeysWithValues: visibleTasks.map { task in
                (
                    task.id,
                    TaskClaimPolicy.state(
                        lease: metadata.lease(for: task.id),
                        executionStates: metadata.assignments(for: task.id).map(\.state),
                        checkboxDone: task.isDone
                    )
                )
            }
        )
        let plan = TaskOrchestrator.plan(TaskOrchestrator.Input(
            projectID: project.id,
            tasks: visibleTasks,
            assignments: metadata.assignmentsByTask,
            claimStates: claimStates,
            settings: store.settings,
            now: .now
        ))
        store.store(plan)
        orchestratorPlan = plan
    }

    /// Fire-and-forget wrapper for the places that cannot await (watcher
    /// callbacks, button actions). The scan itself runs off the main thread.
    private func refresh() {
        Task { await refreshNow() }
    }

    private func refreshNow() async {
        let tracked = metadata.trackedFingerprints(in: sources.allTasks)
        await sources.refreshAsync(trackedFingerprints: tracked)
        metadata.markNeedsRelinking(assignmentIDs: sources.needsRelinking)
        watcher?.watch(paths: sources.sources.map(\.path) + [project.rootPath])
        let path = project.rootPath
        let contents = Dictionary(
            uniqueKeysWithValues: sources.sources.compactMap { source in
                sources.document(for: source.path).map { ($0.path, $0.raw) }
            }
        )
        Task {
            let snapshot = await Task.detached(priority: .utility) {
                GitService.snapshot(repoPath: path)
            }.value
            gitChangedPaths = snapshot.changedFiles.map(\.path)
            let statuses = await Task.detached(priority: .utility) {
                TaskGitStatusReader.statuses(repoRoot: path, contentsByPath: contents)
            }.value
            gitStatuses = statuses
            applyConflictTransitions(conflictTracker.apply(statuses))
        }
    }

    /// A conflict that cleared means the file changed underneath us during the
    /// merge, so it is reparsed and its task relations re-attached.
    private func applyConflictTransitions(_ transitions: [TaskConflictTracker.Transition]) {
        var resolved: [String] = []
        for transition in transitions {
            switch transition {
            case .becameConflicted(let path):
                message = String(localized: "\(URL(fileURLWithPath: path).lastPathComponent) contains a conflict; editing is off. It is re-read automatically once you resolve and save it.")
            case .resolved(let path):
                resolved.append(path)
            }
        }
        guard !resolved.isEmpty else { return }
        refresh()
        let names = resolved.map { URL(fileURLWithPath: $0).lastPathComponent }
        message = String(localized: "Conflict resolved: \(names.joined(separator: ", ")) re-read.")
    }

    /// Whether a source may be written. Refused while a conflict is unresolved.
    private func isEditable(_ path: String) -> Bool {
        gitStatuses[path]?.isEditable ?? true
    }

    private func toggle(_ task: ProjectTask, in document: TaskDocument) {
        write(
            patches: [TodoEditor.togglePatch(for: task)],
            task: task,
            document: document,
            rebuild: { [TodoEditor.togglePatch(for: $0)] }
        )
    }

    private func commitRename(_ task: ProjectTask, in document: TaskDocument) {
        let newText = editingText
        editingTaskID = nil
        guard let patch = TodoEditor.renamePatch(for: task, to: newText) else { return }
        write(
            patches: [patch],
            task: task,
            document: document,
            rebuild: { TodoEditor.renamePatch(for: $0, to: newText).map { [$0] } ?? [] }
        )
    }

    private func handleDrop(
        _ providers: [NSItemProvider],
        to column: TaskBoardMapping.Column,
        in document: TaskDocument
    ) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let taskID = object as? String else { return }
            Task { @MainActor in
                guard let task = document.task(id: taskID),
                      task.headingPath.last != column.heading else { return }
                do {
                    let patches = try TodoEditor.movePatches(
                        task: task, to: [column.heading], in: document
                    )
                    write(
                        patches: patches, task: task, document: document,
                        // A move is recomputed from scratch rather than replayed.
                        rebuild: { _ in [] }
                    )
                } catch {
                    message = error.localizedDescription
                }
            }
        }
        return true
    }

    /// Appends a task line through the same byte-range patch path as every
    /// other edit; when the file changed underneath, the insert is recomputed
    /// against the current content instead of clobbering it.
    private func createTask(_ text: String, under headingPath: [String], in document: TaskDocument) {
        guard isEditable(document.path) else {
            message = String(localized: "\(URL(fileURLWithPath: document.path).lastPathComponent) contains a conflict; resolve it first.")
            return
        }
        do {
            let patch = try TodoEditor.insertTaskPatch(
                text: text, under: headingPath, in: document
            )
            let outcome = try TodoEditor.write(
                patches: [patch],
                to: document.path,
                expectedHash: document.contentHash,
                rebuild: { current in
                    try? [TodoEditor.insertTaskPatch(
                        text: text, under: headingPath, in: current
                    )]
                },
                backupDirectory: ProjectStore.defaultDirectory()
                    .appendingPathComponent("todo-backups", isDirectory: true)
            )
            switch outcome {
            case .written:
                message = String(localized: "Task added: \(text.prefix(60))")
            case .recomputed:
                message = String(localized: "The file had changed on disk; the task was added to the current content.")
            case .conflict(let detail):
                message = String(localized: "The task could not be added: \(detail)")
            }
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    /// Single write path: patches go through `TodoEditor`, a stale file is
    /// recomputed, and a conflict marks the task read-only until the user acts.
    private func write(
        patches: [TodoEditor.Patch],
        task: ProjectTask,
        document: TaskDocument,
        rebuild: @escaping (ProjectTask) -> [TodoEditor.Patch]
    ) {
        guard isEditable(document.path) else {
            let regions = gitStatuses[document.path]?.conflicts.count ?? 0
            message = String(localized: "\(URL(fileURLWithPath: document.path).lastPathComponent) conflict contains (\(regions) regions); resolve it first.")
            return
        }
        writtenDiffs[task.id] = TodoEditor.diff(patches, in: document.raw)
        do {
            let outcome = try TodoEditor.write(
                patches: patches,
                to: document.path,
                expectedHash: document.contentHash,
                rebuild: TodoEditor.rebuilder(for: task, makePatches: rebuild),
                backupDirectory: ProjectStore.defaultDirectory()
                    .appendingPathComponent("todo-backups", isDirectory: true)
            )
            switch outcome {
            case .written:
                conflictTaskIDs.remove(task.id)
            case .recomputed:
                conflictTaskIDs.remove(task.id)
                message = String(localized: "The file had changed on disk; the edit was applied to the current content.")
            case .conflict(let detail):
                conflictTaskIDs.insert(task.id)
                staleEdit = (
                    task, detail, TodoEditor.diff(patches, in: document.raw)
                )
            }
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    private func resolveStaleEdit(
        _ stale: (task: ProjectTask, detail: String, attempted: String),
        choice: TaskStaleEditSheet.Choice
    ) {
        staleEdit = nil
        switch choice {
        case .reload:
            conflictTaskIDs.remove(stale.task.id)
            refresh()
            message = String(localized: "The file was reloaded; the edit was not applied.")
        case .compare:
            let onDisk = sources.document(for: stale.task.sourcePath)?
                .task(id: stale.task.id)?.rawBlock
            diffPreview = (
                stale.task,
                StaleEditComparison.text(
                    taskText: stale.task.text,
                    attempted: stale.attempted,
                    onDisk: onDisk
                )
            )
        case .cancel:
            message = String(localized: "The edit was not applied; the file is unchanged.")
        }
    }

    /// After a successful merge the task is finished: its checkbox is ticked, or
    /// it is moved to a Done column when the file has one. Returns what to add
    /// to the message so the user is told which of the two happened.
    private func completeAfterMerge(_ task: ProjectTask) -> String {
        guard let document = sources.document(for: task.sourcePath),
              let current = document.task(id: task.id) else {
            return " — task not found in the file; tick the checkbox by hand."
        }
        let doneHeading = document.headings
            .map(\.text)
            .first { TaskBoardMapping.lane(for: $0) == .done }
        if let doneHeading, current.headingPath.last != doneHeading {
            do {
                let patches = try TodoEditor.movePatches(
                    task: current, to: [doneHeading], in: document
                )
                write(patches: patches, task: current, document: document, rebuild: { _ in [] })
                metadata.setState(.completed, taskID: task.id)
                return " — task moved under \(doneHeading)."
            } catch {
                return " — task could not be moved: \(error.localizedDescription)"
            }
        }
        guard !current.isDone else { return "" }
        metadata.setState(.completed, taskID: task.id)
        toggle(current, in: document)
        return " — task marked as done."
    }

    /// Ticking a checkbox from the UI honours the same gate the MCP path does:
    /// a failing test run refuses the tick.
    private func complete(_ task: ProjectTask, in document: TaskDocument) {
        let blockers = results.failingTestBlockers(taskID: task.id)
        guard blockers.isEmpty else {
            message = String(localized: "The task cannot be completed — ") + blockers.map(\.message).joined(separator: " ")
            return
        }
        metadata.setState(.completed, taskID: task.id)
        toggle(task, in: document)
    }

    /// Hands the review's findings back to the session that did the work, so a
    /// verdict does not stay locked inside the reviewer's session.
    private func sendReviewFeedback(_ review: TaskReviewResult, task: ProjectTask) {
        let implementers = metadata.assignments(for: task.id)
            .filter { $0.role == .implementer || $0.role == .owner }
        guard let target = implementers.first
            ?? metadata.assignments(for: task.id).first(where: {
                $0.sessionID != review.reviewerSessionID
            }),
            let record = projectStore.sessions.first(where: { $0.id == target.sessionID })
        else {
            message = String(localized: "There is no implementation session to hand the findings to.")
            return
        }
        deliver(
            prompt: review.feedbackPrompt(
                taskText: task.text, language: settings.language.resolvedAgent()),
            to: record)
        message = String(localized: "Review findings were sent to the \(record.displayTitle) session.")
    }

    private func revealSource(_ task: ProjectTask) {
        // The editor is opened at the file; the line is shown so the user can
        // jump there even when the editor does not accept a line argument.
        settings.preferredEditor.open(URL(fileURLWithPath: task.sourcePath))
        message = String(localized: "\(sourceDisplayPath(of: task)):\(task.lineRange.startLine)")
    }
}

private struct EmptyTaskList: View {
    let isFiltered: Bool

    var body: some View {
        Text(isFiltered ? "No task matches the filter." : "No tasks.")
            .font(Theme.mono(.body))
            .foregroundStyle(Theme.textFaint)
            .frame(maxWidth: .infinity, minHeight: 100)
            .panel()
    }
}
