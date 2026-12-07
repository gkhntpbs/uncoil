import SwiftUI

/// Where the time and the money went.
///
/// The sidebar lists the projects, with the overview above them and the
/// settings at the bottom; the page shows whichever is picked. Time Uncoil
/// measured is joined by history read from the agents' own transcripts, so
/// the page has something to say from the first launch, and every amount is
/// shown in the user's own currency at the rate of its own day.
struct EconomicsView: View {
    /// The section list sits in the main window's sidebar; the page in its
    /// detail column.
    enum Part {
        case sidebar
        case content
    }

    var part: Part = .content
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var model = EconomicsModel.shared
    @ObservedObject private var importStatus = EconomicsImportStatus.shared

    var body: some View {
        Group {
            switch part {
            case .sidebar: EconomicsSidebar(model: model)
            case .content: page
            }
        }
        .onAppear(perform: sync)
        .onChange(of: projectStore.projects.map(\.id)) { sync() }
        .onChange(of: projectStore.projects.map(\.folderID)) { sync() }
        .onChange(of: projectStore.projectFolders) { sync() }
        .onChange(of: settings.accounts) { sync() }
    }

    private func sync() {
        let projects = projectStore.projects.filter { !$0.isScratchWorkspace }
        model.setFolders(projectStore.projectFolders, projects: projects)
        model.setProjects(projects)
        model.setAccounts(settings.accounts)
    }

    private var page: some View {
        VStack(spacing: 0) {
            TitleBar(tint: Theme.highlight, identifier: "economics.titleBar") {
                titleContent
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = model.loadError {
                        EconomicsNotice(icon: "alert-triangle", title: String(localized: "The activity history could not be read."), detail: error)
                    }
                    switch model.selection {
                    case .overview: EconomicsOverview(model: model)
                    case .project, .group, .collection, .folder: EconomicsProjectPage(model: model, selection: model.selection)
                    case .settings: EconomicsSettingsPage(model: model)
                    }
                }
                .frame(maxWidth: 1240, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .uncoilScrollers()
            }
        }
        .background(Theme.bg)
        .ignoresSafeArea(edges: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.container")
        // A finished import pass brings new history.
        .onChange(of: importStatus.generation) { model.reload() }
        .onAppear {
            importStatus.refresh()
            model.refreshReferenceData(force: false)
        }
        .task {
            // Refreshed while open: an agent at work moves these figures.
            while !Task.isCancelled {
                model.reload()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    @ViewBuilder
    private var titleContent: some View {
        TablerIcon(name: "chart-pie", size: 13, color: Theme.highlight)
        Text("Economics")
            .font(Theme.mono(.body, .semibold))
            .foregroundStyle(Theme.text)
        if let crumb {
            TablerIcon(name: "chevron-right", size: 11, color: Theme.textFaint)
            Text(crumb)
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
        }
        Spacer(minLength: Theme.Space.tight)
        if model.selection != .settings {
            EconomicsRangePicker(range: $model.range)
                .titlebarHitTarget()
        }
    }

    private var crumb: String? {
        switch model.selection {
        case .overview: nil
        case .settings: String(localized: "Settings")
        case .group(let personal): personal ? String(localized: "Personal") : String(localized: "Work")
        case .collection(let id): model.group(id)?.name ?? String(localized: "Removed group")
        case .folder(let id): model.folder(id)?.name ?? String(localized: "Removed folder")
        case .project(let id):
            id == ProjectPathResolver.outside
                ? String(localized: "Other folders")
                : projectStore.projects.first { $0.id == id }?.name ?? String(localized: "Removed project")
        }
    }
}

// MARK: - Sidebar

/// The overview, the projects the user chose — personal and work, each
/// group with its own total — and the settings at the bottom.
private struct EconomicsSidebar: View {
    @ObservedObject var model: EconomicsModel
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var choosing = false

    private var existing: [UUID: Project] {
        Dictionary(projectStore.projects.filter { !$0.isScratchWorkspace }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        let known = existing
        let personal = model.members(personal: true, among: Set(known.keys))
        let work = model.members(personal: false, among: Set(known.keys))
        VStack(alignment: .leading, spacing: 2) {
            heading("ECONOMICS")
            EconomicsNavRow(
                title: String(localized: "Overview"), trailing: amount(model.scope(model.scopeIDs(.overview, existing: Set(known.keys)))),
                isSelected: model.selection == .overview, identifier: "economics.nav.overview"
            ) {
                TablerIcon(name: "chart-pie", size: 13, color: model.selection == .overview ? Theme.highlight : Theme.textDim)
            } action: {
                model.selection = .overview
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let personalGroups = model.groups.contains { $0.personal }
                    let workGroups = model.groups.contains { !$0.personal }
                    if !personal.isEmpty || personalGroups { group(personal: true, members: personal, known: known) }
                    if !work.isEmpty || workGroups { group(personal: false, members: work, known: known) }
                    if personal.isEmpty && work.isEmpty && model.groups.isEmpty {
                        Text("Choose the projects to follow here.")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                            .padding(.horizontal, Theme.Space.tight)
                            .padding(.top, Theme.Space.tight)
                    }
                    EconomicsNavRow(
                        title: String(localized: "Choose Projects…"), trailing: nil,
                        isSelected: false, identifier: "economics.nav.choose"
                    ) {
                        TablerIcon(name: "plus", size: 13, color: Theme.textFaint)
                    } action: {
                        choosing = true
                    }
                    .padding(.top, Theme.Space.tight)
                    .popover(isPresented: $choosing, arrowEdge: .trailing) {
                        EconomicsProjectChooser(model: model)
                            .frame(width: 480)
                            .frame(maxHeight: 520)
                            .environmentObject(projectStore)
                    }
                }
                .padding(.bottom, Theme.Space.tight)
                // Inside the scroll view, so the probe finds it.
                .uncoilScrollers()
            }

            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, Theme.Space.hair)
            EconomicsNavRow(
                title: String(localized: "Settings"), trailing: nil,
                isSelected: model.selection == .settings, identifier: "economics.nav.settings"
            ) {
                TablerIcon(name: "settings", size: 13, color: model.selection == .settings ? Theme.highlight : Theme.textDim)
            } action: {
                model.selection = .settings
            }
        }
        .padding(.horizontal, SidebarIndent.outer)
        .padding(.bottom, Theme.Space.tight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.sidebar")
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(Theme.mono(.small, .semibold))
            .foregroundStyle(Theme.textFaint)
            .padding(.horizontal, Theme.Space.tight)
            .padding(.bottom, Theme.Space.hair)
    }

    /// The section's own row — its total — then its groups and projects.
    @ViewBuilder
    private func group(personal: Bool, members: [UUID], known: [UUID: Project]) -> some View {
        let selection = EconomicsModel.Selection.group(personal: personal)
        let existing = Set(known.keys)
        EconomicsNavRow(
            title: personal ? String(localized: "Personal") : String(localized: "Work"),
            trailing: amount(model.scope(model.scopeIDs(selection, existing: existing))),
            isSelected: model.selection == selection,
            identifier: personal ? "economics.nav.personal" : "economics.nav.work"
        ) {
            TablerIcon(name: personal ? "user" : "briefcase", size: 13,
                       color: model.selection == selection ? Theme.highlight : Theme.textDim)
        } action: {
            model.selection = selection
        }
        .padding(.top, Theme.Space.tight)
        ForEach(model.rows(model.entries(personal: personal, among: existing), level: 1), id: \.entry.id) { row in
            switch row.entry {
            case .group(let group, _):
                EconomicsNavRow(
                    title: group.name,
                    trailing: amount(model.scope(model.scopeIDs(.collection(group.id), existing: existing))),
                    isSelected: model.selection == .collection(group.id),
                    identifier: "economics.nav.group.\(group.name)", level: row.level,
                    disclosure: model.expanded.contains(group.id), toggle: { model.toggleExpanded(group.id) }
                ) {
                    EconomicsEntryIcon(entry: row.entry, project: nil, selected: model.selection == .collection(group.id))
                } action: {
                    model.selection = .collection(group.id)
                }
                .contextMenu {
                    Button(personal ? String(localized: "Move to Work") : String(localized: "Move to Personal")) {
                        model.setGroupPersonal(group.id, !personal)
                    }
                    Button(String(localized: "Delete Group")) { model.deleteGroup(group.id) }
                }
            case .folder(let folder, _):
                EconomicsNavRow(
                    title: folder.name,
                    trailing: amount(model.scope(model.scopeIDs(.folder(folder.id), existing: existing))),
                    isSelected: model.selection == .folder(folder.id),
                    identifier: "economics.nav.folder.\(folder.name)", level: row.level,
                    disclosure: model.expanded.contains(folder.id), toggle: { model.toggleExpanded(folder.id) }
                ) {
                    EconomicsEntryIcon(entry: row.entry, project: nil, selected: false)
                } action: {
                    model.selection = .folder(folder.id)
                }
            case .project(let id):
                if let project = known[id] { projectRow(project, level: row.level) }
            }
        }
    }

    private func projectRow(_ project: Project, level: Int) -> some View {
        let id = project.id
        return EconomicsNavRow(
            title: project.name, trailing: amount(model.scope(id)),
            isSelected: model.selection == .project(id),
            identifier: "economics.nav.project.\(project.name)", level: level
        ) {
            EconomicsEntryIcon(entry: .project(id), project: project, selected: false)
        } action: {
            model.selection = .project(id)
        }
        .contextMenu {
            Menu(String(localized: "Group")) {
                ForEach(model.groups) { group in
                    Button {
                        model.setGroup(of: id, to: group.id)
                    } label: {
                        if model.group(of: id)?.id == group.id {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
                if !model.groups.isEmpty { Divider() }
                Button(String(localized: "New Group with This Project")) {
                    model.createGroup(named: project.name, with: [id])
                }
                if model.group(of: id) != nil {
                    Button(String(localized: "Take Out of Group")) { model.setGroup(of: id, to: nil) }
                }
            }
            Button(model.isPersonal(id) ? String(localized: "Move to Work") : String(localized: "Move to Personal")) {
                model.setPersonal(id, !model.isPersonal(id))
            }
            Button(String(localized: "Stop Following")) { model.setTracked(id, false) }
        }
    }

    /// What it cost in the range, or its API value when nothing prices it yet.
    private func amount(_ scope: EconomicsLedger.Scope) -> String? {
        if scope.workValue > 0 { return model.moneyCompact(scope.workValue) }
        if scope.apiValue > 0 { return model.moneyCompact(scope.apiValue) }
        return nil
    }
}

/// The icon of a tree node: a project's or a folder's own, as the main
/// sidebar shows it, or the group mark.
struct EconomicsEntryIcon: View {
    let entry: EconomicsModel.Entry
    let project: Project?
    var selected = false

    var body: some View {
        switch entry {
        case .group:
            TablerIcon(name: "stack-2", size: 13, color: selected ? Theme.highlight : Theme.textDim)
        case .folder(let folder, _):
            let color = folder.colorHex.map { Color(hex: $0) } ?? Theme.textDim
            if let icon = folder.iconName {
                TablerIcon(name: icon, size: 14, color: color)
            } else {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(color)
            }
        case .project:
            if let project {
                ProjectIcon(project: project)
            } else {
                TablerIcon(name: "folders", size: 13, color: Theme.textFaint)
            }
        }
    }
}

/// Every project, with a switch to follow it here and one to call it personal.
struct EconomicsProjectChooser: View {
    @ObservedObject var model: EconomicsModel
    @EnvironmentObject private var projectStore: ProjectStore
    var showsTitle = true
    /// In a popover the list scrolls; inside the settings page it does not,
    /// so the page has one scroll view, not two.
    var scrolls = true
    @State private var query = ""
    @FocusState private var searching: Bool

    private func folderPath(_ project: Project) -> String? {
        project.folderID.flatMap { id in
            projectStore.projectFolders.contains { $0.id == id } ? projectStore.folderPath(id) : nil
        }
    }

    private func matches(_ texts: String?...) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return texts.contains { $0?.localizedCaseInsensitiveContains(needle) == true }
    }

    /// Followed first, then by folder and name, the way the sidebar reads.
    private var projects: [Project] {
        projectStore.projects.filter { !$0.isScratchWorkspace }
            .filter { matches($0.name, folderPath($0), $0.rootPath, model.group(of: $0.id)?.name) }
            .sorted { lhs, rhs in
                let (a, b) = (model.isTracked(lhs.id), model.isTracked(rhs.id))
                if a != b { return a }
                let (fa, fb) = (folderPath(lhs) ?? "", folderPath(rhs) ?? "")
                if fa != fb { return fa.localizedCompare(fb) == .orderedAscending }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            TablerIcon(name: "search", size: 12, color: Theme.textFaint)
            TextField(String(localized: "Search projects, folders and groups"), text: $query)
                .textFieldStyle(.plain)
                .font(Theme.mono(.body))
                .focused($searching)
                .accessibilityIdentifier("economics.chooserSearch")
            if !query.isEmpty {
                Button { query = "" } label: {
                    TablerIcon(name: "x", size: 11, color: Theme.textFaint)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.panelActive.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsTitle {
                HStack {
                    Text("Projects and groups")
                        .font(Theme.mono(.body, .semibold))
                        .foregroundStyle(Theme.text)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            searchField
                .padding(.top, showsTitle ? 0 : 8)
            if scrolls {
                ScrollView {
                    list
                        .uncoilScrollers()
                }
            } else {
                list
            }
        }
        .onAppear { if scrolls { searching = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.chooser")
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            subheading(String(localized: "Groups")) {
                Button {
                    model.createGroup(named: String(localized: "New group"))
                } label: {
                    HStack(spacing: 4) {
                        TablerIcon(name: "plus", size: 11, color: Theme.highlight)
                        Text("New Group")
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.highlight)
                    }
                }
                .buttonStyle(.pressable)
                .accessibilityIdentifier("economics.newGroup")
            }
            Toggle(isOn: $model.useFolders) {
                Text("Group by the sidebar's folders, with their icons")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
            }
            .toggleStyle(.checkbox)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            .accessibilityIdentifier("economics.useFolders")
            if model.groups.isEmpty && query.isEmpty {
                Text("Put projects that belong together, such as a product and its apps, in one group. Its work is counted once, together.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            ForEach(model.groups.filter { matches($0.name) }) { group in
                HStack(spacing: 9) {
                    TablerIcon(name: "stack-2", size: 13, color: Theme.textDim)
                        .frame(width: 16)
                    TextField(String(localized: "Group name"), text: Binding(
                        get: { model.group(group.id)?.name ?? "" },
                        set: { model.renameGroup(group.id, to: $0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(Theme.mono(.body, .medium))
                    .accessibilityIdentifier("economics.groupName.\(group.name)")
                    Text("\(group.members.count)")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                    personalSwitch(isOn: group.personal) { model.setGroupPersonal(group.id, $0) }
                    Button { model.deleteGroup(group.id) } label: {
                        TablerIcon(name: "trash", size: 12, color: Theme.textFaint)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .help(String(localized: "Delete group; its projects stay"))
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
            }

            subheading(String(localized: "Projects")) { EmptyView() }
                .padding(.top, 6)
            ForEach(projects) { project in
                HStack(spacing: 9) {
                    Toggle(isOn: Binding(
                        get: { model.isTracked(project.id) },
                        set: { model.setTracked(project.id, $0) }
                    )) {
                        HStack(spacing: 7) {
                            ProjectIcon(project: project)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(project.name)
                                    .font(Theme.mono(.body))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let path = folderPath(project) {
                                    Text(path)
                                        .font(Theme.mono(.micro))
                                        .foregroundStyle(Theme.textFaint)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("economics.track.\(project.name)")
                    Spacer(minLength: 8)
                    if !model.groups.isEmpty {
                        Picker("", selection: Binding(
                            get: { model.group(of: project.id)?.id },
                            set: { model.setGroup(of: project.id, to: $0) }
                        )) {
                            Text("No group").tag(UUID?.none)
                            ForEach(model.groups) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 130)
                        .accessibilityIdentifier("economics.groupPicker.\(project.name)")
                    }
                    personalSwitch(isOn: model.isPersonal(project.id)) { model.setPersonal(project.id, $0) }
                        .disabled(model.group(of: project.id) != nil)
                        .help(model.group(of: project.id) != nil
                              ? String(localized: "Follows its group")
                              : String(localized: "Personal project"))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 30)
                .padding(.vertical, 1)
            }
            if projects.isEmpty {
                Text(query.isEmpty ? "No projects yet." : "Nothing matches.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            }
        }
        .padding(.vertical, scrolls ? 0 : 4)
        .padding(.bottom, scrolls ? 8 : 0)
    }

    private func subheading<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title.uppercased())
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func personalSwitch(isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 5) {
            Text("Personal")
                .font(Theme.mono(.micro))
                .foregroundStyle(Theme.textFaint)
            Toggle("", isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }
}

private struct EconomicsNavRow<Icon: View>: View {
    let title: String
    let trailing: String?
    let isSelected: Bool
    let identifier: String
    var level = 0
    /// Open or closed, for a row with rows under it; nil for none.
    var disclosure: Bool?
    var toggle: (() -> Void)?
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let disclosure {
                    Button { toggle?() } label: {
                        TablerIcon(name: disclosure ? "chevron-down" : "chevron-right", size: 10, color: Theme.textFaint)
                            .frame(width: 12, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(disclosure ? String(localized: "Collapse") : String(localized: "Expand"))
                    .accessibilityIdentifier("\(identifier).disclosure")
                    .padding(.trailing, -5)
                }
                icon()
                    .frame(width: 16)
                Text(title)
                    .font(Theme.mono(.body, isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.leading, Theme.Space.tight + CGFloat(level) * 14 - (disclosure == nil ? 0 : 12))
            .padding(.trailing, Theme.Space.tight)
            .frame(height: 30)
            .background(
                isSelected ? Theme.highlightMuted : (hovering ? Theme.panelHover : .clear),
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Today · 7 Days · 30 Days · 12 Months, in the title bar.
private struct EconomicsRangePicker: View {
    @Binding var range: EconomicsRange
    private static let inset: CGFloat = 2
    private static let radius = Theme.Radius.chip
    private static let segmentRadius = Theme.Radius.concentric(radius, inset: inset)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(EconomicsRange.allCases) { candidate in
                let selected = candidate == range
                Button { range = candidate } label: {
                    Text(candidate.title)
                        .font(Theme.mono(.small, selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.text : Theme.textDim)
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(selected ? Theme.panelActive : .clear, in: RoundedRectangle(cornerRadius: Self.segmentRadius))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("economics.range.\(candidate.rawValue)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(Self.inset)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Self.radius))
    }
}

// MARK: - Overview

/// One summary of everything followed, then the project tree beside the
/// plans and the models. Empty, it keeps the same shape with dashes, so the
/// page never collapses into one lonely notice.
private struct EconomicsOverview: View {
    @ObservedObject var model: EconomicsModel
    @ObservedObject private var importStatus = EconomicsImportStatus.shared
    @EnvironmentObject private var projectStore: ProjectStore

    var body: some View {
        if let report = model.report, let ledger = model.ledger {
            let existing = Set(projectStore.projects.map(\.id))
            let ids = model.scopeIDs(.overview, existing: existing)
            let models = model.modelLines(ids)
            if report.isEmpty { emptyStrip }
            let summary = model.summary(ids)
            let scope = model.scope(ids)
            EconomicsSummaryPanel(model: model, summary: summary, scope: scope, projectID: nil)
            EconomicsInsightsPanel(model: model, existing: existing,
                                   names: Dictionary(projectStore.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
            HStack(alignment: .top, spacing: 14) {
                EconomicsCalendarPanel(model: model, ids: ids)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 14) {
                    EconomicsAccountUsePanel(model: model)
                    EconomicsLimitsPanel(model: model, ids: ids, showsShare: ids != nil)
                    EconomicsPlansPanel(model: model, ledger: ledger)
                }
                .frame(width: 320)
            }
            HStack(alignment: .top, spacing: 14) {
                EconomicsTreePanel(model: model, report: report, ids: ids)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 14) {
                    EconomicsClientPanel(model: model, ids: ids, scopeID: nil, summary: summary, scope: scope)
                    if !models.isEmpty {
                        EconomicsModelsPanel(model: model, models: models)
                    }
                }
                .frame(width: 320)
            }
            EconomicsFootnote(model: model)
        }
    }

    /// Nothing in the range: says why, and offers the longer ranges.
    private var emptyStrip: some View {
        HStack(spacing: 10) {
            TablerIcon(name: "clock-hour-4", size: 14, color: Theme.textFaint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Nothing recorded in \(model.range.title).")
                    .font(Theme.mono(.body, .medium))
                    .foregroundStyle(Theme.textDim)
                Text(emptyDetail)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            let all = EconomicsRange.allCases
            let current = all.firstIndex(of: model.range) ?? 0
            ForEach(Array(all.dropFirst(current + 1))) { wider in
                Button(wider.title) { model.range = wider }
                    .controlSize(.small)
                    .accessibilityIdentifier("economics.widen.\(wider.rawValue)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.empty")
    }

    private var emptyDetail: String {
        if ActivityRecorder.shared == nil && !model.isFixture { return String(localized: "Recording is off in this launch.") }
        if importStatus.progress.isRunning { return String(localized: "Reading your agents' history…") }
        return String(localized: "Time is recorded while agents work and while you type or prompt in a session.")
    }
}

/// Total cost and how it is made up, beside the figures behind it.
struct EconomicsSummaryPanel: View {
    @ObservedObject var model: EconomicsModel
    let summary: ActivitySummary
    let scope: EconomicsLedger.Scope
    let projectID: UUID?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                label("briefcase", String(localized: "Work value"))
                Text(scope.workValue > 0 ? model.money(scope.workValue) : "—")
                    .font(Theme.mono(.title, .bold))
                    .foregroundStyle(scope.workValue > 0 ? Theme.highlight : Theme.textFaint)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("economics.metric.workValue")
                breakdownBar
                VStack(alignment: .leading, spacing: 3) {
                    part(Theme.text.opacity(0.75), String(localized: "Your time"), scope.laborValue, detail: rateDetail)
                    if model.agentTimeIsWork {
                        part(Theme.highlight, String(localized: "Agents for you"), scope.agentValue,
                             detail: String(localized: "while you were away"))
                    }
                    Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 3)
                    part(Theme.warn, String(localized: "Spent"), scope.spent,
                         detail: scope.expenses > 0 ? String(localized: "plans and expenses")
                             : (model.subscriptions.isEmpty ? String(localized: "no plans entered") : String(localized: "plan share")))
                }
            }
            .padding(16)
            .frame(width: 330, alignment: .leading)

            Rectangle().fill(Theme.border).frame(width: 1).padding(.vertical, 12)

            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    stat("coins", String(localized: "API value"), scope.apiValue > 0 ? model.money(scope.apiValue) : "—",
                         String(localized: "the same tokens at API prices"), id: "apiCost")
                    stat("user", String(localized: "Your time"), duration(summary.human),
                         String(localized: "prompts and typing"), id: "human")
                    stat("robot", String(localized: "Agents at work"), duration(summary.agentActiveWall),
                         String(localized: "at least one working"), tint: Theme.highlight, id: "agents")
                }
                GridRow {
                    stat("scale", String(localized: "Plans vs API"), payback,
                         String(localized: "API value per unit paid"), id: "payback")
                    stat("stack-2", String(localized: "Agent-hours"), duration(summary.agentActiveSum),
                         String(localized: "every session added up"), id: "agentHours")
                    stat("hand-stop", String(localized: "Waiting on you"), duration(summary.agentWaiting),
                         String(localized: "permissions and questions"),
                         tint: summary.agentWaiting > 0 ? Theme.warn : Theme.text, id: "waiting")
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.summary")
    }

    private var payback: String {
        guard scope.subscriptionShare > 0, scope.apiValue > 0 else { return "—" }
        let value = NSDecimalNumber(decimal: scope.apiValue / scope.subscriptionShare).doubleValue
        return value >= 10 ? String(format: "%.0f×", value) : String(format: "%.1f×", value)
    }

    private var rateDetail: String? {
        guard let rate = model.currentRate(project: projectID) else { return String(localized: "no rate set") }
        return String(localized: "at \(EconomicsFormat.money(rate.hourly.amount, currency: rate.hourly.currency))/h")
    }

    private func duration(_ value: TimeInterval) -> String {
        value > 0 ? EconomicsFormat.duration(value) : "—"
    }

    private var breakdownBar: some View {
        let total = NSDecimalNumber(decimal: scope.workValue).doubleValue
        let parts: [(Double, Color)] = [
            (NSDecimalNumber(decimal: scope.laborValue).doubleValue, Theme.text.opacity(0.75)),
            (NSDecimalNumber(decimal: scope.agentValue).doubleValue, Theme.highlight),
        ]
        return GeometryReader { proxy in
            HStack(spacing: 2) {
                if total > 0 {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        if part.0 > 0 {
                            Capsule().fill(part.1)
                                .frame(width: max(3, (proxy.size.width - 4) * part.0 / total))
                        }
                    }
                } else {
                    Capsule().fill(Theme.panelActive)
                }
            }
        }
        .frame(height: 5)
    }

    private func label(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            TablerIcon(name: icon, size: 12, color: Theme.textFaint)
            Text(title.uppercased())
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
                .kerning(0.5)
                .lineLimit(1)
        }
    }

    private func part(_ color: Color, _ title: String, _ amount: Decimal, detail: String?) -> some View {
        HStack(spacing: 7) {
            Capsule().fill(color).frame(width: 8, height: 4)
            Text(title)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textDim)
            if let detail {
                Text(detail)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer(minLength: 6)
            Text(amount > 0 ? model.money(amount) : "—")
                .font(Theme.mono(.small, .medium))
                .foregroundStyle(amount > 0 ? Theme.text : Theme.textFaint)
                .monospacedDigit()
        }
    }

    private func stat(_ icon: String, _ title: String, _ value: String, _ detail: String,
                      tint: Color? = nil, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label(icon, title)
            Text(value)
                .font(Theme.mono(.large, .semibold))
                .foregroundStyle(value == "—" ? Theme.textFaint : (tint ?? Theme.text))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(Theme.mono(.micro))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("economics.metric.\(id)")
    }
}

/// The followed projects as a tree — personal, then work; groups open to
/// show their projects — each with its time and its cost.
private struct EconomicsTreePanel: View {
    @ObservedObject var model: EconomicsModel
    let report: EconomicsReport
    let ids: Set<UUID>?
    @EnvironmentObject private var projectStore: ProjectStore

    private static let listInset: CGFloat = 6
    private static let rowRadius = Theme.Radius.concentric(Theme.Radius.panel, inset: listInset)

    private struct Row: Identifiable {
        let id: String
        let title: String
        let level: Int
        let kind: Kind
        let target: EconomicsModel.Selection
        let summary: ActivitySummary
        let scope: EconomicsLedger.Scope
        var disclosure: (open: Bool, toggle: UUID)?

        enum Kind { case section(Bool), entry(EconomicsModel.Entry), project(Project?) }
    }

    private var rows: [Row] {
        let existing = Set(projectStore.projects.map(\.id))
        let byID = Dictionary(projectStore.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func projectRow(_ id: UUID, level: Int) -> Row {
            Row(id: id.uuidString, title: byID[id]?.name ?? String(localized: "Other folders"), level: level,
                kind: .project(byID[id]), target: .project(id),
                summary: model.summary([id]), scope: model.scope(id))
        }
        guard ids != nil else {
            // Nothing followed yet: every project with something in the range.
            return report.projects.map { projectRow($0.projectID, level: 0) }
        }
        var result: [Row] = []
        let sections: [Bool] = [true, false].filter { (personal: Bool) in
            !model.entries(personal: personal, among: existing).isEmpty
        }
        for personal in sections {
            let base = sections.count > 1 ? 1 : 0
            if sections.count > 1 {
                let selection = EconomicsModel.Selection.group(personal: personal)
                let set = model.scopeIDs(selection, existing: existing)
                result.append(Row(id: "section.\(personal)",
                                  title: personal ? String(localized: "Personal") : String(localized: "Work"),
                                  level: 0, kind: .section(personal), target: selection,
                                  summary: model.summary(set), scope: model.scope(set)))
            }
            for item in model.rows(model.entries(personal: personal, among: existing), level: base) {
                switch item.entry {
                case .group(let group, _):
                    let set = model.scopeIDs(.collection(group.id), existing: existing)
                    result.append(Row(id: "\(personal).\(group.id)", title: group.name, level: item.level, kind: .entry(item.entry),
                                      target: .collection(group.id), summary: model.summary(set), scope: model.scope(set),
                                      disclosure: (model.expanded.contains(group.id), group.id)))
                case .folder(let folder, _):
                    let set = model.scopeIDs(.folder(folder.id), existing: existing)
                    result.append(Row(id: "\(personal).\(folder.id)", title: folder.name, level: item.level, kind: .entry(item.entry),
                                      target: .folder(folder.id), summary: model.summary(set), scope: model.scope(set),
                                      disclosure: (model.expanded.contains(folder.id), folder.id)))
                case .project(let id):
                    result.append(projectRow(id, level: item.level))
                }
            }
        }
        return result
    }

    var body: some View {
        let rows = self.rows
        let longest = rows.filter { $0.level == 0 }.map { max($0.summary.human, $0.summary.agentActiveWall) }.max() ?? 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                PanelHeading(title: String(localized: "Projects"), count: nil)
                Spacer()
                EconomicsLegendItem(color: Theme.text.opacity(0.75), title: String(localized: "You"))
                EconomicsLegendItem(color: Theme.highlight, title: String(localized: "Agents"))
                    .padding(.trailing, 14)
            }
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    EconomicsTreeRow(model: model, row: row.title, level: row.level, isSection: { if case .section = row.kind { return true }; return false }(),
                                     summary: row.summary, scope: row.scope, longest: longest,
                                     disclosure: row.disclosure.map { item in (item.open, { model.toggleExpanded(item.toggle) }) },
                                     radius: Self.rowRadius, target: row.target) {
                        switch row.kind {
                        case .section(let personal): TablerIcon(name: personal ? "user" : "briefcase", size: 13, color: Theme.textDim)
                        case .entry(let entry): EconomicsEntryIcon(entry: entry, project: nil)
                        case .project(let project):
                            if let project { ProjectIcon(project: project) } else { TablerIcon(name: "folders", size: 13, color: Theme.textFaint) }
                        }
                    }
                }
                if rows.isEmpty {
                    Text(ids == nil ? "No project has work in this range." : "The projects you follow have no work in this range.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                if ids == nil {
                    HStack(spacing: 6) {
                        TablerIcon(name: "info-circle", size: 12, color: Theme.textFaint)
                        Text("Showing every project. Choose the ones to follow, and group them, from the sidebar.")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
            .padding(Self.listInset)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.tree")
    }
}

/// One line of the project tree: time as two bars on one scale, then cost.
private struct EconomicsTreeRow<Icon: View>: View {
    @ObservedObject var model: EconomicsModel
    let row: String
    let level: Int
    let isSection: Bool
    let summary: ActivitySummary
    let scope: EconomicsLedger.Scope
    let longest: TimeInterval
    let disclosure: (open: Bool, toggle: () -> Void)?
    let radius: CGFloat
    let target: EconomicsModel.Selection
    @ViewBuilder let icon: () -> Icon
    @State private var hovering = false

    var body: some View {
        Button { model.selection = target } label: {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    if let disclosure {
                        Button(action: disclosure.toggle) {
                            TablerIcon(name: disclosure.open ? "chevron-down" : "chevron-right", size: 10, color: Theme.textFaint)
                                .frame(width: 12, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Color.clear.frame(width: 12, height: 1)
                    }
                    icon().frame(width: 16)
                    Text(row)
                        .font(Theme.mono(.body, isSection ? .semibold : .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, CGFloat(level) * 16)
                .frame(width: 230, alignment: .leading)

                VStack(spacing: 4) {
                    EconomicsBar(fraction: fraction(summary.human), color: Theme.text.opacity(0.75))
                    EconomicsBar(fraction: fraction(summary.agentActiveWall), color: Theme.highlight)
                }

                VStack(alignment: .trailing, spacing: 1) {
                    Text(summary.human > 0 ? EconomicsFormat.duration(summary.human) : "—")
                        .font(Theme.mono(.small, .medium))
                        .foregroundStyle(Theme.textDim)
                    Text(summary.agentActiveWall > 0 ? EconomicsFormat.duration(summary.agentActiveWall) : "—")
                        .font(Theme.mono(.small, .medium))
                        .foregroundStyle(Theme.highlight)
                }
                .monospacedDigit()
                .frame(width: 60, alignment: .trailing)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(scope.workValue > 0 ? model.money(scope.workValue) : "—")
                        .font(Theme.mono(.small, .semibold))
                        .foregroundStyle(scope.workValue > 0 ? Theme.text : Theme.textFaint)
                    Text(scope.apiValue > 0 ? String(localized: "API \(model.money(scope.apiValue))") : " ")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                }
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 100, alignment: .trailing)

                TablerIcon(name: "chevron-right", size: 11, color: hovering ? Theme.textDim : Theme.textFaint.opacity(0.5))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: radius))
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.row.\(row)")
    }

    private func fraction(_ value: TimeInterval) -> Double {
        longest > 0 ? min(1, value / longest) : 0
    }
}

// MARK: - Shared pieces

/// Your time · Agents at work · Agent-hours · Waiting on you.
struct EconomicsTimeRow: View {
    let summary: ActivitySummary

    var body: some View {
        HStack(spacing: 10) {
            EconomicsMetric(
                icon: "user", title: String(localized: "Your time"),
                value: EconomicsFormat.duration(summary.human), tint: Theme.text,
                detail: summary.humanManual > 0
                    ? String(localized: "\(EconomicsFormat.duration(summary.humanManual)) entered by hand")
                    : String(localized: "From prompts and typing")
            )
            EconomicsMetric(
                icon: "robot", title: String(localized: "Agents at work"),
                value: EconomicsFormat.duration(summary.agentActiveWall), tint: Theme.highlight,
                detail: String(localized: "At least one agent working")
            )
            EconomicsMetric(
                icon: "stack-2", title: String(localized: "Agent-hours"),
                value: EconomicsFormat.duration(summary.agentActiveSum), tint: Theme.text,
                detail: String(localized: "Every session added up")
            )
            EconomicsMetric(
                icon: "hand-stop", title: String(localized: "Waiting on you"),
                value: EconomicsFormat.duration(summary.agentWaiting),
                tint: summary.agentWaiting > 0 ? Theme.warn : Theme.text,
                detail: String(localized: "Permissions and questions")
            )
        }
    }
}

/// Total cost · Your time's value · Subscriptions · API value — for
/// everything, or for one project.
struct EconomicsMoneyRow: View {
    @ObservedObject var model: EconomicsModel
    let scope: EconomicsLedger.Scope
    let projectID: UUID?

    var body: some View {
        HStack(spacing: 10) {
            EconomicsMetric(
                icon: "receipt", title: String(localized: "Total cost"),
                value: model.money(scope.totalCost), tint: Theme.highlight,
                detail: scope.expenses > 0
                    ? String(localized: "Time, plans and \(model.money(scope.expenses)) of expenses")
                    : String(localized: "Your time plus plan share"),
                identifier: "economics.metric.totalCost"
            )
            EconomicsMetric(
                icon: "cash", title: String(localized: "Your time's value"),
                value: scope.laborValue > 0 ? model.money(scope.laborValue) : "—",
                tint: scope.laborValue > 0 ? Theme.text : Theme.textFaint,
                detail: rateDetail,
                identifier: "economics.metric.value"
            )
            EconomicsMetric(
                icon: "credit-card", title: projectID == nil ? String(localized: "Subscriptions") : String(localized: "Plan share"),
                value: scope.subscriptionShare > 0 ? model.money(scope.subscriptionShare) : "—",
                tint: scope.subscriptionShare > 0 ? Theme.text : Theme.textFaint,
                detail: model.subscriptions.isEmpty
                    ? String(localized: "Add your plans in Settings")
                    : projectID == nil
                        ? String(localized: "What the plans cost in this range")
                        : String(localized: "Its part of the plans, by use"),
                identifier: "economics.metric.subscriptions"
            )
            EconomicsMetric(
                icon: "coins", title: String(localized: "API value"),
                value: model.money(scope.apiValue), tint: Theme.text,
                detail: String(localized: "The same tokens at API prices"),
                identifier: "economics.metric.apiCost"
            )
        }
    }

    private var rateDetail: String {
        guard let rate = model.currentRate(project: projectID) else {
            return String(localized: "Set an hourly rate in Settings")
        }
        let hourly = EconomicsFormat.money(rate.hourly.amount, currency: rate.hourly.currency)
        if case .project = rate.scope {
            return String(localized: "This project's rate: \(hourly)/h")
        }
        return String(localized: "Your time at \(hourly) an hour")
    }
}

/// Each plan set against what its agent's work would have cost on the API.
private struct EconomicsPlansPanel: View {
    @ObservedObject var model: EconomicsModel
    let ledger: EconomicsLedger

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Subscriptions vs API"), count: ledger.plans.isEmpty ? nil : ledger.plans.count)
            VStack(alignment: .leading, spacing: 12) {
                if ledger.plans.isEmpty {
                    Text("Enter the plans you pay for to see whether they cost less than the same work on the API.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(String(localized: "Add a Plan…")) { model.selection = .settings }
                        .controlSize(.small)
                        .accessibilityIdentifier("economics.addPlan")
                }
                ForEach(ledger.plans) { plan in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 7) {
                            if let provider = plan.subscription.provider {
                                ProviderMark(provider: provider, size: 12)
                            } else {
                                TablerIcon(name: "credit-card", size: 12, color: Theme.textDim)
                            }
                            Text(plan.subscription.name)
                                .font(Theme.mono(.body, .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text(multiple(plan))
                                .font(Theme.mono(.body, .bold))
                                .foregroundStyle((plan.multiple ?? 0) >= 1 ? Theme.ok : Theme.warn)
                                .monospacedDigit()
                        }
                        let top = max(plan.cost, plan.apiValue)
                        EconomicsBar(fraction: ratio(plan.cost, top), color: Theme.textDim)
                        EconomicsBar(fraction: ratio(plan.apiValue, top), color: Theme.highlight)
                        HStack {
                            Text(plan.isEmployerPaid
                                 ? String(localized: "company pays \(model.money(plan.cost))")
                                 : String(localized: "paid \(model.money(plan.cost))"))
                                .foregroundStyle(Theme.textDim)
                            Spacer()
                            Text(String(localized: "API \(model.money(plan.apiValue))"))
                                .foregroundStyle(Theme.highlight)
                        }
                        .font(Theme.mono(.micro))
                        .monospacedDigit()
                        .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !ledger.plans.isEmpty {
                    Text(ledger.unusedSubscriptions > 0
                         ? String(localized: "\(model.money(ledger.unusedSubscriptions)) of plan cost had no matching work.")
                         : String(localized: "Above 1×, the plan cost less than the API."))
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.plans")
    }

    private func ratio(_ value: Decimal, _ top: Decimal) -> Double {
        top > 0 ? NSDecimalNumber(decimal: value / top).doubleValue : 0
    }

    private func multiple(_ plan: EconomicsLedger.Plan) -> String {
        guard let multiple = plan.multiple else { return "—" }
        return multiple >= 10 ? String(format: "%.0f×", multiple) : String(format: "%.1f×", multiple)
    }
}

/// Models, costliest first, in the user's currency.
struct EconomicsModelsPanel: View {
    @ObservedObject var model: EconomicsModel
    let models: [EconomicsReport.ModelLine]

    var body: some View {
        let shown = Array(models.prefix(8))
        let rest = models.count - shown.count
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "By model"), count: models.count)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(shown) { line in
                    let unpriced = line.usage.unpricedTokens == line.usage.tokens
                    HStack(spacing: 7) {
                        ProviderMark(provider: line.provider, size: 12)
                        Text(line.model)
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(EconomicsFormat.tokens(line.usage.tokens))
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                            .monospacedDigit()
                        Text(unpriced ? String(localized: "unpriced") : model.money(converted(line.usage.cost)))
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(unpriced ? Theme.textFaint : Theme.textDim)
                            .monospacedDigit()
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                if rest > 0 {
                    Text("\(rest) more")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.models")
    }

    /// Model totals are summed in dollars; converted at the range's last rate,
    /// which is close enough for a ranking.
    private func converted(_ usd: Decimal) -> Decimal {
        model.converter.convert(usd, from: "USD", to: model.currency, on: model.interval.end) ?? usd
    }
}

struct EconomicsMetric: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    let detail: String
    var identifier: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TablerIcon(name: icon, size: 12, color: Theme.textFaint)
                Text(title)
                    .font(Theme.mono(.small, .semibold))
                    .foregroundStyle(Theme.textDim)
                    .textCase(.uppercase)
                    .kerning(0.5)
                    .lineLimit(1)
            }
            Text(value)
                .font(Theme.mono(.large, .bold))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier ?? "economics.metric.\(title)")
    }
}

struct EconomicsLegendItem: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 10, height: 4)
            Text(title)
                .font(Theme.mono(.micro))
                .foregroundStyle(Theme.textFaint)
        }
    }
}

struct EconomicsNotice: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            TablerIcon(name: icon, size: 22, color: Theme.textFaint)
            Text(title)
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.textDim)
            Text(detail)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .panel()
    }
}

/// A thin horizontal bar on a faint track.
struct EconomicsBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.panelActive)
                Capsule()
                    .fill(color)
                    .frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 5)
    }
}

/// How the figures are made, and how far back the history reaches.
struct EconomicsFootnote: View {
    @ObservedObject var model: EconomicsModel
    @ObservedObject private var importStatus = EconomicsImportStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 7) {
                TablerIcon(name: "info-circle", size: 12, color: Theme.textFaint)
                Text("Measured on this Mac, and read from Claude Code's and Codex's own transcripts for work Uncoil did not see. Your time counts five minutes past each prompt or keystroke. API value is what the tokens would cost at list prices — Codex prices come from third-party reports, and models without a known price are counted but not priced. Every amount is converted at its own day's exchange rate.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                TablerIcon(name: "history", size: 12, color: Theme.textFaint)
                Text(historyCaption)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                if importStatus.progress.isRunning {
                    ProgressView().controlSize(.mini)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("economics.history")
            if model.ledger?.isIncomplete == true {
                HStack(spacing: 7) {
                    TablerIcon(name: "alert-triangle", size: 12, color: Theme.warn)
                    Text("Some amounts are left out until exchange rates are fetched — see Settings.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.warn)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var historyCaption: String {
        let progress = importStatus.progress
        if progress.isRunning {
            return String(localized: "Reading agent history… \(progress.filesDone) of \(progress.filesTotal) transcripts")
        }
        if let start = model.historyStart {
            return String(localized: "Agent history since \(start.formatted(date: .abbreviated, time: .omitted))")
        }
        if model.isFixture { return String(localized: "Sample data") }
        return importStatus.isAvailable
            ? String(localized: "No agent history found yet")
            : String(localized: "Agent history is not read in this launch")
    }
}
