import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var settings: SettingsStore
    @Binding var selection: MainSelection?
    @Binding var selectedSessionIDs: Set<UUID>
    @Binding var showFolderPicker: Bool
    /// Which projects this window shows.
    let scope: WindowProjects
    /// Puts a project into this window. Anything that makes a project reachable
    /// from here goes through it, or the sidebar would hold a row for something
    /// the window does not list.
    let openProject: (UUID) -> Void
    /// Opens the command palette — what the pinned search field is for.
    var onOpenPalette: () -> Void = {}
    /// Home, or the pinned page shown instead; the list below the tiles
    /// follows it.
    @ObservedObject var navigation: ShellNavigation
    /// A pinned page's own sections, drawn in place of the project tree.
    var pageSidebar: (SidebarPinnedPrefs.Page) -> AnyView = { _ in AnyView(EmptyView()) }
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @Environment(\.openWindow) private var openWindow

    /// Agent CLIs with a newer version waiting, which is what the badge on the
    /// settings button counts. Only versions Uncoil has actually seen: a tool
    /// that can only be asked by running its own updater is not evidence of
    /// anything, and a badge counting those would show a number that never
    /// went down.
    private var pendingUpdates: [AgentProvider] { settings.pendingCLIUpdates }
    @EnvironmentObject private var usage: UsageStore
    /// A Claude account whose usage reading is waiting for the one-time folder
    /// approval. Counted on the same badge, because Settings is where it is fixed.
    private var usageTrustRequired: Bool { !usage.trustRequiredKeys.isEmpty }
    /// A legacy agent the user relies on, with its migration not yet done.
    private var pendingMigrations: [AgentProvider] { settings.pendingProviderMigrations }
    private var settingsBadgeCount: Int {
        SettingsAttention.badgeCount(
            pendingUpdates: pendingUpdates,
            usageTrustRequired: usageTrustRequired,
            pendingMigrations: pendingMigrations
        )
    }

    @State private var editingFolder: ProjectFolder?
    @State private var showCreateGroup = false
    @State private var showBulkDelete = false
    @State private var groupName = ""
    @State private var isMultiSelecting = false
    // Sheets and dialogs the row context menus ask for. They live here rather
    // than in the rows because a recycled row is the wrong owner for a window.
    @State private var blueprintProject: Project?
    @State private var importingProject: Project?
    /// Project getting a new, empty group from its context menu. Until now a
    /// group could only be born from a multi-selection.
    @State private var groupingProject: Project?
    @State private var renamingGroup: SessionGroup?
    @State private var renameValue = ""
    @State private var renamingSession: SessionRecord?
    @State private var deletingSession: SessionRecord?
    /// Closing Scratch removes the sessions in it, so it is asked about.
    @State private var confirmingScratchClose = false

    /// Projects the app knows about that this window is not showing.
    ///
    /// A clean window would otherwise be a dead end: the only way into a
    /// project it does not list would be to add its folder again, which is a
    /// file dialog to reach something already open one window over.
    private func newProjectFolder() {
        let highest = projectStore.sidebarRoots().count
        editingFolder = ProjectFolder(name: "", sortIndex: Double(highest))
    }

    private var elsewhere: [Project] {
        projectStore.visibleProjects.filter { !scope.contains($0.id) }
    }

    /// A window with none of its own projects: what to do next, then the
    /// projects other windows hold, as rows like the list's own — scrolling
    /// when there are many, rather than running off the bottom.
    @ViewBuilder
    private var emptySidebar: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            VStack(spacing: Theme.Space.hair) {
                Text(projectStore.projects.isEmpty ? "No projects yet" : "No projects in this window")
                    .font(Theme.ui(.body))
                    .foregroundStyle(Theme.textFaint)
                Button("Add a Project") { showFolderPicker = true }
                    .buttonStyle(GhostButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Theme.Space.roomy)

            if !elsewhere.isEmpty {
                Text("OPEN ONE YOU ALREADY HAVE")
                    .font(Theme.mono(.small, .semibold))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, SidebarIndent.outer + Theme.Space.tight)
                    .padding(.top, Theme.Space.tight)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(elsewhere) { project in
                            ElsewhereProjectRow(project: project) {
                                openProject(project.id)
                                selection = .project(project.id)
                            }
                        }
                    }
                    .padding(.horizontal, SidebarIndent.outer)
                    .padding(.bottom, Theme.Space.tight)
                    // Each row keeps its own identifier rather than lending a
                    // lone one to the scroll view around it.
                    .accessibilityElement(children: .contain)
                    .uncoilScrollers()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// How far the window's own title bar reaches into the content.
    static let titlebarClearance: CGFloat = 32

    private var settingsHelp: String {
        !pendingUpdates.isEmpty
            ? String(localized: "Settings — \(pendingUpdates.count) agent updates waiting")
            : usageTrustRequired
                ? String(localized: "Settings — usage reading needs a one-time approval")
                : String(localized: "Settings")
    }

    private var settingsBadgeLabel: String {
        pendingUpdates.isEmpty && usageTrustRequired
            ? String(localized: "Usage reading needs approval")
            : String(localized: "\(pendingUpdates.count) updates waiting")
    }

    /// The badge is a pointer, so the click follows it: one agent with an
    /// update opens that agent's page, several open the list that marks each.
    private func openSettings() {
        if let pane = SettingsAttention.pane(
            for: pendingUpdates,
            usageTrustRequired: usageTrustRequired,
            pendingMigrations: pendingMigrations
        ) {
            Router.shared.go(to: .settings(pane: pane))
        }
        openWindow(.settings)
    }

    private func openPinned(_ page: SidebarPinnedPrefs.Page) {
        navigation.open(page)
    }

    private func customizePinned() {
        Router.shared.go(to: .settings(pane: SettingsView.Pane.sidebarPages.id))
        openWindow(.settings)
    }

    private func openAttentionItem(_ item: AttentionItem) {
        if let sessionID = item.sessionID {
            selectedSessionIDs.removeAll()
            selection = .session(sessionID)
        } else if let projectID = item.projectID {
            selection = .project(projectID)
        }
    }

    /// Home's sidebar: the project tree and what acts on it.
    private var projectList: some View {
        VStack(spacing: 0) {
                SidebarOutline(
                    selection: $selection,
                    selectedSessionIDs: $selectedSessionIDs,
                    isMultiSelecting: isMultiSelecting,
                    scope: scope,
                    actions: SidebarRowActions(
                        openSessionWindow: { openWindow(.session, value: $0) },
                        customizeProject: { Router.shared.go(to: .projectSettings($0.id)) },
                        applyBlueprint: { blueprintProject = $0 },
                        importSessions: { importingProject = $0 },
                        createGroup: {
                            groupName = ""
                            groupingProject = $0
                        },
                        renameGroup: {
                            renameValue = $0.name
                            renamingGroup = $0
                        },
                        renameSession: {
                            renameValue = $0.displayTitle
                            renamingSession = $0
                        },
                        confirmDeleteSession: { deletingSession = $0 },
                        addProject: { showFolderPicker = true },
                        newScratchSession: { provider in
                            let record = projectStore.createScratchSession(
                                provider: provider,
                                accountID: settings.defaultAccount(for: provider)?.id
                            )
                            // A one-off session makes the Scratch workspace, which
                            // has to be in this window or its own session would
                            // open onto a sidebar with no row for it.
                            openProject(record.projectID)
                            selection = .session(record.id)
                        },
                        closeScratch: { confirmingScratchClose = true },
                        createProjectFolder: { newProjectFolder() },
                        editProjectFolder: { editingFolder = $0 },
                        createSubfolder: { parent in
                            let count = projectStore.sidebarChildren(of: parent).count
                            editingFolder = ProjectFolder(name: "", sortIndex: Double(count), parentID: parent)
                        },
                        confirmDeleteSelection: { showBulkDelete = true }
                    )
                )
                .overlay(alignment: .top) {
                    if scope.filter(projectStore.projects).isEmpty {
                        emptySidebar
                    }
                }

                if !selectedSessionIDs.isEmpty {
                    batchActions
                }

                ProviderNoticeBanner()
                OnboardingResumeRow()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // The window controls that used to sit here now live in the title
            // bar, in one place regardless of the sidebar. What is left is the
            // clearance the first row needs from it — shared with the detail
            // column, so a project's header bar starts on the same line as the
            // first project in the list.
            Spacer().frame(height: Self.titlebarClearance)

            // Pinned: the project tree scrolls under it, it does not move.
            SidebarPinnedPages(
                activePage: navigation.page,
                onOpenPalette: onOpenPalette,
                onOpen: openPinned,
                onCustomize: customizePinned
            )

            ZStack(alignment: .top) {
                if let page = navigation.page {
                    pageSidebar(page)
                        .id(page)
                        .padding(.top, Theme.Space.hair)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(ShellNavigation.pageTransition)
                } else {
                    projectList
                        .transition(ShellNavigation.homeTransition)
                }
            }
            .frame(maxHeight: .infinity)
            .clipped()


            SidebarFooterBar(
                settingsHelp: settingsHelp,
                settingsBadgeCount: settingsBadgeCount,
                settingsBadgeLabel: settingsBadgeLabel,
                isMultiSelecting: isMultiSelecting,
                onSettings: { openSettings() },
                onAddProject: { showFolderPicker = true },
                onNewFolder: { newProjectFolder() },
                onOpenAttention: { openAttentionItem($0) },
                onToggleMultiSelect: {
                    withAnimation(Theme.Motion.standard) {
                        isMultiSelecting.toggle()
                        if !isMultiSelecting {
                            selectedSessionIDs.removeAll()
                        }
                    }
                }
            ) {
                CompanionSidebarStatus()
            }
        }
        .sheet(item: $editingFolder) { folder in
            ProjectFolderSheet(folder: folder)
        }
        .alert("New Group", isPresented: $showCreateGroup) {
            TextField("Group name", text: $groupName)
            Button("Create") { createGroup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(selectedSessionIDs.count) sessions will move into this group.")
        }
        .confirmationDialog(
            "Delete \(selectedSessionIDs.count) sessions?",
            isPresented: $showBulkDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Sessions", role: .destructive) { deleteSelectedSessions() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running processes are closed; the recordings cannot be recovered.")
        }
        .sheet(item: $blueprintProject) { project in
            ApplyBlueprintSheet(project: project)
        }
        .sheet(item: $importingProject) { project in
            SessionImportSheet(project: project) { imported in
                guard !imported.isEmpty else { return }
                // Show what arrived: the project opens, and lands selected.
                CollapsedProjects.shared.set(project.id, collapsed: false)
                selection = .project(project.id)
            }
        }
        .alert("New Group", isPresented: isPresenting($groupingProject)) {
            TextField("Group name", text: $groupName)
            Button("Create") {
                guard let project = groupingProject,
                      let group = projectStore.createGroup(
                          projectID: project.id, name: groupName
                      ) else { return }
                selection = .group(group.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("An empty group is created; drag sessions into it.")
        }
        .alert("Rename Group", isPresented: isPresenting($renamingGroup)) {
            TextField("Group name", text: $renameValue)
            Button("Save") {
                let value = renameValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, let group = renamingGroup else { return }
                projectStore.updateGroup(group.id) { $0.name = value }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Session", isPresented: isPresenting($renamingSession)) {
            TextField("Session name", text: $renameValue)
            Button("Save") {
                guard let record = renamingSession else { return }
                projectStore.renameSession(record.id, to: renameValue)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it empty to name the session after its next prompt.")
        }
        .confirmationDialog(
            deletingSession.map { "Delete the \"\($0.displayTitle)\" session?" } ?? "",
            isPresented: isPresenting($deletingSession),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let record = deletingSession else { return }
                SessionActions(projects: projectStore, sessions: sessionStore).delete(record.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The running process is closed; the recording cannot be recovered.")
        }
        .confirmationDialog(
            scratchCloseTitle,
            isPresented: $confirmingScratchClose,
            titleVisibility: .visible
        ) {
            Button("Close", role: .destructive) {
                // Before it goes: the selection may be pointing into it, and a
                // highlighted row for something that no longer exists is worse
                // than landing nowhere.
                if let scratch = projectStore.scratchProject {
                    let inside = Set(projectStore.sessions(for: scratch.id).map(\.id))
                    switch selection {
                    case .project(scratch.id): selection = nil
                    case .session(let id) where inside.contains(id): selection = nil
                    default: break
                    }
                }
                projectStore.closeScratchWorkspace()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The folder itself is left alone — anything worth keeping is still in it. Scratch comes back the next time you open a one-off session.")
        }
    }

    private var scratchCloseTitle: String {
        let count = projectStore.scratchProject
            .map { projectStore.sessions(for: $0.id).count } ?? 0
        return count == 0
            ? String(localized: "Close Scratch?")
            : String(localized: "Close Scratch and its \(count) sessions?")
    }

    /// Presents an alert or dialog off an optional value, clearing it on dismiss.
    private func isPresenting<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } }
        )
    }

    private var selectedProjectIDs: Set<UUID> {
        Set(projectStore.sessions.filter {
            selectedSessionIDs.contains($0.id)
        }.map(\.projectID))
    }

    private var batchActions: some View {
        HStack(spacing: 8) {
            Text("\(selectedSessionIDs.count) selected")
                .font(Theme.mono(.small, .semibold))
                .foregroundStyle(Theme.text)
            Spacer()
            Button {
                groupName = ""
                showCreateGroup = true
            } label: {
                TablerIcon(name: "folder-plus", size: 13, color: Theme.text)
            }
            .buttonStyle(.plain)
            .disabled(selectedProjectIDs.count != 1)
            .help("Group the selected")
            .accessibilityIdentifier("sidebar.selection.createGroup")
            Button {
                showBulkDelete = true
            } label: {
                TablerIcon(name: "trash", size: 13, color: Theme.danger)
            }
            .buttonStyle(.plain)
            .help("Delete the selected")
            .accessibilityIdentifier("sidebar.selection.delete")
            Button {
                selectedSessionIDs.removeAll()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
            }
            .buttonStyle(.plain)
            .help("Clear the selection")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.panelActive)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    private func createGroup() {
        guard let projectID = selectedProjectIDs.first,
              selectedProjectIDs.count == 1,
              let group = projectStore.createGroup(projectID: projectID, name: groupName)
        else { return }
        projectStore.assignSessions(selectedSessionIDs, to: group.id)
        selection = .group(group.id)
        selectedSessionIDs.removeAll()
    }

    private func deleteSelectedSessions() {
        let projectID = selectedProjectIDs.first
        SessionActions(projects: projectStore, sessions: sessionStore).delete(selectedSessionIDs)
        if case .session(let id) = selection, selectedSessionIDs.contains(id) {
            selection = projectID.map(MainSelection.project)
        }
        selectedSessionIDs.removeAll()
    }
}

private extension View {
    /// `sheet(item:)` for a plain optional, so a row's context menu can raise a
    /// sheet the sidebar owns.
    func sheet<Value: Identifiable, Content: View>(
        item: Binding<Value?>,
        @ViewBuilder content: @escaping (Value) -> Content
    ) -> some View {
        sheet(isPresented: Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )) {
            if let value = item.wrappedValue {
                content(value)
            }
        }
    }
}

// MARK: - Hierarchy metrics

/// The one place the sidebar's nesting is defined.
///
/// Sessions used to sit at almost the same inset as the project above them, so a
/// project and its sessions read as one flat list. Depth now buys both an indent
/// and a hairline that ties a child to the row it belongs to.
enum SidebarIndent {
    /// Inset of everything in the sidebar from its edges — the list's rows
    /// and the pinned tiles above them alike, so their edges line up.
    static let outer: CGFloat = 8
    /// Corner of every sidebar surface: a row's highlight, a pinned tile, the
    /// search field. One value, so the list and the tiles read as one sidebar
    /// rather than two kinds of control. They are standalone surfaces on the
    /// sidebar's background, so they take the panel step.
    static let radius: CGFloat = Theme.Radius.panel
    /// Half of a row's leading glyph — where the hairline tying a row to its
    /// parent sits, so it drops from the middle of the parent's icon.
    static let glyphCentre: CGFloat = 7
    /// Content inset per depth, measured from the cell's leading edge.
    ///
    /// A project sits close to the edge: indentation exists to show what belongs
    /// to what, and a top-level row belongs to nothing.
    static func leading(depth: Int) -> CGFloat {
        4 + CGFloat(max(0, depth)) * 12
    }

    /// Where the connecting hairlines sit for a row at this depth. A session
    /// inside a group gets two: its project's and its group's.
    static func rails(depth: Int) -> [CGFloat] {
        (0..<max(0, depth)).map { outer + leading(depth: $0) + glyphCentre }
    }
}

/// The hairlines that tie a row to the project — and group — it lives under.
private struct IndentRails: View {
    let depth: Int

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(SidebarIndent.rails(depth: depth), id: \.self) { x in
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1)
                    .padding(.leading, x)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The pinned marker.
///
/// It was drawn as `pinned-filled`, a name the bundled outline font does not
/// have — and `TablerIcon` falls back to a dot for an unknown name, which is why
/// pinning showed a yellow dot instead of a pin. The filled set is not bundled;
/// `pinned` is the glyph that actually exists and reads as a stuck pin.
/// The pin, in one icon and one colour.
///
/// It was drawn with `TablerIcon(name: "pinned-filled")` — a name the bundled
/// font does not have, because that font is the outline set and carries no
/// filled variants at all, and an unknown name silently falls back to a dot.
/// That is what showed up as a yellow dot. Pinned state is the *same* pin,
/// filled, in the same colour as the unpinned one; SF Symbols has that pair, the
/// bundled font does not.
struct PinMark: View {
    let isPinned: Bool
    var size: CGFloat = 11
    var color: Color = Theme.textFaint

    var body: some View {
        Image(systemName: isPinned ? "pin.fill" : "pin")
            .font(.system(size: size))
            .foregroundStyle(color)
    }
}

/// The sidebar's bottom bar: settings, add project, new folder and the
/// Attention Center on the left; multiple selection and collapse-all on the
/// right; and, immediately left of those, the Watch & iPhone status dot.
///
/// The dot takes no layout space of its own. It is drawn over the trailing
/// end of the spacer, and only when the spacer is wide enough to hold it, so
/// at a narrow sidebar it gives way instead of pushing or clipping a button —
/// every button sits exactly where it would without it.
struct SidebarFooterBar<Status: View>: View {
    let settingsHelp: String
    let settingsBadgeCount: Int
    let settingsBadgeLabel: String
    let isMultiSelecting: Bool
    let onSettings: () -> Void
    let onAddProject: () -> Void
    let onNewFolder: () -> Void
    let onOpenAttention: (AttentionItem) -> Void
    let onToggleMultiSelect: () -> Void
    @ViewBuilder let status: () -> Status

    var body: some View {
        HStack(spacing: 2) {
            RailButton(iconName: "settings", help: settingsHelp, action: onSettings)
                .countBadge(settingsBadgeCount, label: settingsBadgeLabel)
                .accessibilityIdentifier("sidebar.settingsButton")
            RailButton(iconName: "plus", help: String(localized: "Add a project"), action: onAddProject)
                .accessibilityIdentifier("sidebar.addProjectButton")
            RailButton(iconName: "folder-plus", help: String(localized: "New Project Folder"), action: onNewFolder)
                .accessibilityIdentifier("sidebar.addProjectFolderButton")
            AttentionRailButton(onOpen: onOpenAttention)
            Spacer()
                .overlay(alignment: .trailing) {
                    ViewThatFits(in: .horizontal) {
                        status()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            RailButton(
                iconName: "list-check",
                help: isMultiSelecting ? String(localized: "Turn off multiple selection") : String(localized: "Select several"),
                isOn: isMultiSelecting,
                action: onToggleMultiSelect
            )
            .accessibilityIdentifier("sidebar.multiSelectButton")
            .accessibilityValue(isMultiSelecting ? "On" : "Off")
            CollapseAllButton()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

struct RailButton: View {
    let iconName: String
    var help: String = ""
    /// Drawn as engaged — the multi-select toggle is the one rail button that
    /// has a state rather than just an action.
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            TablerIcon(
                name: iconName,
                size: 12,
                color: isOn ? Theme.highlight : (hovering ? Theme.text : Theme.textDim)
            )
            .frame(width: 20, height: 20)
            .background(
                isOn ? Theme.panelActive : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
            )
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .infoHelp(help)
    }
}

/// Hide/show the sidebar, and open the command palette.
///
/// Lives in the sidebar when there is one and beside the traffic lights when
/// there is not: a control that hides a surface cannot be the first casualty of
/// hiding it, or there is no way back except the menu bar.
struct WindowControlsCluster: View {
    var navigation: ShellNavigation? = nil
    var settings: SettingsStore? = nil
    var onOpenPalette: () -> Void
    /// How many buttons are showing, so the title-bar accessory can fit them.
    var onButtonCount: (Int) -> Void = { _ in }
    @AppStorage("sidebarVisible") private var sidebarVisible = true

    var body: some View {
        if let navigation, let settings {
            Cluster(
                navigation: navigation,
                settings: settings,
                sidebarVisible: $sidebarVisible,
                onOpenPalette: onOpenPalette,
                onButtonCount: onButtonCount
            )
        } else {
            HStack(spacing: 2) {
                SidebarToggleButton(sidebarVisible: $sidebarVisible)
                PaletteButton(action: onOpenPalette)
            }
        }
    }

    /// Only the buttons that do something nothing else on screen does: Home
    /// away from home, and search while the sidebar's own search field is
    /// out of sight.
    private struct Cluster: View {
        @ObservedObject var navigation: ShellNavigation
        @ObservedObject var settings: SettingsStore
        @Binding var sidebarVisible: Bool
        let onOpenPalette: () -> Void
        let onButtonCount: (Int) -> Void

        private var showsHome: Bool { !navigation.isHome }
        private var showsSearch: Bool {
            !(sidebarVisible && settings.sidebarPinned.showsSearch)
        }
        private var count: Int { 1 + (showsHome ? 1 : 0) + (showsSearch ? 1 : 0) }

        var body: some View {
            HStack(spacing: 2) {
                SidebarToggleButton(sidebarVisible: $sidebarVisible)
                if showsHome {
                    ShellHomeButton(navigation: navigation)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                if showsSearch {
                    PaletteButton(action: onOpenPalette)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(Theme.Motion.quick, value: count)
            .onAppear { onButtonCount(count) }
            .onChange(of: count) { onButtonCount($0) }
        }
    }
}

private struct SidebarToggleButton: View {
    @Binding var sidebarVisible: Bool

    var body: some View {
        RailButton(
            iconName: "layout-sidebar",
            help: sidebarVisible ? String(localized: "Hide the sidebar") : String(localized: "Show the sidebar")
        ) {
            withAnimation(Theme.Motion.standard) {
                sidebarVisible.toggle()
            }
        }
        .accessibilityIdentifier("sidebar.toggleButton")
    }
}

private struct PaletteButton: View {
    let action: () -> Void

    var body: some View {
        RailButton(iconName: "search", help: String(localized: "Open the command palette (⌘K)"), action: action)
            .accessibilityIdentifier("sidebar.paletteButton")
    }
}

/// A project another window holds, offered in an empty one: drawn like a
/// project row, so it reads as "this list, from over there".
private struct ElsewhereProjectRow: View {
    let project: Project
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.tight) {
                ProjectIcon(project: project, size: 13)
                    .frame(width: 16)
                Text(project.name)
                    .font(Theme.mono(.body))
                    .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if hovering {
                    TablerIcon(name: "plus", size: 11, color: Theme.textDim)
                }
            }
            .padding(.horizontal, Theme.Space.tight)
            .frame(height: 30)
            .background(
                hovering ? Theme.panelHover : .clear,
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .infoHelp(String(localized: "Open \(project.name) in this window"))
        .accessibilityIdentifier("sidebar.openExisting.\(project.name)")
    }
}

// MARK: - Project row

/// A project row.
///
/// Selection, dragging, reordering and the context menu belong to the outline
/// view that hosts this; what stays here is the design, the hover reveal, and
/// the two controls that are genuinely the row's own. The project is read from
/// the store by id so a rename or a pin redraws this row without the outline
/// view needing to hear about it.
struct ProjectRowView: View {
    let projectID: UUID
    let isFirst: Bool
    @Binding var selection: MainSelection?
    let actions: SidebarRowActions
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var hovering = false
    /// The launcher, revealed only once the pointer has rested on the row.
    /// Shown the instant the pointer arrived, it appeared under a click that
    /// was aimed at the project and started an agent instead.
    @State private var showsLauncher = false
    @ObservedObject private var collapsedStore = CollapsedProjects.shared

    /// How long the pointer rests on a row before its launcher appears.
    static let launcherDwell: Duration = .milliseconds(350)

    private var project: Project? {
        projectStore.projects.first { $0.id == projectID }
    }

    private var sessionsCollapsed: Bool {
        collapsedStore.contains(projectID)
    }

    private var isProjectSelected: Bool {
        selection == .project(projectID)
    }

    private var childCount: Int {
        projectStore.sessions(for: projectID).count
    }

    var body: some View {
        if let project {
            HStack(spacing: 8) {
                ProjectIcon(project: project)
                Text(project.name)
                    .font(Theme.mono(.large, .medium))
                    // Uncoil's own folder, not one of the user's projects: it
                    // is reachable and it does not read as work.
                    .foregroundStyle(project.isScratchWorkspace ? Theme.textDim : Theme.text)
                    .lineLimit(1)
                if project.isPinned == true, !project.isScratchWorkspace {
                    PinMark(isPinned: true, size: 10, color: Theme.textDim)
                        .help("Pinned")
                }
                // Nothing follows the name inline but the run mark: the
                // launcher owns the trailing edge and the name stops short of it.
                Spacer(minLength: 8)
                if !showsLauncher {
                    SidebarRunIndicator(projectIDs: [projectID])
                        .padding(.trailing, sessionsCollapsed && childCount > 0 ? 18 : 0)
                }
            }
            .padding(.leading, SidebarIndent.leading(depth: 0))
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            // The launcher rides above the row rather than sitting in the
            // stack: laid out inline it grew the row whenever it appeared —
            // the whole list twitched — and reserving its width truncated
            // every project name for good.
            //
            // Shown while the row is under the pointer, and swapped with the
            // folded count, which is what the row has to say the rest of the
            // time. There is no disclosure chevron: clicking the project is
            // what opens and closes it, so the row's whole width is the
            // target instead of an 8pt mark at the far edge.
            .overlay(alignment: .trailing) {
                Group {
                    if showsLauncher {
                        AgentLauncherStrip(project: project, selection: $selection, chrome: .inline)
                            .transition(.opacity)
                    } else if sessionsCollapsed, childCount > 0 {
                        // Folded, the project says how much it is holding back.
                        Text("\(childCount)")
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .padding(.trailing, 4)
                .animation(Theme.Motion.quick, value: showsLauncher)
            }
            .task(id: hovering) {
                guard hovering else {
                    showsLauncher = false
                    return
                }
                try? await Task.sleep(for: Self.launcherDwell)
                if !Task.isCancelled, hovering { showsLauncher = true }
            }
            .background(
                isProjectSelected ? Theme.highlightMuted : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
            .padding(.horizontal, SidebarIndent.outer)
            // Sections used to be separated by the stack's own padding; as
            // outline rows they carry the gap themselves.
            .padding(.top, isFirst ? 0 : 6)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sidebar.project.\(project.name)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { selection = .project(projectID) }
        }
    }

}

/// Persisted per-project "sessions hidden" state, observable so the
/// collapse-all rail button updates every section at once.
@MainActor
final class CollapsedProjects: ObservableObject {
    static let shared = CollapsedProjects()
    private static let key = "collapsedProjects"

    @Published private(set) var ids: Set<String>

    private init() {
        ids = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    func contains(_ id: UUID) -> Bool { ids.contains(id.uuidString) }

    /// The same set as ids, as the tree wants it. Stored as strings because
    /// that is what user defaults can hold.
    var projectIDs: Set<UUID> { Set(ids.compactMap(UUID.init(uuidString:))) }

    func set(_ id: UUID, collapsed: Bool) {
        if collapsed { ids.insert(id.uuidString) } else { ids.remove(id.uuidString) }
        persist()
    }

    func setAll(_ projectIDs: [UUID], collapsed: Bool) {
        if collapsed {
            ids.formUnion(projectIDs.map(\.uuidString))
        } else {
            ids.subtract(projectIDs.map(\.uuidString))
        }
        persist()
    }

    func allCollapsed(_ projectIDs: [UUID]) -> Bool {
        !projectIDs.isEmpty && projectIDs.allSatisfy { ids.contains($0.uuidString) }
    }

    private func persist() {
        UserDefaults.standard.set(Array(ids), forKey: Self.key)
    }
}

// MARK: - Group row

/// A session group's header row. The chevron collapses it; the outline view
/// takes care of what the collapse means for the rows below.
struct SessionGroupRowView: View {
    let groupID: UUID
    let isSelected: Bool
    let actions: SidebarRowActions
    @EnvironmentObject private var projectStore: ProjectStore
    @ObservedObject private var collapsedGroups = CollapsedGroups.shared
    @State private var hovering = false

    private var group: SessionGroup? {
        projectStore.sessionGroups.first { $0.id == groupID }
    }

    private var isExpanded: Bool { !collapsedGroups.contains(groupID) }

    var body: some View {
        if let group {
            HStack(spacing: 7) {
                Button {
                    withAnimation(Theme.Motion.standard) {
                        collapsedGroups.toggle(groupID)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                        .foregroundStyle(Theme.textFaint)
                        // Same target as the project row's chevron — the two sit
                        // in the same list and should not aim differently.
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                        .padding(.horizontal, -5)
                }
                .buttonStyle(.pressable)
                TablerIcon(name: "folder", size: 12, color: Theme.textDim)
                Text(group.name)
                    .font(Theme.mono(.body, .semibold))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                Spacer()
                Text("\(projectStore.sessions(in: groupID).count)")
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.leading, SidebarIndent.leading(depth: 1))
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .background(
                isSelected ? Theme.highlightMuted : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
            .onHover { hovering = $0 }
            .padding(.horizontal, SidebarIndent.outer)
            .overlay(alignment: .leading) { IndentRails(depth: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sidebar.group.\(group.name)")
        }
    }
}

// MARK: - Load more row

/// Closes a sidebar list that pages its sessions. "Load more" shows the next
/// page while some are held back; "Show less" folds the list back to its first
/// page once more than that is showing. Buttons rather than a selectable row:
/// pressing either leaves the selection where it was.
struct SidebarLoadMoreRow: View {
    let hiddenCount: Int
    let canShowLess: Bool
    let pageSize: Int
    let depth: Int
    let loadMore: () -> Void
    let showLess: () -> Void

    private var nextPage: Int {
        pageSize > 0 ? min(pageSize, hiddenCount) : hiddenCount
    }

    var body: some View {
        HStack(spacing: 6) {
            if hiddenCount > 0 {
                PagingButton(
                    title: String(localized: "Load more"),
                    chevron: "chevron.down",
                    detail: String(localized: "\(hiddenCount) more"),
                    action: loadMore
                )
                .help(String(localized: "Show the next \(nextPage) of \(hiddenCount) hidden sessions"))
                .accessibilityIdentifier("sidebar.loadMore")
            }
            Spacer(minLength: 8)
            if canShowLess {
                PagingButton(
                    title: String(localized: "Show less"),
                    chevron: "chevron.up",
                    detail: nil,
                    action: showLess
                )
                .help(String(localized: "Fold the list back to its first \(pageSize) sessions"))
                .accessibilityIdentifier("sidebar.showLess")
            }
        }
        .padding(.leading, SidebarIndent.leading(depth: depth))
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .padding(.horizontal, SidebarIndent.outer)
        .overlay(alignment: .leading) { IndentRails(depth: depth) }
    }

    private struct PagingButton: View {
        let title: String
        let chevron: String
        let detail: String?
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: chevron)
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 14)
                    Text(title)
                        .font(Theme.mono(.body, .medium))
                    if let detail {
                        Text(detail)
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .onHover { hovering = $0 }
        }
    }
}

// MARK: - Session row

/// A session row. The whole row is the drag source now — the grip is the
/// affordance for it rather than the only place it works.
struct SessionRowView: View {
    let sessionID: UUID
    /// 1 directly under a project, 2 inside one of its groups, and one deeper
    /// per level of sub-agent.
    let depth: Int
    /// Spawned by another session through the control plane. Indent alone does
    /// not say so — a sub-agent sits at the same inset as a grouped session.
    var isChild = false
    let isSelected: Bool
    let isMultiSelected: Bool
    let showsSelectionControl: Bool
    @Binding var selectedSessionIDs: Set<UUID>
    let actions: SidebarRowActions
    @ObservedObject private var titles = SessionTitlePresentation.shared
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var hovering = false
    @ObservedObject private var attentionMotion = AttentionMotion.shared
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.attentionReducesMotion) private var forcedReduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    private var record: SessionRecord? {
        projectStore.sessions.first { $0.id == sessionID }
    }

    private var status: AgentSessionStatus {
        sessionStore.status(of: sessionID)
    }

    /// How this row is marked, from the one resolver every surface uses.
    private var appearance: AttentionAppearance {
        sessionStore.attentionAppearance(
            for: sessionID,
            settings: attentionMotion.settings,
            environment: attentionMotion.environment(
                reduceMotion: reduceMotion,
                increaseContrast: contrast == .increased
            )
        )
    }

    /// The colour of what it is waiting for — by default the same one the
    /// status orb uses, so the row and the orb never disagree.
    private func attentionColor(_ appearance: AttentionAppearance) -> Color {
        guard let trigger = appearance.trigger else { return .clear }
        return appearance.color.resolved(trigger: trigger, status: status)
    }

    /// VoiceOver hears what the colour says.
    private var accessibilityValue: String {
        AttentionResolver.accessibilityValue(
            status: status,
            unread: sessionStore.attentionLedger.unread(sessionID) != nil
        )
    }

    var body: some View {
        if let record {
            let rowAppearance = appearance
            HStack(spacing: 6) {
                if showsSelectionControl {
                    Button {
                        if selectedSessionIDs.contains(sessionID) {
                            selectedSessionIDs.remove(sessionID)
                        } else {
                            selectedSessionIDs.insert(sessionID)
                        }
                    } label: {
                        Image(systemName: isMultiSelected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12))
                            .foregroundStyle(isMultiSelected ? Theme.highlight : Theme.textFaint)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityIdentifier("sidebar.select.\(record.title)")
                }

                HStack(spacing: 8) {
                    // The grip is gone: it existed because SwiftUI could not
                    // drag a row, so a session needed one spot that could. The
                    // whole row is the drag source now, and in a sidebar this
                    // narrow those 18 points are worth more as title than as a
                    // decoration. Its identifier stays here, on the row's first
                    // element, so a drag still starts from the same place.
                    if isChild {
                        // Marks the row as work another agent handed out. Faint
                        // on purpose: it qualifies the session, it is not its
                        // status.
                        TablerIcon(name: "corner-down-right", size: 9, color: Theme.textFaint)
                            .accessibilityIdentifier("sidebar.session.child.\(record.title)")
                    }
                    ProviderMark(provider: record.provider, size: 11)
                        .opacity(status == .terminated ? 0.45 : 1)
                        .accessibilityIdentifier("sidebar.drag.\(record.title)")
                        .help("Drag onto a group to move it; drop outside the window to open it in a new one")
                    Text(titles.title(for: record))
                        .infoHelp(titles.title(for: record))
                        .task(id: "\(record.title)|\(record.providerSessionID ?? "")|\(record.accountID?.uuidString ?? "")") {
                            if let project = projectStore.projects.first(where: { $0.id == record.projectID }) {
                                await titles.resolve(record, project: project, settings: settings)
                            }
                        }
                        .font(Theme.mono(.body))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                        .foregroundStyle(status == .terminated ? Theme.textDim : Theme.text)
                        .lineLimit(1)
                    if record.isPinned == true || hovering {
                        PinButton(record: record)
                    }
                    StatusOrb(status: status, size: 11)
                        .padding(3)
                        .contentShape(Rectangle())
                        .padding(-3)
                        .statusLegend(status, detail: sessionStore.detail(of: sessionID))
                    Text(RelativeClock.short(since: record.lastActivityAt))
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .frame(width: 34, alignment: .trailing)
                }
                // A container element, not a combined one: without this the
                // identifier is copied onto every label inside and the row
                // matches several times over; with `.combine` the pin button
                // would stop being addressable on its own.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("sidebar.session.\(record.title)")
                // The highlight is a background colour, which no test and no
                // screen reader can see. The trait says it out loud — and a row
                // keeping a stale highlight was a real bug.
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                // Colour is never the only signal: the state, and whether it
                // is unread, are spoken too.
                .accessibilityValue(accessibilityValue)
            }
            .padding(.leading, SidebarIndent.leading(depth: depth))
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            // Selection is the highlight's muted surface, not a grey one: the
            // palette carries a pair for exactly this, and grey-on-grey made a
            // selected row hard to find at a glance.
            .background(
                isSelected ? Theme.highlightMuted : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SidebarIndent.radius)
                    .strokeBorder(isSelected ? Theme.highlightBorder : .clear, lineWidth: 1)
            )
            // A session that stopped to ask something has to be findable
            // without reading the list: it is marked per its trigger's rule —
            // indicator, colour, motion — and every marked row moves on one
            // shared clock, within the list's animation budget.
            .attentionIndicator(
                rowAppearance,
                color: attentionColor(rowAppearance),
                settings: attentionMotion.settings,
                moving: rowAppearance.animate && sessionStore.animatingAttention.contains(sessionID),
                occurredAt: sessionStore.attentionLedger.entry(sessionID).occurredAt,
                leadingInset: SidebarIndent.leading(depth: depth)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
            .padding(.horizontal, SidebarIndent.outer)
            .overlay(alignment: .leading) { IndentRails(depth: depth) }
            .onHover { hovering = $0 }
        }
    }
}

private struct PinButton: View {
    let record: SessionRecord
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var hovering = false

    private var isPinned: Bool { record.isPinned == true }

    var body: some View {
        Button {
            projectStore.togglePin(record.id)
        } label: {
            // Same icon, same colour language, whether it is a button to pin
            // with or the mark saying it is pinned — only filled or not.
            PinMark(
                isPinned: isPinned,
                size: 10,
                color: isPinned ? Theme.textDim : (hovering ? Theme.text : Theme.textFaint)
            )
            .frame(width: 14, height: 14)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("sidebar.pin.\(record.title)")
        .help(isPinned ? "Unpin" : "Pin")
    }
}

/// Rail button: hide/show the session lists of every project at once.
private struct CollapseAllButton: View {
    @EnvironmentObject private var projectStore: ProjectStore
    @ObservedObject private var collapsedStore = CollapsedProjects.shared
    @State private var hovering = false

    private var allCollapsed: Bool {
        collapsedStore.allCollapsed(projectStore.projects.map(\.id))
    }

    var body: some View {
        Button {
            withAnimation(Theme.Motion.standard) {
                collapsedStore.setAll(projectStore.projects.map(\.id), collapsed: !allCollapsed)
            }
        } label: {
            TablerIcon(
                name: allCollapsed ? "layout-navbar-expand" : "layout-navbar-collapse",
                size: 12,
                color: hovering ? Theme.text : Theme.textDim
            )
            .frame(width: 20, height: 20)
            .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("sidebar.collapseAllButton")
        .help(allCollapsed ? "Show all sessions" : "Hide all sessions")
    }
}

/// Start an agent in this project, without choosing anything first.
///
/// A pill that appears over the project row while the pointer is on it: one
/// mark per agent in the user's own Quick Launch order, resolved against what
/// is installed, because an agent that is not on the machine is a button that
/// can only fail. The mark *is* the answer to "which one" — a menu would make
/// the common case, the agent you always use in the project in front of you,
/// cost a click and a read.
///
/// At the end of the row, once the pill itself is under the pointer, a plus:
/// every agent Uncoil can run, including the ones left out of Quick Launch and
/// the plain terminal. It appears there rather than sitting in the pill all the
/// time so that the marks stay the thing the eye lands on, and it is at the end
/// because that is where the pointer already is once it has read them.
struct AgentLauncherStrip: View {
    enum Chrome {
        /// A pill of its own, for rows that have room around it.
        case card
        /// No frame: the marks sit on the row's own hover surface, faded in
        /// from the left so they never collide with the name beneath them.
        case inline
    }

    let project: Project
    var worktreePath: String?
    @Binding var selection: MainSelection?
    var chrome: Chrome = .card

    /// Clicks are ignored for a moment after the strip appears. A click
    /// already on its way to the row underneath would otherwise land on a
    /// mark that was not there when it was aimed.
    static let armingDelay: TimeInterval = 0.25
    @State private var appearedAt = Date()

    private var isArmed: Bool {
        // UI tests click the moment a control exists; the guard is against a
        // hand already in motion, which a test does not have.
        LaunchConfig.shared.isUITesting
            || Date().timeIntervalSince(appearedAt) >= Self.armingDelay
    }

    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var hovering = false

    /// Everything else: what Quick Launch leaves out, and the plain shell.
    private var rest: [AgentProvider] {
        settings.offeredSessionKinds.filter { !settings.launcherProviders.contains($0) }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(settings.launcherProviders) { provider in
                LauncherButton(provider: provider) {
                    guard isArmed else { return }
                    launch(provider)
                }
                    // Clicking starts the default login, which is the common
                    // case and stays one click. Right-click is where a second
                    // login lives, so the common case does not pay for the rare
                    // one.
                    .contextMenu { logins(for: provider) }
            }
            // The plus keeps its place whether it is shown or not: only its
            // opacity follows the hover. Inserting it into the stack made the
            // trailing-aligned pill grow leftwards, so every mark slid out from
            // under the cursor at the moment it was aimed at.
            Group {
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1, height: 12)
                    .padding(.horizontal, 1)
                moreMenu
            }
            .opacity(hovering || chrome == .inline ? 1 : 0)
            .allowsHitTesting(hovering || chrome == .inline)
        }
        .padding(chrome == .card ? 3 : 1)
        .background { background }
        .overlay {
            if chrome == .card {
                Capsule().strokeBorder(Theme.border, lineWidth: 1)
            }
        }
        .onHover { hovering = $0 }
        .onAppear { appearedAt = Date() }
        .animation(Theme.Motion.quick, value: hovering)
    }

    @ViewBuilder
    private var background: some View {
        switch chrome {
        case .card:
            Capsule().fill(Theme.panelActive)
        case .inline:
            // The row's hover surface continued under the marks, with a fade
            // on the left edge where a long project name runs underneath.
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [Theme.panelHover.opacity(0), Theme.panelHover],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: 18)
                Theme.panelHover
            }
            .padding(.leading, -18)
        }
    }

    private var moreMenu: some View {
        Menu {
            ForEach(settings.launcherProviders) { provider in
                agentItem(provider)
            }
            if !rest.isEmpty {
                Divider()
                ForEach(rest) { provider in
                    agentItem(provider)
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .frame(width: 19, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Start any agent here"))
        .accessibilityIdentifier("launcher.more")
    }

    /// One login is not a choice: a submenu holding a single item would be two
    /// clicks to reach what the mark already does in one.
    @ViewBuilder
    private func agentItem(_ provider: AgentProvider) -> some View {
        let choices = settings.accounts(for: provider)
        if provider.isAgent, choices.count > 1 {
            Menu(provider.displayName) {
                ForEach(choices) { account in
                    Button(account.name) { launch(provider, account: account) }
                }
            }
        } else {
            Button(provider.displayName) { launch(provider) }
        }
    }


    @ViewBuilder
    private func logins(for provider: AgentProvider) -> some View {
        let choices = settings.accounts(for: provider)
        if provider.isAgent, choices.count > 1 {
            ForEach(choices) { account in
                Button(account.name) { launch(provider, account: account) }
            }
        }
    }

    private func launch(_ provider: AgentProvider, account chosen: AccountProfile? = nil) {
        let record = SessionLauncher(projects: projectStore, settings: settings)
            .launch(provider, in: project, account: chosen, worktreePath: worktreePath)
        selection = .session(record.id)
    }
}

private struct LauncherButton: View {
    let provider: AgentProvider
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ProviderMark(provider: provider, size: 11)
                .frame(width: 21, height: 20)
                .background(
                    hovering ? Theme.panelHover : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("launcher.\(provider.rawValue)")
        .help("Start \(provider.displayName)")
    }
}
