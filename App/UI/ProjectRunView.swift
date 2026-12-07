import AppKit
import SwiftUI

/// Run / Dev Preview area of the project dashboard: the configurations from
/// the repo-owned `.uncoil/run.json` with start/stop/restart, live status,
/// log tails, detection and an editor. The file is re-read on every appearance
/// and after every action, so edits made by agents (or by hand) show up
/// without any hidden app-side copy.
struct ProjectRunView: View {
    let project: Project
    @ObservedObject private var registry = RunRegistry.shared
    @State private var configurations: [RunConfiguration] = []
    @State private var problems: [String] = []
    @State private var detecting = false
    @State private var editing: RunConfiguration?
    @State private var expandedLogs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if !problems.isEmpty {
                problemsBanner
            }
            if configurations.isEmpty {
                emptyState
            } else {
                ForEach(configurations) { config in
                    RunConfigurationRow(
                        project: project,
                        config: config,
                        state: registry.state(project: project, configID: config.id),
                        showLog: expandedLogs.contains(config.id),
                        onToggleLog: { toggleLog(config.id) },
                        onEdit: { editing = config },
                        onReload: reload
                    )
                }
            }
        }
        .onAppear(perform: reload)
        .task {
            // Deterministic entry for a UI test, and for looking at a running
            // configuration without a click.
            guard let wanted = LaunchConfig.shared.runStart,
                  RunConfigFile.load(projectRoot: project.rootURL)
                      .configurations.contains(where: { $0.id == wanted })
            else { return }
            _ = await RunRegistry.shared.start(project: project, configID: wanted)
            reload()
        }
        .sheet(item: $editing) { config in
            RunConfigurationEditor(project: project, original: config, onSaved: reload)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("run.container")
    }

    private func reload() {
        let contents = RunConfigFile.load(projectRoot: project.rootURL)
        configurations = contents.configurations
        problems = contents.problems
    }

    private func toggleLog(_ id: String) {
        if !expandedLogs.insert(id).inserted { expandedLogs.remove(id) }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Run configurations")
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.text)
            Text(RunConfigFile.relativePath)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
                .textSelection(.enabled)
            Spacer()
            Button {
                detect()
            } label: {
                HStack(spacing: 5) {
                    TablerIcon(name: "radar-2", size: 12, color: Theme.textDim)
                    Text(detecting ? "Scanning…" : "Detect")
                        .font(Theme.mono(.body))
                        .foregroundStyle(Theme.textDim)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(detecting)
            .accessibilityIdentifier("run.detect")
            Button {
                editing = RunConfiguration(
                    id: "", name: "", command: "", source: .user
                )
            } label: {
                HStack(spacing: 5) {
                    TablerIcon(name: "plus", size: 12, color: Theme.textDim)
                    Text("New").font(Theme.mono(.body)).foregroundStyle(Theme.textDim)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("run.add")
        }
    }

    private func detect() {
        detecting = true
        Task { @MainActor in
            _ = await ProjectSetup.look(for: .run, in: project)
            detecting = false
            reload()
        }
    }

    private var problemsBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.warn)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warnSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No run configuration yet.")
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textDim)
            Text("“Detect” derives suggestions from the project's files; or write \(RunConfigFile.relativePath) by hand (or have an agent write it).")
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textFaint)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Theme.border, lineWidth: 1))
    }
}

/// Session header button that runs the project's default configuration: play
/// when idle, stop while starting/running. Hidden when the project has no
/// default (and no single obvious) configuration.
/// What the title bar's run button is doing, read off the run's status. One
/// button that changes shape, so the bar says what pressing it did:
/// a play glyph when there is nothing running, a spinner while it starts, a
/// stop glyph while it runs, and a warning when it failed — which opens the
/// log, since that is where the reason is.
enum RunButtonPhase: Equatable {
    case ready
    case starting
    case running
    /// Failed to start, or exited with a non-zero code.
    case failed(exitCode: Int32?)

    init(_ status: RunStatus) {
        switch status {
        case .idle: self = .ready
        case .starting: self = .starting
        case .running: self = .running
        case .failed: self = .failed(exitCode: nil)
        case .exited(let code): self = code == 0 ? .ready : .failed(exitCode: code)
        }
    }

    var iconName: String {
        switch self {
        case .ready: "player-play"
        case .starting: "loader-2"
        case .running: "player-stop"
        case .failed: "alert-circle"
        }
    }

    var isActive: Bool { self == .starting || self == .running }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    func help(_ name: String) -> String {
        switch self {
        case .ready: String(localized: "Run \(name)")
        case .starting: String(localized: "\(name) is starting — click to stop it")
        case .running: String(localized: "\(name) is running — click to stop it")
        case .failed(let code?): String(localized: "\(name) exited with code \(code) — click to read its log")
        case .failed(nil): String(localized: "\(name) failed to start — click to read its log")
        }
    }
}

struct RunDefaultControl: View {
    let project: Project
    /// Navigates to the project screen. nil on the project screen itself,
    /// where there is nowhere to go.
    var onOpenLogs: (() -> Void)?
    /// Shows the Run area directly, on the project screen itself — where a
    /// routed request would only be read the next time the page loads.
    var onShowRunArea: (() -> Void)?
    @ObservedObject private var registry = RunRegistry.shared
    @State private var busy = false

    var body: some View {
        // Read the file on render rather than caching in @State: an empty
        // conditional view never fires onAppear, which is exactly how a cached
        // copy stays nil forever. The file is tiny and header renders are rare
        // (status ticks), so the read is negligible — and edits made in the Run
        // tab or by an agent show up the next time the header draws.
        let configurations = RunConfigFile.load(projectRoot: project.rootURL).configurations
        if let config = RunConfigFile.defaultConfiguration(configurations) {
            let state = registry.state(project: project, configID: config.id)
            let phase = RunButtonPhase(state.status)
            RunPhaseButton(phase: phase, busy: busy, help: phase.help(config.name)) {
                switch phase {
                case .failed: openLogs()
                case .ready: perform { _ = await RunRegistry.shared.start(project: project, configID: config.id) }
                case .starting, .running: perform { await RunRegistry.shared.stop(project: project, configID: config.id) }
                }
            }
            .contextMenu {
                if phase.isActive {
                    Button("Stop \(config.name)") {
                        perform { await RunRegistry.shared.stop(project: project, configID: config.id) }
                    }
                    Button("Restart \(config.name)") {
                        perform { _ = await RunRegistry.shared.restart(project: project, configID: config.id) }
                    }
                } else {
                    Button("Run \(config.name)") {
                        perform { _ = await RunRegistry.shared.start(project: project, configID: config.id) }
                    }
                }
                if state.logFileURL != nil {
                    Button("Open Log", action: openLogs)
                }
            }

            // Straight to the output of the run this session sits beside —
            // while it runs. A failed run's warning already leads there, and a
            // run that never started has no log to read.
            if state.logFileURL != nil, !phase.isFailed {
                ControlButton(
                    iconName: "file-text",
                    help: String(localized: "Open the log of \(config.name)"),
                    identifier: "session.runLogsButton",
                    tint: state.containerHealth.isDegraded ? Theme.warn : nil
                ) {
                    openLogs()
                }
            }

            Rectangle().fill(Theme.border).frame(width: 1, height: 16)
        }
    }

    private func openLogs() {
        if let onShowRunArea {
            onShowRunArea()
            return
        }
        Router.shared.go(to: .project(project.id, area: .run))
        onOpenLogs?()
    }

    private func perform(_ work: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            await work()
            busy = false
        }
    }
}

/// The run button itself: the same box as the bar's other controls, its glyph
/// and colour following the phase, and a spinner in place of the glyph while
/// the run starts.
private struct RunPhaseButton: View {
    let phase: RunButtonPhase
    let busy: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    private var tint: Color {
        switch phase {
        case .ready: Theme.ok
        case .starting: Theme.textDim
        case .running: Theme.danger
        case .failed: Theme.danger
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if phase == .starting || busy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.55)
                } else {
                    TablerIcon(name: phase.iconName, size: 13, color: tint)
                }
            }
            .frame(width: 26, height: 24)
            .background(
                phase.isFailed
                    ? Theme.danger.opacity(hovering ? 0.22 : 0.12)
                    : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
            )
            .animation(Theme.Motion.quick, value: phase)
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("session.runButton")
        .accessibilityValue(Text(String(describing: phase)))
        .infoHelp(help)
    }
}

// MARK: - Row

private struct RunConfigurationRow: View {
    let project: Project
    let config: RunConfiguration
    let state: RunProcessState
    let showLog: Bool
    let onToggleLog: () -> Void
    let onEdit: () -> Void
    let onReload: () -> Void
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var busy = false
    @State private var inputText = ""
    @State private var showHistory = false
    @State private var repairNote: String?
    @State private var confirmingDelete = false

    private var statusColor: Color {
        switch state.status {
        case .running: Theme.ok
        case .starting: Theme.info
        case .failed: Theme.danger
        case .exited(let code): code == 0 ? Theme.textFaint : Theme.warn
        case .idle: Theme.textFaint
        }
    }

    var body: some View {
        StackedCard(showsDrawer: hasDrawer) {
            head
        } drawer: {
            drawer
        }
        .animation(Theme.Motion.standard, value: state.status)
        .animation(Theme.Motion.standard, value: showLog)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("run.row.\(config.id)")
    }

    /// What the configuration is, and the one button that starts or stops it.
    /// Everything that changes while it runs is in the drawer, so the head does
    /// not move under the pointer.
    private var head: some View {
        HStack(spacing: Theme.Space.snug) {
            StatusRing(state: ring, size: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(config.name)
                        .font(Theme.mono(.large))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if config.isDefault {
                        Text("default")
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.info)
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Theme.infoSurface, in: Capsule())
                    }
                }
                // The project root is where a command runs unless it says
                // otherwise; printing "· ." for it is a dot with no meaning.
                Text(config.cwd == "." ? config.command : "\(config.command)  ·  \(config.cwd)")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Theme.Space.snug)
            secondaryControls
            primaryControl
        }
    }

    /// A run's green is not a verdict: a dev server that is up is *live*, and
    /// the ring says so without the tick a finished, passing thing would carry.
    private var ring: StatusRing.State {
        switch state.status {
        case .idle: .idle
        case .starting: .running
        case .running: .live
        case .failed: .failed
        case .exited(let code): code == 0 ? .idle : .warned
        }
    }

    @ViewBuilder
    private var primaryControl: some View {
        if state.status == .running || state.status == .starting {
            GlyphActionButton(
                iconName: "player-pause",
                help: String(localized: "Stop"),
                identifier: "run.stop.\(config.id)",
                tint: Theme.warn
            ) {
                busy = true
                Task {
                    await RunRegistry.shared.stop(project: project, configID: config.id)
                    busy = false
                    onReload()
                }
            }
            .disabled(busy)
        } else {
            GlyphActionButton(
                iconName: "player-play",
                help: String(localized: "Start \(config.name)"),
                identifier: "run.start.\(config.id)",
                tint: Theme.ok
            ) {
                busy = true
                Task {
                    _ = await RunRegistry.shared.start(project: project, configID: config.id)
                    busy = false
                    onReload()
                }
            }
            .disabled(busy)
        }
    }

    /// Everything else the row can do, in the size those things deserve: one
    /// action is the point of the card, the rest are housekeeping.
    private var secondaryControls: some View {
        HStack(spacing: 2) {
            if state.status == .running || state.status == .starting {
                iconButton("refresh", id: "run.restart.\(config.id)") {
                    _ = await RunRegistry.shared.restart(project: project, configID: config.id)
                }
            }
            plainIconButton("history", id: "run.history.\(config.id)") {
                showHistory = true
            }
            .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                RunHistoryList(project: project, configID: config.id)
                    .sweepScrollers()
            }
            .dismissWithTransientPopups($showHistory)
            plainIconButton(
                "star", tint: config.isDefault ? Theme.warn : Theme.textDim,
                id: "run.default.\(config.id)"
            ) {
                try? RunConfigFile.setDefault(config.id, projectRoot: project.rootURL)
                onReload()
            }
            plainIconButton("pencil", id: "run.edit.\(config.id)", action: onEdit)
            plainIconButton("trash", id: "run.delete.\(config.id)") {
                confirmingDelete = true
            }
            // A live process would orphan silently if its row vanished —
            // stop first, same rule as the MCP `remove` action.
            .disabled(state.status == .running || state.status == .starting)
            .confirmationDialog(
                "Delete the '\(config.name)' configuration?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    let remaining = RunConfigFile.load(projectRoot: project.rootURL)
                        .configurations.filter { $0.id != config.id }
                    try? RunConfigFile.save(remaining, projectRoot: project.rootURL)
                    onReload()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removed from .uncoil/run.json; run history and logs stop.")
            }
        }
        .disabled(busy)
    }

    /// A configuration that has never been started, has nothing wrong with it
    /// and no containers behind it has nothing to put in a drawer.
    private var hasDrawer: Bool {
        state.status != .idle || state.issue != nil || !state.containers.isEmpty
            || !state.logTail.isEmpty
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            statusBar
            if showLog {
                logView
            } else if !state.logTail.isEmpty, state.status != .idle {
                // A living three-line pulse of the process without opening the
                // whole log — enough to see a compile tick or a crash line.
                Text(lastLines(state.logTail, 3))
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(3)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
            if let issue = state.issue {
                issueBanner(issue)
            }
            if !state.containers.isEmpty {
                containerStrip
            }
        }
    }

    /// The one line the run is judged by: what it is doing, what it is serving,
    /// and the way into its output.
    private var statusBar: some View {
        HStack(spacing: 6) {
            statusText
            if state.status == .running, let preview = config.previewURL,
               let url = URL(string: preview) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 4) {
                        TablerIcon(name: "external-link", size: 10, color: Theme.info)
                        Text(preview).font(Theme.mono(.small)).foregroundStyle(Theme.info)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(
                        Theme.infoSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    )
                }
                .buttonStyle(.pressable)
                .accessibilityIdentifier("run.preview.\(config.id)")
            }
            sourceBadge
            Spacer(minLength: Theme.Space.tight)
            Button(action: onToggleLog) {
                HStack(spacing: 5) {
                    Text(showLog ? "Hide output" : "Output")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textDim)
                    TablerIcon(
                        name: showLog ? "chevron-up" : "chevron-down", size: 12,
                        color: Theme.textDim
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("run.log.\(config.id)")
        }
        .frame(minHeight: 24)
    }

    /// The containers behind a Docker run, and what they add up to.
    ///
    /// Worth its own line because the row above it can say "running" while a
    /// container crash-loops: `docker compose up` stays alive through it, which
    /// is exactly the failure this makes visible.
    private var containerStrip: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(state.containerHealth.label)
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(state.containerHealth.isDegraded ? Theme.warn : Theme.textDim)
            ForEach(state.containers) { container in
                HStack(spacing: 5) {
                    Circle()
                        .fill(containerColor(container))
                        .frame(width: 5, height: 5)
                    Text(container.service.isEmpty ? container.name : container.service)
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textDim)
                    Text(container.health.isEmpty
                         ? container.state
                         : "\(container.state) · \(container.health)")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("run.containers.\(config.id)")
    }

    private func containerColor(_ container: DockerContainer) -> Color {
        if container.isRestarting || container.isUnhealthy { return Theme.warn }
        return container.isRunning ? Theme.ok : Theme.textFaint
    }

    private var sourceBadge: some View {
        Text(config.source.rawValue)
            .font(Theme.mono(.micro))
            .foregroundStyle(Theme.textFaint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Theme.statusSurface, in: Capsule())
    }

    private var statusText: some View {
        HStack(spacing: 5) {
            if state.status == .starting {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
            }
            Text(statusLabel)
                .font(Theme.mono(.small))
                .foregroundStyle(statusColor)
        }
    }

    private var statusLabel: String {
        switch state.status {
        case .idle: "ready"
        case .starting: "starting…"
        case .running: state.pid.map { "running · pid \($0)" } ?? "running"
        case .exited(let code): "bitti (\(code))"
        case .failed: "failed"
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if state.status == .running || state.status == .starting {
                iconButton("player-stop", tint: Theme.danger, id: "run.stop.\(config.id)") {
                    await RunRegistry.shared.stop(project: project, configID: config.id)
                }
                iconButton("refresh", id: "run.restart.\(config.id)") {
                    _ = await RunRegistry.shared.restart(project: project, configID: config.id)
                }
            } else {
                iconButton("player-play", tint: Theme.ok, id: "run.start.\(config.id)") {
                    _ = await RunRegistry.shared.start(project: project, configID: config.id)
                }
            }
            plainIconButton("history", id: "run.history.\(config.id)") {
                showHistory = true
            }
            .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                RunHistoryList(project: project, configID: config.id)
                    .sweepScrollers()
            }
            .dismissWithTransientPopups($showHistory)
            plainIconButton(
                "star", tint: config.isDefault ? Theme.warn : Theme.textDim,
                id: "run.default.\(config.id)"
            ) {
                try? RunConfigFile.setDefault(config.id, projectRoot: project.rootURL)
                onReload()
            }
            plainIconButton("file-text", id: "run.log.\(config.id)", action: onToggleLog)
            plainIconButton("pencil", id: "run.edit.\(config.id)", action: onEdit)
            plainIconButton("trash", id: "run.delete.\(config.id)") {
                confirmingDelete = true
            }
            // A live process would orphan silently if its row vanished —
            // stop first, same rule as the MCP `remove` action.
            .disabled(state.status == .running || state.status == .starting)
            .confirmationDialog(
                "Delete the '\(config.name)' configuration?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    let remaining = RunConfigFile.load(projectRoot: project.rootURL)
                        .configurations.filter { $0.id != config.id }
                    try? RunConfigFile.save(remaining, projectRoot: project.rootURL)
                    onReload()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removed from .uncoil/run.json; run history and logs stop.")
            }
        }
        .disabled(busy)
    }

    private func iconButton(
        _ icon: String, tint: Color? = nil, id: String, action: @escaping () async -> Void
    ) -> some View {
        Button {
            busy = true
            Task {
                await action()
                busy = false
                onReload()
            }
        } label: {
            TablerIcon(name: icon, size: 13, color: tint ?? Theme.textDim)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier(id)
    }

    private func plainIconButton(
        _ icon: String, tint: Color? = nil, id: String, action: @escaping () -> Void
    ) -> some View {
        // Bare, with the fill on hover: a row of filled boxes beside the one
        // large glyph that matters made every control look equally important.
        Button(action: action) {
            TablerIcon(name: icon, size: 13, color: tint ?? Theme.textDim)
                .frame(width: 26, height: 26)
                .background(.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier(id)
    }

    private func issueBanner(_ issue: RunIssue) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(issue.code)
                        .font(Theme.mono(.small, .semibold))
                        .foregroundStyle(Theme.danger)
                    Text(issue.hint)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textDim)
                        .textSelection(.enabled)
                }
                Spacer()
                Button {
                    let handed = RunRepair.dispatch(
                        project: project, config: config, issue: issue,
                        logTail: state.logTail, projectStore: projectStore,
                        language: settings.language.resolvedAgent()
                    )
                    repairNote = handed
                        ? "Sent to the agent"
                        : "No live agent — the prompt was copied to the clipboard"
                } label: {
                    HStack(spacing: 5) {
                        TablerIcon(name: "wand", size: 11, color: Theme.textOnHighlight)
                        Text("Fix with agent")
                            .font(Theme.mono(.small, .semibold))
                            .foregroundStyle(Theme.textOnHighlight)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Theme.highlight, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("run.repair.\(config.id)")
            }
            if let repairNote {
                Text(repairNote)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dangerSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
    }

    private func lastLines(_ text: String, _ count: Int) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(count).joined(separator: "\n")
    }

    private var logView: some View {
        VStack(spacing: 6) {
            ScrollView {
                Text(state.logTail.isEmpty ? "(no output yet)" : state.logTail)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uncoilScrollers()
                    .padding(8)
            }
            .frame(height: 220)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Theme.border, lineWidth: 1))
            if state.status == .running || state.status == .starting {
                HStack(spacing: 6) {
                    TextField("Send input to the process (r for Flutter, for example)", text: $inputText)
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.mono(.small))
                        .onSubmit(sendInput)
                        .accessibilityIdentifier("run.input.\(config.id)")
                    Button("Send", action: sendInput)
                        .font(Theme.mono(.small))
                }
            }
        }
    }

    private func sendInput() {
        guard !inputText.isEmpty else { return }
        RunRegistry.shared.sendInput(project: project, configID: config.id, text: inputText)
        inputText = ""
    }
}

// MARK: - History

private struct RunHistoryList: View {
    let project: Project
    let configID: String

    /// Loaded once per appearance and per run start/stop — `history` reads a
    /// file from disk, and this view's parent re-renders on every log chunk.
    @State private var entries: [RunHistoryEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Previous runs")
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.text)
            if entries.isEmpty {
                Text("No records yet.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
            }
            ForEach(entries) { entry in
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: entry.logFile))
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(entry.exitCode == nil
                                ? Theme.info
                                : (entry.exitCode == 0 ? Theme.ok : Theme.danger))
                            .frame(width: 6, height: 6)
                        Text(entry.startedAt.formatted(date: .abbreviated, time: .standard))
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textDim)
                        Spacer()
                        Text(entry.exitCode.map { "exit \($0)" }
                            ?? (entry.endedAt == nil ? "in progress" : "stopped"))
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the log file")
            }
        }
        .padding(12)
        .frame(width: 300)
        .task(id: configID) {
            entries = RunRegistry.shared.history(project: project, configID: configID)
        }
    }
}

// MARK: - Editor

private struct RunConfigurationEditor: View {
    let project: Project
    let original: RunConfiguration
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var id = ""
    @State private var name = ""
    @State private var command = ""
    @State private var cwd = "."
    @State private var envText = ""
    @State private var portsText = ""
    @State private var previewURL = ""
    @State private var readyPattern = ""
    @State private var dependsOnText = ""
    @State private var quitBehavior: RunQuitBehavior = .stopOnQuit
    @State private var error: String?

    private var isNew: Bool { original.id.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isNew ? "New run configuration" : "Edit the configuration")
                .font(Theme.mono(.large, .semibold))
                .foregroundStyle(Theme.text)

            field(String(localized: "id (slug)"), text: $id, disabled: !isNew)
            field(String(localized: "Name"), text: $name)
            field(String(localized: "Command"), text: $command)
            field(String(localized: "Working directory (relative to the root)"), text: $cwd)
            field(String(localized: "Env (KEY=value, one per line)"), text: $envText, axis: .vertical)
            field(String(localized: "Ports (comma-separated)"), text: $portsText)
            field(String(localized: "Preview URL"), text: $previewURL)
            field(String(localized: "Ready pattern (regex)"), text: $readyPattern)
            field(String(localized: "Dependencies (ids, comma-separated)"), text: $dependsOnText)

            Picker("When Uncoil quits", selection: $quitBehavior) {
                ForEach(RunQuitBehavior.allCases) { behavior in
                    Text(behavior.title).tag(behavior)
                }
            }
            .accessibilityIdentifier("run.editor.quitBehavior")

            if let error {
                Text(error).font(Theme.mono(.small)).foregroundStyle(Theme.danger)
            }

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { remove() }
                        .accessibilityIdentifier("run.editor.delete")
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("run.editor.save")
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear(perform: populate)
    }

    private func field(
        _ label: String, text: Binding<String>, disabled: Bool = false,
        axis: Axis = .horizontal
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Theme.mono(.small)).foregroundStyle(Theme.textFaint)
            TextField("", text: text, axis: axis)
                .textFieldStyle(.roundedBorder)
                .font(Theme.mono(.body))
                .disabled(disabled)
        }
    }

    private func populate() {
        id = original.id
        name = original.name
        command = original.command
        cwd = original.cwd
        envText = original.env.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        portsText = original.ports.map(String.init).joined(separator: ", ")
        previewURL = original.previewURL ?? ""
        readyPattern = original.readyPattern ?? ""
        dependsOnText = original.dependsOn.joined(separator: ", ")
        quitBehavior = original.quitBehavior
    }

    private func save() {
        let slug = id.trimmingCharacters(in: .whitespaces)
        guard !slug.isEmpty, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            error = String(localized: "id and command are required.")
            return
        }
        var env: [String: String] = [:]
        for line in envText.split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            env[String(line[line.startIndex..<equals]).trimmingCharacters(in: .whitespaces)] =
                String(line[line.index(after: equals)...])
        }
        let config = RunConfiguration(
            id: slug,
            name: name.isEmpty ? slug : name,
            command: command,
            cwd: cwd.isEmpty ? "." : cwd,
            env: env,
            ports: portsText.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) },
            previewURL: previewURL.isEmpty ? nil : previewURL,
            readyPattern: readyPattern.isEmpty ? nil : readyPattern,
            dependsOn: dependsOnText.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            isDefault: original.isDefault,
            source: .user,
            quitBehavior: quitBehavior,
            notes: original.notes,
            extra: original.extra
        )
        var all = RunConfigFile.load(projectRoot: project.rootURL).configurations
        if let index = all.firstIndex(where: { $0.id == slug }) {
            all[index] = config
        } else {
            all.append(config)
        }
        do {
            try RunConfigFile.save(all, projectRoot: project.rootURL)
            onSaved()
            dismiss()
        } catch {
            self.error = String(localized: "Could not be saved: \(error.localizedDescription)")
        }
    }

    private func remove() {
        let remaining = RunConfigFile.load(projectRoot: project.rootURL)
            .configurations.filter { $0.id != original.id }
        try? RunConfigFile.save(remaining, projectRoot: project.rootURL)
        onSaved()
        dismiss()
    }
}
