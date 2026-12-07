import SwiftUI

/// The bar above a session: who it is, where it runs, how it is doing, and the
/// controls that act on it.
///
/// Shared rather than duplicated, because the pane a session is dragged into is
/// the same session — it was only missing its header, which made the split half
/// look like a lesser thing than the one it was dragged from. The two draw the
/// same controls; only the leading button differs, which is what closes a pane
/// in one and goes back to the project in the other.
struct SessionHeaderBar: View {
    let record: SessionRecord
    let project: Project
    let leadingIcon: String
    let leadingHelp: String
    let onLeading: () -> Void
    let onRestart: () -> Void
    /// Navigates to the project screen. Distinct from `onLeading`, which in a
    /// split pane closes the pane rather than going anywhere — routing the
    /// logs shortcut through it would close the pane instead.
    var onOpenProject: (() -> Void)?

    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var usage: UsageStore
    @ObservedObject private var titles = SessionTitlePresentation.shared
    @State private var branch: String?
    /// Only for `defaultModelDetail` — what "default" resolves to when the user
    /// picked nothing. Detected rather than assumed: Codex writes its model
    /// into its own config, and a Claude build without `--model` has no answer.
    @State private var capabilities: AgentLaunchCapabilities?
    /// What the last account change did, shown until it is dismissed.
    @State private var accountNote: String?
    /// Non-nil while the handoff sheet is up. Held here rather than in the chip
    /// because the chip's card is a popover, and a sheet raised from a view that
    /// is closing never appears.
    @State private var handoff: UsageAlert.Evaluation?
    @AppStorage(UncoilAutoAgentsPanel.visibilityKey) private var agentsPanelVisible = true

    private var status: AgentSessionStatus { sessionStore.status(of: record.id) }
    private var account: AccountProfile? { settings.account(id: record.accountID) }
    private var workingDirectory: String { record.workingDirectory(in: project) }

    /// The model and effort chip. Deliberately quiet — it is reference, not
    /// status — and absent rather than guessed when nothing is known.
    private var accountChoices: [AccountProfile] {
        settings.accounts(for: record.provider)
    }

    /// Records the choice, and says what it did. A running agent keeps the
    /// account it started with — the environment that selects it is set once,
    /// at launch — so the alternative to saying so is letting the user believe
    /// they switched while the agent goes on as the other account.
    private func chooseAccount(_ id: UUID) {
        let change = SessionAccountChange.classify(
            current: record.accountID,
            chosen: id,
            isRunning: sessionStore.status(of: record.id).isKnownLive
        )
        guard change != .unchanged else { return }
        projectStore.updateSession(record.id) { $0.accountID = id }
        accountNote = change.note
    }

    /// How this session's account is doing, when it is worth acting on.
    private var usageAlert: UsageAlert.Evaluation? {
        guard record.provider.isAgent else { return nil }
        let evaluation = UsageAlert.evaluate(
            usage.snapshot(for: UsageKey(provider: record.provider, accountID: record.accountID)),
            threshold: settings.usageWarningThreshold
        )
        return evaluation.state.isAlerting ? evaluation : nil
    }

    private var runtimeInfo: SessionRuntimeInfo {
        SessionRuntimeInfo.resolve(
            reportedModel: sessionStore.reportedModel[record.id],
            selection: record.launchSelection,
            defaultModelDetail: capabilities?.defaultModelDetail
        )
    }

    /// The bar is the window's title-bar row: exactly as tall, so everything
    /// in it shares a centre line with the traffic lights.
    static let height: CGFloat = SidebarView.titlebarClearance

    @Environment(\.titlebarLeadingInset) private var leadingInset

    var body: some View {
        HStack(spacing: Theme.Space.tight) {
            leadingButton
            identity
                .layoutPriority(2)
            // What runs it and where: the first thing to give way when the
            // window narrows, one piece at a time, so the title and the
            // status never have to.
            ViewThatFits(in: .horizontal) {
                metadata(showsTree: true)
                metadata(showsTree: false)
                metadata(showsTree: false, showsBranch: false)
                metadata(showsTree: false, showsBranch: false, showsAccount: false)
                Color.clear.frame(width: 0, height: 0)
            }
            .layoutPriority(1)

            // The gap is the part of the bar that is still a title bar: it
            // moves the window and double-clicks to zoom.
            Spacer(minLength: Theme.Space.tight)

            statusCluster
                .layoutPriority(2)
            controls
                .layoutPriority(2)
        }
        .padding(.leading, leadingInset + Theme.Space.tight)
        .padding(.trailing, Theme.Space.tight)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(barBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session.titleBar")
        .sheet(item: Binding(
            get: { handoff.map { HandoffRequest(evaluation: $0) } },
            set: { if $0 == nil { handoff = nil } }
        )) { request in
            HandoffSheet(
                session: record,
                accountName: account?.displayName,
                evaluation: request.evaluation,
                projectStore: projectStore,
                sessionStore: sessionStore,
                settings: settings,
                onOpenSession: { Router.shared.go(to: .session($0)) }
            )
            .environmentObject(projectStore)
            .environmentObject(sessionStore)
            .environmentObject(settings)
            .environmentObject(usage)
        }
        .onReceive(Router.shared.$handoffCounter) { _ in
            guard Router.shared.takeHandoff(for: record.id) else { return }
            handoff = UsageAlert.evaluate(
                usage.snapshot(for: UsageKey(provider: record.provider, accountID: record.accountID)),
                threshold: settings.usageWarningThreshold
            )
        }
        .alert(
            String(localized: "Account changed"),
            isPresented: Binding(
                get: { accountNote != nil },
                set: { if !$0 { accountNote = nil } }
            )
        ) {
            // Restarting is the only thing that actually applies it, so it is
            // offered here rather than described and left to the user to find.
            if accountNote == SessionAccountChange.needsRestart.note {
                Button(String(localized: "Restart now")) {
                    accountNote = nil
                    onRestart()
                }
                Button(String(localized: "Later"), role: .cancel) { accountNote = nil }
            } else {
                Button(String(localized: "OK"), role: .cancel) { accountNote = nil }
            }
        } message: {
            Text(accountNote ?? "")
        }
        // Cheap enough to re-ask while the session is open: a branch changes
        // under the agent's hands, and a stale one is worse than none.
        .task(id: record.provider) {
            guard record.provider.isAgent else { return }
            capabilities = await AgentLaunchCatalog.detect(
                provider: record.provider,
                binaryPath: settings.binaryPath(for: record.provider)
            )
        }
        .task(id: workingDirectory) {
            let directory = workingDirectory
            while !Task.isCancelled {
                let resolved = await Task.detached(priority: .utility) {
                    GitService.currentBranch(repoPath: directory)
                }.value
                if branch != resolved { branch = resolved }
                try? await Task.sleep(nanoseconds: 15 * NSEC_PER_SEC)
            }
        }
    }

    // MARK: - Parts

    /// Back to the project, or — in a split pane — close the pane. A plain
    /// glyph with a hover fill: a bordered box is a card's control, and this
    /// is a title bar.
    private var leadingButton: some View {
        TitleBarIconButton(systemName: leadingIcon, help: leadingHelp, action: onLeading)
            .accessibilityIdentifier("session.backButton")
            .titlebarHitTarget()
    }

    /// Who this is: the agent's mark, the session's title, and — as an aside
    /// — the model it runs.
    private var identity: some View {
        HStack(spacing: Theme.Space.hair + 2) {
            ProviderMark(provider: record.provider, size: 14)
            Text(titles.title(for: record))
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .task(id: "\(record.title)|\(record.providerSessionID ?? "")|\(record.accountID?.uuidString ?? "")") {
                    await titles.resolve(record, project: project, settings: settings)
                }
            // Model and effort: reference, not status. Small and faint so it
            // reads as an aside to the name rather than competing with the
            // state opposite.
            if let runtime = runtimeInfo.summary {
                Text(runtime)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .fixedSize()
                    .infoHelp(runtimeInfo.help ?? runtime)
                    .accessibilityIdentifier("session.runtimeInfo")
                    .accessibilityValue(runtime)
            }
        }
        // The whole identity explains itself on hover: the agent by name, the
        // full title, and the folder the session runs in — the path is
        // reference, and the bar has no room to spend on it.
        .infoHelp("\(record.provider.displayName) — \(titles.title(for: record))\n\(displayPath)")
    }

    /// The login, its limit, and the branch the work lands on. Each piece can
    /// be left out, so the bar can shed them as the window narrows.
    private func metadata(
        showsTree: Bool,
        showsBranch: Bool = true,
        showsAccount: Bool = true
    ) -> some View {
        HStack(spacing: Theme.Space.tight) {
            Rectangle().fill(Theme.border).frame(width: 1, height: 14)
            // The account was printed here and nothing else: multiple logins
            // could be entered but never chosen between. It is a menu, and
            // what it can and cannot do mid-session is said out loud.
            if showsAccount {
                if record.provider.isAgent, !accountChoices.isEmpty {
                    Menu {
                        ForEach(accountChoices) { choice in
                            Button {
                                chooseAccount(choice.id)
                            } label: {
                                if choice.id == record.accountID {
                                    Label(choice.displayName, systemImage: "checkmark")
                                } else {
                                    Text(choice.displayName)
                                }
                            }
                        }
                    } label: {
                        Text(account?.displayName ?? String(localized: "No account"))
                            .font(Theme.mono(.small))
                            .foregroundStyle(record.provider.color.opacity(0.9))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(String(
                        localized: "Which login this session runs under. The config directory is handed to the agent when it starts, so switching applies from the next start."
                    ))
                    .accessibilityIdentifier("session.accountMenu")
                    .titlebarHitTarget()
                } else if let account {
                    Text(account.displayName)
                        .font(Theme.mono(.small))
                        .foregroundStyle(record.provider.color.opacity(0.9))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            // Beside the account and not anywhere else: a limit belongs to the
            // login, not to the session. Shown whether or not a profile
            // exists — `nil` is the provider's own default login.
            if record.provider.isAgent {
                UsageChip(
                    provider: record.provider,
                    account: account,
                    isWorking: status.isWorking,
                    session: record,
                    onRequestHandoff: { handoff = $0 }
                )
                .fixedSize()
                .titlebarHitTarget()
            }
            // Which branch the work is landing on. A session often runs in a
            // worktree, so the project's branch is not an answer. Switchable:
            // the tree the session is in is the one that moves.
            if showsBranch, let branch {
                BranchMenuButton(
                    repoPath: workingDirectory,
                    current: branch,
                    // Re-read at once rather than waiting out the 15s poll;
                    // blanking the chip would make it disappear for the gap.
                    onSwitched: { announceSwitch(to: $0) },
                    busyWarning: busyWarning
                ) {
                    HStack(spacing: 3) {
                        TablerIcon(name: "git-branch", size: 10, color: Theme.textFaint)
                        Text(branch)
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.textDim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        // Which tree that branch is checked out in: a task
                        // session runs in a worktree, and the branch alone
                        // does not say which.
                        if showsTree {
                            Text("· \(treeName)")
                                .font(Theme.mono(.small))
                                .foregroundStyle(Theme.textFaint)
                                .lineLimit(1)
                        }
                    }
                }
                .fixedSize()
                .help("\(branch) in \(treeName) — click to switch")
                .titlebarHitTarget()
            }
        }
        .fixedSize()
    }

    /// How the session is doing. A terminal session has no agent, so it has
    /// no agent status and no control plane: a badge reporting on one it does
    /// not have would be reporting on nothing.
    @ViewBuilder
    private var statusCluster: some View {
        if record.provider.isAgent {
            // The detail is whatever the agent last said it was doing, and
            // that can be a whole sentence: capped, with the full text on
            // hover.
            let statusText = sessionStore.detail(of: record.id) ?? status.label
            HStack(spacing: Theme.Space.tight) {
                HStack(spacing: 5) {
                    StatusOrb(status: status, size: 10)
                    Text(statusText)
                        .font(Theme.mono(.small, .medium))
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .cappedWidth(220)
                }
                .padding(.horizontal, Theme.Space.tight)
                .padding(.vertical, 4)
                .background(status.color.opacity(0.10), in: Capsule())
                .fixedSize()
                .contentShape(Capsule())
                // Hovering explains every state and colour, and shows the
                // full detail the capsule had to truncate.
                .statusLegend(status, detail: statusText)
                .titlebarHitTarget()

                McpStatusBadge(sessionID: record.id)
                    .titlebarHitTarget()
            }
        } else if record.provider == .uncoil {
            // Uncoil Auto has no MCP link of its own; what it can say is
            // whether the control plane its agents reach is up.
            McpControlPlaneBadge()
                .titlebarHitTarget()
        }
    }

    /// The controls that act on the session. Bare glyphs, like the window's
    /// own title-bar buttons; the run button stays a control rather than a
    /// menu item because its colour is a *state*, and the handoff button
    /// appears only when a login is about to stop the work — the worst moment
    /// to put an action one level further away.
    private var controls: some View {
        HStack(spacing: 2) {
            RunDefaultControl(project: project, onOpenLogs: onOpenProject)
                .titlebarHitTarget()

            if let usageAlert, usageAlert.state.isAlerting {
                ControlButton(
                    icon: .handoff,
                    help: String(localized: "Continue this task with another agent or account. The handoff carries the branch, uncommitted changes, and a summary of decisions; you choose the destination before anything starts."),
                    identifier: "session.handoffButton",
                    tint: usageAlert.state == .reached ? Theme.danger : Theme.warn
                ) {
                    handoff = usageAlert
                }
                .titlebarHitTarget()
            }

            // Everything else the session can be told to do. The same list is
            // the menu bar's Session menu, so each verb has one name and one
            // shortcut wherever it is reached from.
            SessionMenuButton(
                record: record,
                project: project,
                onRestart: onRestart,
                onHandoff: usageAlert.map { alert in { handoff = alert } }
            )
            .titlebarHitTarget()

            // Last, at the edge the panel opens from — and in the same place
            // whether it is open or not, like the sidebar's toggle.
            if record.provider == .uncoil {
                Rectangle().fill(Theme.border).frame(width: 1, height: 14)
                    .padding(.horizontal, 2)
                ControlButton(
                    iconName: "layout-sidebar-right",
                    help: agentsPanelVisible
                        ? String(localized: "Hide the agents panel (⌥⌘B)")
                        : String(localized: "Show the agents panel (⌥⌘B)"),
                    identifier: "session.agentsPanelToggle",
                    tint: agentsPanelVisible ? Theme.highlight : nil
                ) {
                    agentsPanelVisible.toggle()
                }
                .titlebarHitTarget()
            }
        }
    }

    /// The bar's own colour: the window's, lit faintly from the leading edge
    /// in the agent's colour, so a glance says whose session this is before
    /// any text is read.
    private var barBackground: some View {
        LinearGradient(
            colors: [record.provider.color.opacity(0.07), .clear],
            startPoint: .leading,
            endPoint: UnitPoint(x: 0.45, y: 0.5)
        )
        .background(Theme.bg)
    }

    /// Every session sharing this working tree — a tree has one checkout, so a
    /// switch moves all of them, not only the one whose header was clicked.
    private var treeSessions: [SessionRecord] {
        WorkingTree.sessions(
            at: workingDirectory, in: project, from: projectStore.sessions(for: project.id))
    }

    /// Set while anything in this tree is mid-turn, so a checkout asks before
    /// rewriting the files those agents are reasoning about.
    private var busyWarning: String? {
        let busy = treeSessions.filter { sessionStore.status(of: $0.id).isWorking }
        guard !busy.isEmpty else { return nil }
        if busy.count == 1 {
            return String(localized: "\(busy[0].displayTitle) is working in this tree")
        }
        return String(localized: "\(busy.count) sessions are working in this tree")
    }

    /// A checkout changes the files under every agent in the tree, and nothing
    /// else would tell them: an agent's view of the repository is whatever it
    /// read before. The note is typed into each session rather than sent as a
    /// turn, so it lands in the conversation without starting one.
    private func announceSwitch(to branch: String) {
        refreshBranch()
        let note = String(localized: "The working tree moved to branch \(branch).")
        for session in treeSessions where sessionStore.status(of: session.id).isKnownLive {
            Task {
                await TerminalRegistry.shared.submitText(
                    note, for: session.id, provider: session.provider,
                    namesTheSession: false)
            }
        }
    }

    private func refreshBranch() {
        let directory = workingDirectory
        Task {
            let resolved = await Task.detached(priority: .utility) {
                GitService.currentBranch(repoPath: directory)
            }.value
            await MainActor.run { branch = resolved }
        }
    }

    private var treeName: String {
        WorktreeNaming.name(forTreeAt: workingDirectory, projectRoot: project.rootPath)
    }

    private var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if workingDirectory.hasPrefix(home) {
            return "~" + workingDirectory.dropFirst(home.count)
        }
        return workingDirectory
    }
}

/// A square icon button in a session's control cluster.
enum ControlButtonIcon {
    case tabler(String)
    case handoff
}

struct ControlButton: View {
    let icon: ControlButtonIcon
    let help: String
    let identifier: String
    /// Resting icon colour; nil keeps the neutral dim/hover pair.
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                switch icon {
                case .tabler(let name):
                    TablerIcon(name: name, size: 13, color: tint ?? (hovering ? Theme.text : Theme.textDim))
                case .handoff:
                    HandoffIcon(color: tint ?? (hovering ? Theme.text : Theme.textDim))
                }
            }
                .frame(width: 26, height: 24)
                .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier(identifier)
        .infoHelp(help)
    }
}


/// `sheet(item:)` needs something identifiable; the evaluation itself is a
/// value with no identity of its own.
private struct HandoffRequest: Identifiable {
    let id = UUID()
    let evaluation: UsageAlert.Evaluation
}

extension ControlButton {
    init(iconName: String, help: String, identifier: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.init(icon: .tabler(iconName), help: help, identifier: identifier, tint: tint, action: action)
    }
}


/// A bare glyph button for the title bar: no box, a fill under the pointer.
struct TitleBarIconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 22, height: 22)
                .background(
                    hovering ? Theme.panelHover : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                )
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .infoHelp(help)
    }
}
