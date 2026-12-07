import SwiftUI

/// Project home: every session, git state, and the file tree in one place.
struct ProjectDashboardView: View {
    let project: Project
    @Binding var selection: MainSelection?
    let onOrganizeSessions: () -> Void
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var settings: SettingsStore
    /// Git state, worktrees, pull requests and task presence live in a store
    /// that outlives the view, so leaving the screen and coming back draws the
    /// last known page immediately instead of re-running a scan, three git
    /// subprocesses and a GitHub request before showing anything.
    @ObservedObject private var pages = ProjectPageStore.shared
    @ObservedObject private var runs = RunRegistry.shared
    @State private var newWorktreeName = ""
    @State private var worktreeError: String?
    @State private var creatingWorktree = false

    private var page: ProjectPageStore.Snapshot { pages.snapshot(for: project.id) }
    private var git: GitService.Snapshot { page.git }
    private var worktrees: [GitService.Worktree] { page.worktrees }
    private var pullRequests: [GitHubService.PullRequest] { page.pullRequests }
    private var prMessage: String? { page.prMessage }
    /// True only before a project has ever been loaded — the one moment there
    /// is nothing to draw and a skeleton belongs.

    /// Which areas this project actually has. Every area used to be offered
    /// on every project, which showed four tabs leading to empty pages — and
    /// made the header wider than the window, pushing the sidebar off the left
    /// edge. See `ProjectAreaAvailability`.
    private var capabilities: ProjectCapabilities { page.capabilities }
    private var availableAreas: [ProjectArea] { ProjectAreaAvailability.areas(capabilities) }

    @State private var area: ProjectArea = .overview
    /// Whether this project has already turned down the TODO.md offer. Read
    /// once per project rather than on every render — it is a defaults hit.
    @State private var todoHintDismissed = true
    /// How wide the header actually is. Drives what the header may drop before
    /// it would otherwise wrap: the path, the branch, then the tab labels.
    @State private var headerWidth: CGFloat = 1_000
    /// Below this the tabs keep their icons and lose their words — the labels
    /// are what wrapped onto a second line in a narrow window.
    private var tabsAreIconOnly: Bool { headerWidth < 720 }
    /// Padding between the tab track's edge and its tabs; the selected tab's
    /// fill derives its corners from it.
    private static let tabTrackInset: CGFloat = 3
    /// Padding between a panel's edge and the rows listed in it; the rows'
    /// hover fills derive their corners from it.
    fileprivate static let listInset: CGFloat = 6
    /// A row's hover fill, concentric with the panel around it.
    fileprivate static let rowRadius = Theme.Radius.concentric(Theme.Radius.panel, inset: listInset)
    /// Whether the project has any task source on disk; without one the Tasks
    /// tab is not offered at all, instead of opening onto an empty state.
    private var hasTaskSources: Bool { page.hasTaskSources }
    private var openTaskCount: Int { page.openTaskCount }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if area == .tasks, hasTaskSources {
                    ProjectTasksView(project: project, selection: $selection)
                } else if area == .run {
                    ProjectRunView(project: project)
                } else if area == .tests {
                    ProjectTestsView(project: project)
                } else if area == .issues {
                    ProjectIssuesView(project: project, selection: $selection)
                } else {
                    overviewContent
                }
            }
            // Same 8pt above the header bar as a session's, so switching
            // between the two screens does not shift the bar up and down.
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .padding(.top, 8)
            .uncoilScrollers()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.container")
        // Cheap and idempotent: it returns straight away while the snapshot is
        // fresh, so switching back to a project costs nothing.
        .task(id: project.id) {
            todoHintDismissed = TodoHintDismissal.isDismissed(project.id)
            await pages.refreshIfNeeded(project: project)
            // An area can stop existing under the user — a TODO.md deleted, a
            // remote removed — and General always does, so there is always
            // somewhere to land.
            area = ProjectAreaAvailability.resolve(area, capabilities: capabilities)
            for requested in [
                LaunchConfig.shared.projectArea.flatMap(ProjectArea.init(rawValue:)),
                Router.shared.takeArea(for: project.id),
            ].compactMap({ $0 }) where availableAreas.contains(requested) {
                area = requested
            }
        }
    }

    private func refreshGit() async {
        await pages.refresh(project: project)
    }

    /// The tab row, pinned to the right of the header card.
    ///
    /// Only the areas this project has. Before, every project offered all five,
    /// so four of them opened onto empty pages — and the row's intrinsic width
    /// was what made the whole header wider than the window.
    private var areaTabs: some View {
        HStack(spacing: 2) {
            ForEach(availableAreas) { candidate in
                areaTab(candidate)
            }
        }
        .padding(Self.tabTrackInset)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Theme.border, lineWidth: 1)
        )
        // Never compressed: the row keeps its intrinsic width, and when that no
        // longer fits it is the labels that go, not the layout.
        .fixedSize()
        .accessibilityIdentifier("dashboard.areaPicker")
    }

    private func areaTab(_ candidate: ProjectArea) -> some View {
        let isOn = area == candidate
        return Button {
            area = candidate
        } label: {
            HStack(spacing: 6) {
                // The open-task count rides the icon rather than sitting beside
                // the label as a pill of its own: a second number in the row
                // read as another control. It starts at the icon's corner and
                // grows to the right *inside the layout*, so "99+" pushes the
                // label along instead of being drawn over the icon or the word.
                ZStack(alignment: .leading) {
                    TablerIcon(
                        name: candidate.iconName,
                        size: 12,
                        color: isOn ? Theme.text : Theme.textFaint
                    )
                    if candidate == .tasks, openTaskCount > 0 {
                        Text(openTaskCount > 99 ? "99+" : "\(openTaskCount)")
                            .font(Theme.mono(.micro, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textOnHighlight)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 3)
                            .frame(minWidth: 11, minHeight: 11)
                            .background(Theme.highlight, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.panel, lineWidth: 1))
                            .padding(.leading, 7)
                            .offset(y: -5)
                            .accessibilityLabel(Text("\(openTaskCount) open tasks"))
                    }
                }
                if !tabsAreIconOnly {
                    Text(candidate.title)
                        .font(Theme.mono(.body, isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? Theme.text : Theme.textDim)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                }
                if candidate == .run, runs.runningCount(projectID: project.id) > 0 {
                    Circle().fill(Theme.ok).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, tabsAreIconOnly ? 8 : 12)
            .padding(.vertical, 6)
            .background(
                isOn ? Theme.panelActive : Color.clear,
                in: RoundedRectangle(
                    cornerRadius: Theme.Radius.concentric(Theme.Radius.panel, inset: Self.tabTrackInset))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboard.area.\(candidate.rawValue)")
        // Icon-only tabs lose their words, so the name has to be reachable some
        // other way.
        .help(candidate.title)
    }

    /// Two columns once there is room: the work on the left (sessions, then
    /// what changed), the project's furniture on the right (setup, worktrees,
    /// pull requests, hosts). The old single stack of full-width cards put the
    /// one thing people come here for — their sessions — between a setup offer
    /// and a worktree form, and made a short project page scroll.
    private var isWide: Bool { headerWidth >= 900 }
    private var sideColumnWidth: CGFloat { min(400, max(300, headerWidth * 0.36)) }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Only where the absence is the whole point: a project with a task
            // source has a Tasks tab that explains itself.
            if !hasTaskSources, !todoHintDismissed {
                TodoHintCard(
                    project: project,
                    onCreated: {
                        todoHintDismissed = true
                        Task { await pages.refresh(project: project) }
                    },
                    onDismiss: {
                        TodoHintDismissal.dismiss(project.id)
                        todoHintDismissed = true
                    }
                )
            }
            summaryStrip
            if isWide {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 14) {
                        sessionsPanel
                        gitPanel
                        filesPanel
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: 14) {
                        sideColumn
                    }
                    .frame(width: sideColumnWidth, alignment: .topLeading)
                }
            } else {
                sessionsPanel
                sideColumn
                gitPanel
                filesPanel
            }
        }
    }

    @ViewBuilder
    private var sideColumn: some View {
        // What this project could turn on. Only here, because the tabs
        // deliberately show nothing for an area with nothing in it, and
        // without this there would be no way to find the feature at all.
        ProjectAreaOffers(project: project, capabilities: capabilities) {
            pages.invalidate(project.id)
            Task { await pages.refresh(project: project) }
        }
        if git.isRepo {
            worktreesPanel
            pullRequestsPanel
        }
        if !project.isScratchWorkspace {
            ProjectRemoteHostsPanel(project: project, selection: $selection)
        }
    }

    // MARK: - Summary

    /// The page at a glance: one tile per thing that can need attention, each
    /// readable without opening anything, and each a way into its area.
    private var summaryStrip: some View {
        let live = projectStore.activeSessions(for: project.id)
        let waiting = live.filter { sessionStore.status(of: $0.id).needsAttention }.count
        let working = live.filter { sessionStore.status(of: $0.id).isWorking }.count
        let runningRuns = runs.states.filter {
            $0.key.projectID == project.id && ($0.value.status == .running || $0.value.status == .starting)
        }.count
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150, maximum: 400), spacing: 10)],
            alignment: .leading,
            spacing: 10
        ) {
            SummaryTile(
                icon: "terminal-2",
                title: String(localized: "Sessions"),
                value: live.isEmpty ? String(localized: "None") : "\(live.count)",
                detail: waiting > 0
                    ? String(localized: "\(waiting) waiting for you")
                    : (working > 0 ? String(localized: "\(working) working") : String(localized: "All quiet")),
                tint: waiting > 0 ? Theme.warn : (working > 0 ? Theme.ok : Theme.textDim)
            )
            SummaryTile(
                icon: "git-commit",
                title: String(localized: "Changes"),
                value: !page.gitLoaded ? "…" : (!git.isRepo ? "—" : (git.changedFiles.isEmpty ? String(localized: "Clean") : "\(git.changedFiles.count)")),
                detail: !page.gitLoaded ? String(localized: "Reading git…")
                    : (!git.isRepo ? String(localized: "Not a git repository") : (git.branch.map { String(localized: "on \($0)") } ?? "")),
                tint: git.changedFiles.isEmpty ? Theme.ok : Theme.warn
            )
            if git.isRepo {
                SummaryTile(
                    icon: "git-branch",
                    title: String(localized: "Worktrees"),
                    value: "\(max(0, worktrees.count - 1))",
                    detail: worktrees.count > 1 ? String(localized: "beside the main copy") : String(localized: "Only the main copy"),
                    tint: Theme.textDim
                )
                SummaryTile(
                    icon: "git-pull-request",
                    title: String(localized: "Pull Requests"),
                    value: page.pullRequestsLoaded ? "\(pullRequests.count)" : "…",
                    detail: page.pullRequestsLoaded ? (pullRequests.isEmpty ? String(localized: "None open") : String(localized: "open")) : String(localized: "Asking GitHub…"),
                    tint: pullRequests.isEmpty ? Theme.textDim : Theme.info
                )
            }
            if availableAreas.contains(.run) || runningRuns > 0 {
                SummaryTile(
                    icon: "player-play",
                    title: String(localized: "Run"),
                    value: runningRuns > 0 ? "\(runningRuns)" : String(localized: "Stopped"),
                    detail: runningRuns > 0 ? String(localized: "running now") : String(localized: "Nothing running"),
                    tint: runningRuns > 0 ? Theme.ok : Theme.textDim,
                    action: availableAreas.contains(.run) ? { area = .run } : nil
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.summary")
    }

    // MARK: - Pull requests

    private var pullRequestsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Pull Requests"), count: pullRequests.count)

            if !page.pullRequestsLoaded && pullRequests.isEmpty {
                // Pull requests come off the network, so this panel is the last
                // to fill in — and the one where a placeholder is worth most.
                SkeletonListRows(count: 2)
                    .padding(14)
            } else if let prMessage {
                Text(prMessage)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            } else {
                VStack(spacing: 1) {
                    ForEach(pullRequests) { pr in
                        PullRequestRow(pullRequest: pr)
                    }
                }
                .padding(Self.listInset)
            }
        }
        .panel()
    }

    // MARK: - Worktrees

    private var worktreesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Worktrees"), count: max(0, worktrees.count - 1))

            VStack(spacing: 1) {
                ForEach(worktrees) { worktree in
                    WorktreeRow(worktree: worktree, project: project, selection: $selection)
                }
            }
            .padding(Self.listInset)

            Divider().overlay(Theme.border)

            HStack(spacing: 8) {
                TextField("New worktree name (isolated task branch)", text: $newWorktreeName)
                    .accessibilityIdentifier("dashboard.worktrees.nameField")
                    .textFieldStyle(.plain)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.chip)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .onSubmit { createWorktree() }
                Button(creatingWorktree ? "Creating…" : "Create") { createWorktree() }
                    .accessibilityIdentifier("dashboard.worktrees.createButton")
                    .buttonStyle(GhostButtonStyle())
                    .disabled(creatingWorktree || newWorktreeName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)

            if let worktreeError {
                Text(worktreeError)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .panel()
    }

    private func createWorktree() {
        let name = newWorktreeName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !creatingWorktree else { return }
        creatingWorktree = true
        worktreeError = nil
        let path = project.rootPath
        Task {
            let result = await Task.detached(priority: .utility) {
                GitService.createWorktree(repoPath: path, name: name)
            }.value
            creatingWorktree = false
            switch result {
            case .success:
                newWorktreeName = ""
                await refreshGit()
            case .failure(let failure):
                worktreeError = failure.message
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: headerWidth < 620 ? 8 : 12) {
            ProjectIcon(project: project, size: 16)

            VStack(alignment: .leading, spacing: 3) {
                Text(project.name)
                    .font(Theme.mono(.title, .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // The branch sits here now, under the name, rather than as a
                // full badge among the controls on the right: it says where the
                // project is, which is the same thing the name and the path
                // say, and on the right it was competing with the tabs for the
                // width that ran out.
                HStack(spacing: 6) {
                    if let branch = git.branch {
                        BranchBadge(
                            branch: branch,
                            repoPath: project.rootPath,
                            worktreeName: WorktreeNaming.name(
                                forTreeAt: project.rootPath, projectRoot: project.rootPath),
                            // A switch rewrites the whole working tree, so the
                            // page's git snapshot, worktrees and file list are
                            // all stale — and every session running in the
                            // project root moves with it.
                            onSwitched: { branch in
                                pages.invalidate(project.id)
                                Task { await pages.refresh(project: project) }
                                announceSwitch(to: branch)
                            },
                            busyWarning: rootBusyWarning,
                            isCompact: true
                        )
                    }
                    if headerWidth >= 560 {
                        Text(displayPath)
                            .font(Theme.mono(.body))
                            .foregroundStyle(Theme.textFaint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            // The title is the one thing allowed to give way; every control to
            // its right keeps its intrinsic size instead of being squeezed into
            // a second line.
            .layoutPriority(-1)

            Spacer(minLength: 8)

            areaTabs

            // Right of the tabs: things done *to* the project rather than
            // screens of it, so they sit past the row that switches between
            // them. Its settings are here as well as in the sidebar's
            // right-click menu and the menu bar — the same sheet, reached
            // from the screen you are already on.
            HStack(spacing: 2) {
                EditorOpenControl(directory: project.rootPath)

                ControlButton(
                    iconName: "settings",
                    help: String(localized: "Project Settings (⌘I)"),
                    identifier: "dashboard.projectSettings"
                ) {
                    Router.shared.go(to: .projectSettings(project.id))
                }
            }
                .padding(3)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
        }
        .padding(14)
        .panel()
        .measureWidth { headerWidth = $0 }
    }

    /// Branch only. The change count moved out: it is already spelled out in
    /// the git panel below, and in the header it was the part that pushed the
    /// row into wrapping.
    private var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if project.rootPath.hasPrefix(home) {
            return "~" + project.rootPath.dropFirst(home.count)
        }
        return project.rootPath
    }

    // MARK: - Sessions

    @State private var showsClosedSessions = false
    @State private var closedLimit = 8

    private var sessionsPanel: some View {
        let records = projectStore.activeSessions(for: project.id)
        let closed = projectStore.sessionHistory(for: project.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                PanelHeading(title: String(localized: "Sessions"), count: records.count)
                Spacer()
                if !records.isEmpty {
                    PanelAction(
                        iconName: "sparkles",
                        title: String(localized: "Organise"),
                        help: String(localized: "Group this project's sessions by what they are working on."),
                        action: onOrganizeSessions
                    )
                    .accessibilityIdentifier("dashboard.sessions.organize")
                    .padding(.trailing, 10)
                }
            }

            if records.isEmpty {
                DashboardEmptyState(
                    icon: "terminal-2",
                    title: closed.isEmpty
                        ? String(localized: "No sessions in this project yet")
                        : String(localized: "No live sessions"),
                    detail: String(localized: "Start an agent here; it runs in this project's folder and shows up in the sidebar.")
                ) {
                    AgentLauncherStrip(project: project, selection: $selection, chrome: .card)
                }
                .padding(.horizontal, Self.listInset)
                .padding(.bottom, Self.listInset)
            } else {
                LazyVStack(spacing: 1) {
                    ForEach(records) { record in
                        SessionCard(record: record) {
                            selection = .session(record.id)
                        }
                    }
                }
                .padding(Self.listInset)
            }

            // Closed sessions fold into the same card: they are history, and a
            // second full-height panel of them pushed everything else down.
            if !closed.isEmpty {
                Divider().overlay(Theme.border)
                Button {
                    withAnimation(Theme.Motion.quick) { showsClosedSessions.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        TablerIcon(name: showsClosedSessions ? "chevron-down" : "chevron-right", size: 11, color: Theme.textFaint)
                        Text("Closed sessions")
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.textDim)
                        Text("\(closed.count)")
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textFaint)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dashboard.sessionHistory.toggle")
                if showsClosedSessions {
                    LazyVStack(spacing: 1) {
                        ForEach(closed.prefix(closedLimit)) { record in
                            SessionCard(record: record) {
                                selection = .session(record.id)
                            }
                        }
                        if closed.count > closedLimit {
                            Button(String(localized: "Show \(min(20, closed.count - closedLimit)) more")) {
                                closedLimit += 20
                            }
                            .buttonStyle(.plain)
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.highlight)
                            .padding(8)
                        }
                    }
                    .padding(.horizontal, Self.listInset)
                    .padding(.bottom, Self.listInset)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("dashboard.sessionHistory")
                }
            }
        }
        .panel()
    }

    // MARK: - Git

    /// Sessions running in the project's own checkout — the ones a switch here
    /// moves. A session in a worktree has its own tree and is untouched.
    private var rootSessions: [SessionRecord] {
        WorkingTree.sessions(
            at: project.rootPath, in: project, from: projectStore.sessions(for: project.id))
    }

    private var rootBusyWarning: String? {
        let busy = rootSessions.filter { sessionStore.status(of: $0.id).isWorking }
        guard !busy.isEmpty else { return nil }
        if busy.count == 1 {
            return String(localized: "\(busy[0].displayTitle) is working in this tree")
        }
        return String(localized: "\(busy.count) sessions are working in this tree")
    }

    private func announceSwitch(to branch: String) {
        let note = String(localized: "The working tree moved to branch \(branch).")
        for session in rootSessions where sessionStore.status(of: session.id).isKnownLive {
            Task {
                await TerminalRegistry.shared.submitText(
                    note, for: session.id, provider: session.provider,
                    namesTheSession: false)
            }
        }
    }

    private var gitPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: "Git", count: git.changedFiles.count)

            if !page.gitLoaded {
                // Nothing is known about this project yet — not even whether it
                // is a repo — so the panel says "a list is coming" rather than
                // asserting the wrong empty state for a second.
                SkeletonRows(count: 4)
                    .padding(14)
            } else if !git.isRepo {
                Text("This folder is not a git repository.")
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if git.changedFiles.isEmpty {
                        Label {
                            Text("Worktree clean")
                                .font(Theme.mono(.body))
                                .foregroundStyle(Theme.ok)
                        } icon: {
                            Circle().fill(Theme.ok).frame(width: 6, height: 6)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(git.changedFiles.prefix(12)) { file in
                                HStack(spacing: 8) {
                                    Text(file.status)
                                        .font(Theme.mono(.small, .bold))
                                        .foregroundStyle(statusColor(file.status))
                                        .frame(width: 20, alignment: .leading)
                                    Text(file.path)
                                        .font(Theme.mono(.body))
                                        .foregroundStyle(Theme.textDim)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            if git.changedFiles.count > 12 {
                                Text("+ \(git.changedFiles.count - 12) more files")
                                    .font(Theme.mono(.small))
                                    .foregroundStyle(Theme.textFaint)
                            }
                        }
                    }

                    if !git.recentCommits.isEmpty {
                        Divider().overlay(Theme.border)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(git.recentCommits) { commit in
                                HStack(spacing: 8) {
                                    Text(commit.hash)
                                        .font(Theme.mono(.small))
                                        .foregroundStyle(Theme.highlight)
                                    Text(commit.subject)
                                        .font(Theme.mono(.body))
                                        .foregroundStyle(Theme.textDim)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(commit.relativeDate)
                                        .font(Theme.mono(.micro))
                                        .foregroundStyle(Theme.textFaint)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
        .panel()
    }

    private func statusColor(_ code: String) -> Color {
        switch code {
        case "M", "MM": Theme.warn
        case "A": Theme.ok
        case "D": Theme.danger
        case "??": Theme.textFaint
        default: Theme.textDim
        }
    }

    // MARK: - Files

    private var filesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Files"), count: nil)
            FileTreeView(rootURL: project.rootURL)
                .padding(6)
        }
        .panel()
    }
}

// MARK: - Pieces

/// The one-time offer to start a `TODO.md`.
///
/// Tasks are the half of Uncoil a user cannot discover from the interface: with
/// no task source in the project the Tasks tab is not offered at all, so the
/// feature is invisible precisely to the people who have not met it. The card
/// says what the file buys them, writes it on request, and takes no for an
/// answer permanently.
private struct TodoHintCard: View {
    let project: Project
    let onCreated: () -> Void
    let onDismiss: () -> Void

    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TablerIcon(name: "checkbox", size: 14, color: Theme.highlight)
                Text("Hand out work from a TODO.md")
                    .font(Theme.ui(.large, .semibold))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Button(action: onDismiss) {
                    TablerIcon(name: "x", size: 11, color: Theme.textFaint)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.pressable)
                .help(String(localized: "Don't offer this again for this project"))
                .accessibilityIdentifier("dashboard.todoHint.dismiss")
            }

            Text("This project has no TODO.md. With one, Uncoil gives it a Tasks tab: assign a checkbox to an agent, watch the run, review what came back and merge it. It stays a plain Markdown file your agents and editor can own.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            if let error {
                Text(error)
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.danger)
            }

            HStack(spacing: 8) {
                Button(String(localized: "Create a TODO.md")) { create() }
                    .buttonStyle(AccentButtonStyle())
                    .accessibilityIdentifier("dashboard.todoHint.create")
                Button(String(localized: "Not for this project")) { onDismiss() }
                    .buttonStyle(GhostButtonStyle())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
        .accessibilityIdentifier("dashboard.todoHint")
    }

    private func create() {
        switch TodoStarter.create(in: project.rootPath) {
        case .success:
            error = nil
            onCreated()
        case .failure(.alreadyExists):
            // Nothing to offer: the file the card is about is already there.
            error = nil
            onCreated()
        case .failure(.write(let message)):
            error = message
        }
    }
}

/// A panel's own action, sitting opposite its heading.
///
/// Deliberately not a `GhostButtonStyle`: a full bordered pill next to a small
/// dimmed section heading outweighed the panel it belonged to and read as the
/// most important thing on the page, which "Organise" is not. A heading action
/// is an offer — quiet until the pointer finds it, then the accent.
private struct PanelAction: View {
    let iconName: String
    let title: String
    var help: String?
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                TablerIcon(
                    name: iconName,
                    size: 11,
                    color: hovering ? Theme.highlight : Theme.textFaint
                )
                Text(title)
                    .font(Theme.ui(.small, .medium))
                    .foregroundStyle(hovering ? Theme.text : Theme.textDim)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                hovering ? Theme.panelHover : .clear,
                in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .help(help ?? "")
    }
}

/// Shared with the other project-screen panels, so a heading looks the
/// same wherever one appears.
struct PanelHeading: View {
    let title: String
    let count: Int?

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.textDim)
                .textCase(.uppercase)
                .kerning(0.6)
            if let count, count > 0 {
                Text("\(count)")
                    .font(Theme.mono(.small, .medium))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Theme.panelActive, in: Capsule())
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

private struct SessionCard: View {
    let record: SessionRecord
    let onOpen: () -> Void
    @EnvironmentObject private var sessionStore: SessionStore
    @State private var hovering = false

    private var status: AgentSessionStatus { sessionStore.status(of: record.id) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                ProviderMark(provider: record.provider, size: 12)
                    .opacity(status == .terminated ? 0.4 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.displayTitle)
                        .font(Theme.mono(.body, .medium))
                        .foregroundStyle(status == .terminated ? Theme.textDim : Theme.text)
                        .lineLimit(1)
                    Text(record.provider.displayName)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
                HStack(spacing: 6) {
                    StatusOrb(status: status, size: 11)
                    Text(status.label)
                        .font(Theme.mono(.small))
                        .foregroundStyle(status.color)
                }
                .statusLegend(status, detail: sessionStore.detail(of: record.id))
                Text(RelativeClock.short(since: record.lastActivityAt))
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .frame(width: 38, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: ProjectDashboardView.rowRadius))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboard.session.\(record.title)")
        .onHover { hovering = $0 }
    }
}

private struct PullRequestRow: View {
    let pullRequest: GitHubService.PullRequest
    @State private var hovering = false

    var body: some View {
        Button {
            if let url = pullRequest.htmlURL {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 8) {
                TablerIcon(
                    name: "git-pull-request",
                    size: 12,
                    color: pullRequest.isDraft ? Theme.textFaint : Theme.ok
                )
                Text("#\(pullRequest.number)")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.highlight)
                Text(pullRequest.title)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if pullRequest.isDraft {
                    Text("draft")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.panelActive, in: Capsule())
                }
                Spacer(minLength: 4)
                Text(pullRequest.author)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: ProjectDashboardView.rowRadius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct WorktreeRow: View {
    let worktree: GitService.Worktree
    let project: Project
    @Binding var selection: MainSelection?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: worktree.isMain ? "house" : "arrow.triangle.branch")
                .font(.system(size: 10))
                .foregroundStyle(worktree.isMain ? Theme.textFaint : Theme.warn.opacity(0.85))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(WorktreeNaming.name(forTreeAt: worktree.path, projectRoot: project.rootPath))
                    .font(Theme.mono(.body, .medium))
                    .foregroundStyle(Theme.text)
                Text(worktree.branch ?? "detached")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if hovering {
                AgentLauncherStrip(
                    project: project,
                    worktreePath: worktree.isMain ? nil : worktree.path,
                    selection: $selection
                )
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: ProjectDashboardView.rowRadius))
        .onHover { value in
            withAnimation(Theme.Motion.quick) { hovering = value }
        }
    }
}

/// One figure on the project page's summary strip.
private struct SummaryTile: View {
    let icon: String
    let title: String
    let value: String
    let detail: String
    var tint: Color = Theme.textDim
    var action: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TablerIcon(name: icon, size: 12, color: Theme.textFaint)
                Text(title)
                    .font(Theme.mono(.small, .semibold))
                    .foregroundStyle(Theme.textDim)
                    .textCase(.uppercase)
                    .kerning(0.5)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if action != nil {
                    TablerIcon(name: "chevron-right", size: 10, color: hovering ? Theme.text : Theme.textFaint)
                }
            }
            Text(value)
                .font(Theme.mono(.large, .bold))
                .foregroundStyle(tint == Theme.textDim ? Theme.text : tint)
                .lineLimit(1)
            Text(detail)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering && action != nil ? Theme.panelHover : Theme.panel,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .onHover { hovering = $0 }

        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dashboard.summary.\(icon)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("dashboard.summary.\(icon)")
        }
    }
}

/// An empty panel that says what would be here and how to get it there,
/// instead of one grey sentence.
struct DashboardEmptyState<Actions: View>: View {
    let icon: String
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            TablerIcon(name: icon, size: 22, color: Theme.textFaint)
            VStack(spacing: 4) {
                Text(title)
                    .font(Theme.mono(.body, .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }
            actions()
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        // Only shown inside the sessions panel, at the same inset as its rows.
        .background(Theme.bg.opacity(0.5), in: RoundedRectangle(cornerRadius: ProjectDashboardView.rowRadius))
        .overlay(
            RoundedRectangle(cornerRadius: ProjectDashboardView.rowRadius)
                .strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.emptyState")
    }
}
