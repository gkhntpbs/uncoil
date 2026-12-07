import AppKit
import SwiftUI

/// In-memory collapse state for session groups.
///
/// Projects persist theirs in `CollapsedProjects`; groups did not before the
/// move to an outline view and still do not, so a group reopens expanded.
@MainActor
final class CollapsedGroups: ObservableObject {
    static let shared = CollapsedGroups()
    @Published private(set) var ids: Set<UUID> = []

    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    func toggle(_ id: UUID) {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    }

    func set(_ id: UUID, collapsed: Bool) {
        if collapsed { ids.insert(id) } else { ids.remove(id) }
    }
}

/// How many extra pages of sessions each sidebar list has loaded.
///
/// In memory only, like `CollapsedGroups`: "Load more" is a look further
/// down, not a setting, and a relaunch starts every list at its first page.
@MainActor
final class SidebarSessionPages: ObservableObject {
    static let shared = SidebarSessionPages()
    /// By list id — a group's, or a project's for its ungrouped sessions.
    @Published private(set) var pages: [UUID: Int] = [:]

    func loadMore(_ listID: UUID) {
        pages[listID, default: 0] += 1
    }

    /// Back to the first page, however many were loaded.
    func showLess(_ listID: UUID) {
        pages[listID] = nil
    }
}

/// The page size the sidebar is allowed to use: the setting, or nothing when
/// it says "all".
enum SidebarSessionLimit {
    static let `default` = 5
    /// What Settings offers. 0 stands for "all".
    static let choices = [3, 5, 10, 20, 0]

    static func pageSize(_ setting: Int) -> Int? {
        setting > 0 ? setting : nil
    }
}

/// What a sidebar row draws besides its own record.
///
/// A hosted row bakes these in when it is built, so when they change the rows
/// that care have to be rebuilt. Getting this wrong is invisible in the store
/// and obvious on screen: the checkbox column never appears when multi-select is
/// switched on, and the previously selected row keeps its highlight while the
/// new one stays plain.
struct SidebarRowInputs: Equatable {
    var isMultiSelecting: Bool
    var selection: MainSelection?
    var selected: Set<UUID>
}

/// Which rows a change of those inputs invalidates. Pure, so the rule is
/// testable without an outline view.
enum SidebarRowReload: Equatable {
    /// Every row: the checkbox column appeared or disappeared.
    case all
    /// Only these outline node ids.
    case items(Set<String>)

    static func plan(from old: SidebarRowInputs?, to new: SidebarRowInputs) -> SidebarRowReload {
        guard let old else { return .all }
        guard old != new else { return .items([]) }
        if old.isMultiSelecting != new.isMultiSelecting { return .all }

        var affected = Set<String>()
        for selection in [old.selection, new.selection] {
            switch selection {
            case .project(let id): affected.insert(SidebarItem.project(id).nodeID)
            case .group(let id): affected.insert(SidebarItem.group(id).nodeID)
            case .session(let id): affected.insert(SidebarItem.session(id).nodeID)
            case nil: break
            }
        }
        // Only the rows that joined or left the batch selection changed.
        affected.formUnion(
            old.selected.symmetricDifference(new.selected).map { SidebarItem.session($0).nodeID }
        )
        return .items(affected)
    }
}

/// What the sidebar offers a drop target, inside the app and outside it.
enum SidebarDragMask {
    /// Inside Uncoil a session moves: into a group, to another slot, or onto a
    /// session view to open beside it.
    static let local: NSDragOperation = .move

    /// Empty on purpose. Offering `.copy` outside the app meant the Finder
    /// accepted the drag as text and wrote a clipping to the desktop — and
    /// because something *had* accepted it, the drag never counted as refused
    /// everywhere, which is the condition for opening the session in its own
    /// window. Refusing every external operation is what makes dragging a
    /// session out of the window do what it looks like it does.
    static let external: NSDragOperation = []
}

/// The sidebar tree, as an `NSOutlineView`.
///
/// Rows stay ordinary SwiftUI — same design, same hover, same little buttons —
/// because a hosted view passes the clicks it does not handle up the responder
/// chain (see `HostingHitTestTests`). That leaves the outline view holding
/// exactly what SwiftUI could not do: insertion-point drags, drops into a
/// collapsed group, ⌘/⇧ multi-selection, keyboard navigation, and recycled rows
/// so a status tick redraws one row instead of the list.
struct SidebarOutline: NSViewRepresentable {
    @Binding var selection: MainSelection?
    @Binding var selectedSessionIDs: Set<UUID>
    let isMultiSelecting: Bool
    /// Which projects this window shows. The sidebar is the first thing you
    /// look at, so a window that lists every project is not a clean window
    /// whatever its detail column happens to be showing.
    let scope: WindowProjects
    let actions: SidebarRowActions

    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var collapsedProjects = CollapsedProjects.shared
    @ObservedObject private var collapsedGroups = CollapsedGroups.shared
    @ObservedObject private var sessionPages = SidebarSessionPages.shared

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outlineView = SidebarOutlineView()
        let column = NSTableColumn(identifier: .init("sidebar"))
        column.resizingMask = .autoresizingMask
        column.maxWidth = CGFloat.greatestFiniteMagnitude
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.autoresizingMask = [.width]
        outlineView.backgroundColor = .clear
        outlineView.style = .plain
        outlineView.rowSizeStyle = .custom
        outlineView.selectionHighlightStyle = .none
        outlineView.gridStyleMask = []
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.autoresizesOutlineColumn = true
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        // Indentation and disclosure triangles are part of the row design, drawn
        // by the SwiftUI content, so AppKit contributes neither.
        outlineView.indentationPerLevel = 0
        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        outlineView.setAccessibilityIdentifier("sidebar.container")
        outlineView.registerForDraggedTypes([.string])
        outlineView.setDraggingSourceOperationMask(SidebarDragMask.local, forLocal: true)
        outlineView.setDraggingSourceOperationMask(SidebarDragMask.external, forLocal: false)
        context.coordinator.outlineView = outlineView
        outlineView.coordinator = context.coordinator
        return makeUncoilScrollView(documentView: outlineView)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(
            environment: .init(
                projectStore: projectStore,
                sessionStore: sessionStore,
                settings: settings,
                actions: actions,
                scope: scope,
                isMultiSelecting: isMultiSelecting,
                selection: $selection,
                selectedSessionIDs: $selectedSessionIDs
            ),
            collapsedProjects: collapsedProjects,
            collapsedGroups: collapsedGroups,
            sessionPages: sessionPages
        )
    }

    /// Everything a row needs, gathered once per update so the coordinator does
    /// not reach into SwiftUI state of its own.
    struct RowEnvironment {
        let projectStore: ProjectStore
        let sessionStore: SessionStore
        let settings: SettingsStore
        let actions: SidebarRowActions
        let scope: WindowProjects
        let isMultiSelecting: Bool
        let selection: Binding<MainSelection?>
        let selectedSessionIDs: Binding<Set<UUID>>
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        weak var outlineView: SidebarOutlineView?
        private var environment: RowEnvironment?
        private var structure = SidebarStructure()
        private var root = OutlineNode<SidebarItem>(
            id: "root", payload: .project(UUID()), isGroup: true
        )
        private let heights = RowHeightCache()
        private var lastRowInputs: SidebarRowInputs?
        /// Set while the coordinator is the one changing selection or expansion,
        /// so its own writes do not come back as user intent.
        private var isSyncing = false
        /// Sessions already seen, so a new one can open its folded project.
        private var knownSessionIDs: Set<UUID>?

        var isMultiSelecting: Bool { environment?.isMultiSelecting ?? false }

        // MARK: - Update cycle

        func apply(
            environment: RowEnvironment,
            collapsedProjects: CollapsedProjects,
            collapsedGroups: CollapsedGroups,
            sessionPages: SidebarSessionPages
        ) {
            self.environment = environment
            // Everything below is SwiftUI's update pass. `reloadData`,
            // `expandItem` and `selectRowIndexes` all call delegate methods back
            // synchronously — and those write to `@Binding`s and stores, which
            // from inside an update is exactly the "Publishing changes from
            // within view updates is not allowed" the console fills up with.
            // Nothing the coordinator triggers itself counts as user intent, so
            // the whole pass is marked as ours.
            isSyncing = true
            defer { isSyncing = false }

            let current = environment.projectStore.sessions.map { (session: $0.id, project: $0.projectID) }
            let unfold = SidebarUnfold.projects(
                known: knownSessionIDs,
                current: current,
                collapsed: collapsedProjects.projectIDs
            )
            knownSessionIDs = Set(current.map(\.session))
            if !unfold.isEmpty {
                // Not from inside this update: the store publishes, and the
                // next pass draws the project open.
                DispatchQueue.main.async {
                    for id in unfold { CollapsedProjects.shared.set(id, collapsed: false) }
                }
            }

            let fresh = Self.structure(
                from: environment.projectStore,
                scope: environment.scope,
                collapsed: collapsedProjects.projectIDs,
                pageSize: SidebarSessionLimit.pageSize(environment.settings.sidebarSessionLimit),
                pages: sessionPages.pages,
                // The session on the right stays visible under its project
                // however folded that project is.
                activeSessionID: {
                    if case .session(let id) = environment.selection.wrappedValue { return id }
                    return nil
                }()
            )
            let structureChanged = fresh != structure
            structure = fresh
            if structureChanged {
                root = Self.makeTree(from: fresh)
                outlineView?.reloadData()
            }

            let inputs = SidebarRowInputs(
                isMultiSelecting: environment.isMultiSelecting,
                selection: environment.selection.wrappedValue,
                selected: environment.selectedSessionIDs.wrappedValue
            )
            // A full reload already rebuilt every row with the current inputs.
            if !structureChanged {
                apply(SidebarRowReload.plan(from: lastRowInputs, to: inputs))
            }
            lastRowInputs = inputs

            syncExpansion(collapsedProjects: collapsedProjects, collapsedGroups: collapsedGroups)
            syncSelection()
        }

        private func apply(_ reload: SidebarRowReload) {
            guard let outlineView else { return }
            switch reload {
            case .all:
                outlineView.reloadData()
            case .items(let ids):
                for id in ids {
                    guard let node = root.node(withID: id) else { continue }
                    outlineView.reloadItem(node)
                }
            }
        }

        private static func structure(
            from store: ProjectStore,
            scope: WindowProjects,
            collapsed: Set<UUID>,
            pageSize: Int?,
            pages: [UUID: Int],
            activeSessionID: UUID?
        ) -> SidebarStructure {
            // Looked up once per pass: the cut asks about every session.
            let ranks = pageSize == nil ? [:] : Dictionary(
                store.sessions.map { ($0.id, $0.isPinned == true ? Date.distantFuture : $0.lastActivityAt) },
                uniquingKeysWith: { first, _ in first }
            )
            var result = SidebarStructure.build(
                projectIDs: scope.filter(store.projects).map(\.id),
                groups: { store.groups(for: $0).map(\.id) },
                sessions: {
                    store.sessions(for: $0).map { ($0.id, $0.groupID, $0.parentSessionID) }
                }
            )
            .paged(limit: pageSize, pages: pages, keeping: activeSessionID) {
                ranks[$0] ?? .distantPast
            }
            .revealing(sessionID: activeSessionID, inCollapsed: collapsed)
            result.folders = store.projectFolders
            result.folderOfProject = Dictionary(uniqueKeysWithValues: store.projects.compactMap { project in
                project.folderID.flatMap { id in store.projectFolders.contains(where: { $0.id == id }) ? (project.id, id) : nil }
            })
            let visible = Set(result.projects.map(\.id))
            result.rootItems = store.sidebarRoots(projectIDs: visible)
            for folder in store.projectFolders {
                result.folderChildren[folder.id] = store.sidebarChildren(of: folder.id, projectIDs: visible)
                if let parent = store.effectiveParent(ofFolder: folder.id) {
                    result.folderParent[folder.id] = parent
                }
            }
            // The window that shows everything keeps empty folders — the user
            // made them to fill. A window of its own few projects does not.
            if case .some = scope { return result.keepingOnlyFoldersWithProjects() }
            return result
        }

        /// A session row, and under it the sessions it spawned. A session with
        /// children is a group so the outline view gives it a disclosure
        /// triangle; a plain one must not have one.
        private static func sessionNode(
            _ node: SidebarStructure.SessionNode
        ) -> OutlineNode<SidebarItem> {
            OutlineNode(
                id: SidebarItem.session(node.id).nodeID,
                payload: .session(node.id),
                isGroup: !node.children.isEmpty,
                children: node.children.map(sessionNode)
            )
        }

        private static func makeTree(from structure: SidebarStructure) -> OutlineNode<SidebarItem> {
            func projectNode(_ project: SidebarStructure.Project) -> OutlineNode<SidebarItem> {
                OutlineNode(
                    id: SidebarItem.project(project.id).nodeID,
                    payload: .project(project.id),
                    isGroup: !project.groups.isEmpty || !project.ungrouped.isEmpty,
                    children: project.groups.map { group in
                        OutlineNode(
                            id: SidebarItem.group(group.id).nodeID,
                            payload: .group(group.id), isGroup: true,
                            children: group.sessions.map(sessionNode) + moreNode(
                                listID: group.id, hidden: group.hiddenCount, canShowLess: group.canShowLess
                            )
                        )
                    } + project.ungrouped.map(sessionNode) + moreNode(
                        listID: project.id, hidden: project.hiddenCount, canShowLess: project.canShowLess
                    )
                )
            }
            var built: Set<UUID> = []
            func node(for item: SidebarItem) -> OutlineNode<SidebarItem>? {
                switch item {
                case .project(let id): return structure.projects.first { $0.id == id }.map(projectNode)
                case .folder(let id):
                    // Guarded so a damaged parent chain can never recurse forever.
                    guard built.insert(id).inserted else { return nil }
                    return OutlineNode(id: item.nodeID, payload: item, isGroup: true,
                        children: (structure.folderChildren[id] ?? []).compactMap(node(for:)))
                default: return nil
                }
            }
            let roots = structure.rootItems.isEmpty ? structure.projects.map { SidebarItem.project($0.id) } : structure.rootItems
            return OutlineNode(id: "root", payload: .project(UUID()), isGroup: true, children: roots.compactMap(node(for:)))
        }

        /// The paging row closing a list, when there is anything to load or fold.
        private static func moreNode(
            listID: UUID, hidden: Int, canShowLess: Bool
        ) -> [OutlineNode<SidebarItem>] {
            guard hidden > 0 || canShowLess else { return [] }
            return [OutlineNode(id: SidebarItem.more(listID).nodeID, payload: .more(listID), isGroup: false)]
        }

        /// Mirrors the collapse stores into the outline view. One direction
        /// only: a chevron writes to the store, the store lands here.
        private func syncExpansion(
            collapsedProjects: CollapsedProjects,
            collapsedGroups: CollapsedGroups
        ) {
            guard let outlineView else { return }
            // Folders nest, so the walk goes down through every level, parents
            // before children.
            var projectNodes: [OutlineNode<SidebarItem>] = []
            func walk(_ nodes: [OutlineNode<SidebarItem>]) {
                for node in nodes {
                    switch node.payload {
                    case .folder(let id):
                        setExpanded(!collapsedProjects.contains(id), for: node, in: outlineView)
                        walk(node.children)
                    case .project:
                        projectNodes.append(node)
                    default:
                        continue
                    }
                }
            }
            walk(root.children)
            for node in projectNodes {
                guard case .project(let id) = node.payload else { continue }
                // A folded project with a child still has one row to show: the
                // session open on the right, which `revealing` left behind.
                // Everything else was already taken out of the tree, so the
                // node is expanded to show that one row and nothing more.
                setExpanded(
                    !collapsedProjects.contains(id) || !node.children.isEmpty,
                    for: node, in: outlineView
                )
                for child in node.children {
                    switch child.payload {
                    case .group(let groupID):
                        setExpanded(
                            !collapsedGroups.contains(groupID), for: child, in: outlineView
                        )
                        // A sub-agent inside a group is two levels down, and
                        // the sweep used to stop at the group — so its row was
                        // built and then never shown.
                        for session in child.children {
                            expandSessions(session, collapsedGroups, in: outlineView)
                        }
                    case .session:
                        expandSessions(child, collapsedGroups, in: outlineView)
                    case .folder, .project, .more:
                        continue
                    }
                }
            }
        }

        /// Sub-agents are shown unless the user folded them away: a child
        /// session that is hidden by default is one the sidebar never mentions,
        /// which is the whole thing this nesting exists to fix.
        private func expandSessions(
            _ node: OutlineNode<SidebarItem>,
            _ collapsed: CollapsedGroups,
            in outlineView: NSOutlineView
        ) {
            guard case .session(let id) = node.payload, !node.children.isEmpty else { return }
            setExpanded(!collapsed.contains(id), for: node, in: outlineView)
            for child in node.children {
                expandSessions(child, collapsed, in: outlineView)
            }
        }

        private func setExpanded(
            _ expanded: Bool,
            for node: OutlineNode<SidebarItem>,
            in outlineView: NSOutlineView
        ) {
            guard outlineView.isItemExpanded(node) != expanded else { return }
            if expanded {
                outlineView.expandItem(node)
            } else {
                outlineView.collapseItem(node)
            }
        }

        /// Mirrors `selection` and `selectedSessionIDs` into the outline view's
        /// own selection, so opening a session from the dashboard highlights its
        /// sidebar row and scrolls it into view.
        private func syncSelection() {
            guard let outlineView, let environment else { return }
            let wanted: [String]
            if !environment.selectedSessionIDs.wrappedValue.isEmpty {
                wanted = environment.selectedSessionIDs.wrappedValue
                    .map { SidebarItem.session($0).nodeID }
            } else {
                switch environment.selection.wrappedValue {
                case .project(let id): wanted = [SidebarItem.project(id).nodeID]
                case .group(let id): wanted = [SidebarItem.group(id).nodeID]
                case .session(let id): wanted = [SidebarItem.session(id).nodeID]
                case nil: wanted = []
                }
            }
            let rows = wanted.compactMap { id -> Int? in
                guard let node = root.node(withID: id) else { return nil }
                let row = outlineView.row(forItem: node)
                return row >= 0 ? row : nil
            }
            let target = IndexSet(rows)
            guard target != outlineView.selectedRowIndexes else { return }
            outlineView.selectRowIndexes(target, byExtendingSelection: false)
            if let first = rows.min(), rows.count == 1 {
                outlineView.scrollRowToVisible(first)
            }
        }

        private func node(_ item: Any?) -> OutlineNode<SidebarItem> {
            (item as? OutlineNode<SidebarItem>) ?? root
        }

        func item(_ item: Any?) -> SidebarItem? {
            guard let node = item as? OutlineNode<SidebarItem> else { return nil }
            return node.payload
        }

        // MARK: - Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            node(item).children.count
        }

        func outlineView(
            _ outlineView: NSOutlineView, child index: Int, ofItem item: Any?
        ) -> Any {
            node(item).children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            node(item).isGroup
        }

        // MARK: - Rows

        func outlineView(
            _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
        ) -> NSView? {
            let node = node(item)
            guard let content = content(for: node) else { return nil }
            let cell = dequeueHostingCell(
                from: outlineView,
                identifier: .init(reuseIdentifier(for: node)),
                owner: self,
                content: content
            )
            if case .folder = node.payload {
                cell.routesMouseEventsToTable = true
            } else {
                cell.routesMouseEventsToTable = false
            }
            return cell
        }

        private func reuseIdentifier(for node: OutlineNode<SidebarItem>) -> String {
            switch node.payload {
            case .folder: return root.children.first?.id == node.id
                ? "sidebar-folder-first" : "sidebar-folder-\(structure.depth(of: node.payload))"
            case .project: return root.children.first?.id == node.id
                ? "sidebar-project-first" : "sidebar-project"
            case .group: return "sidebar-group"
            // Depth is in the identifier because it changes the row's indent,
            // and the height cache is keyed by the same string.
            case .session: return "sidebar-session-\(structure.depth(of: node.payload))"
            case .more: return "sidebar-more-\(structure.depth(of: node.payload))"
            }
        }

        /// The SwiftUI view a row hosts. One builder for both the cell and the
        /// height measurement, so a row can never be measured as something other
        /// than what it draws.
        private func content(for node: OutlineNode<SidebarItem>) -> AnyView? {
            guard let environment else { return nil }
            switch node.payload {
            case .folder(let id):
                return AnyView(
                    ProjectFolderRow(
                        folderID: id,
                        isFirst: root.children.first?.id == node.id,
                        depth: structure.folderLevel(id)
                    )
                    .environmentObject(environment.projectStore)
                    .environmentObject(environment.sessionStore)
                )
            case .project(let id):
                return AnyView(
                    ProjectRowView(
                        projectID: id,
                        isFirst: root.children.first?.id == node.id,
                        selection: environment.selection,
                        actions: environment.actions
                    )
                    .environmentObject(environment.projectStore)
                    .environmentObject(environment.sessionStore)
                    .environmentObject(environment.settings)
                    .padding(.leading, CGFloat(structure.projectLevel(id)) * 12)
                )
            case .group(let id):
                return AnyView(
                    SessionGroupRowView(
                        groupID: id,
                        isSelected: environment.selection.wrappedValue == .group(id),
                        actions: environment.actions
                    )
                    .environmentObject(environment.projectStore)
                    .padding(.leading, CGFloat(max(0, structure.depth(of: .group(id)) - 1)) * 12)
                )
            case .session(let id):
                let selected = environment.selectedSessionIDs.wrappedValue
                return AnyView(
                    SessionRowView(
                        sessionID: id,
                        depth: structure.depth(of: node.payload),
                        isChild: structure.isChild(sessionID: id),
                        isSelected: environment.selection.wrappedValue == .session(id)
                            || selected.contains(id),
                        isMultiSelected: selected.contains(id),
                        showsSelectionControl: environment.isMultiSelecting,
                        selectedSessionIDs: environment.selectedSessionIDs,
                        actions: environment.actions
                    )
                    .environmentObject(environment.projectStore)
                    .environmentObject(environment.sessionStore)
                    .environmentObject(environment.settings)
                )
            case .more(let listID):
                let paging = paging(of: listID)
                return AnyView(
                    SidebarLoadMoreRow(
                        hiddenCount: paging.hidden,
                        canShowLess: paging.canShowLess,
                        pageSize: SidebarSessionLimit.pageSize(environment.settings.sidebarSessionLimit) ?? 0,
                        depth: structure.depth(of: node.payload),
                        loadMore: { SidebarSessionPages.shared.loadMore(listID) },
                        showLess: { SidebarSessionPages.shared.showLess(listID) }
                    )
                )
            }
        }

        private func paging(of listID: UUID) -> (hidden: Int, canShowLess: Bool) {
            for project in structure.projects {
                if project.id == listID { return (project.hiddenCount, project.canShowLess) }
                if let group = project.groups.first(where: { $0.id == listID }) {
                    return (group.hiddenCount, group.canShowLess)
                }
            }
            return (0, false)
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            PlainTableRowView()
        }

        /// Rows of one kind are all the same height — every label is
        /// `lineLimit(1)` and the launcher strip is an overlay — so one
        /// measurement per kind is enough, and it is taken from a real row.
        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            let node = node(item)
            guard let content = content(for: node) else { return 30 }
            return heights.height(
                kind: reuseIdentifier(for: node),
                width: max(outlineView.bounds.width, 120)
            ) { content }
        }

        /// The disclosure triangle is drawn by the row's own SwiftUI chevron, but
        /// it is hidden by giving the outline cell an empty frame — not here.
        ///
        /// Answering `false` does more than hide the triangle: AppKit then treats
        /// the item as permanently expanded and quietly ignores `collapseItem`,
        /// which is exactly what left the chevron rotating with the sessions
        /// still on screen. `SidebarCollapseTests` holds this down.
        func outlineView(
            _ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any
        ) -> Bool {
            true
        }

        // MARK: - Selection

        /// In multi-select mode a plain click adds to the selection instead of
        /// replacing it — the accumulate-by-clicking that the checkbox mode has
        /// always had, now from anywhere on the row.
        ///
        /// Done here rather than by intercepting `mouseDown`, because the table
        /// view's own mouse handling is also what starts a drag: taking the
        /// event would have made a multi-selection impossible to drag into a
        /// group, which is the whole point of selecting several.
        func outlineView(
            _ outlineView: NSOutlineView,
            selectionIndexesForProposedSelection proposed: IndexSet
        ) -> IndexSet {
            // "Load more" is a button, not a place to be: selecting it would
            // take the highlight off the row you were on.
            let proposed = proposed.filteredIndexSet {
                guard let node = outlineView.item(atRow: $0) as? OutlineNode<SidebarItem>,
                      case .more = node.payload else { return true }
                return false
            }
            guard isMultiSelecting,
                  let event = NSApp.currentEvent,
                  event.type == .leftMouseDown,
                  event.modifierFlags.isDisjoint(with: [.command, .shift]),
                  proposed.count == 1,
                  let row = proposed.first else { return proposed }
            var result = outlineView.selectedRowIndexes
            if result.contains(row) { result.remove(row) } else { result.insert(row) }
            return result
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let outlineView, let environment else { return }
            let selected = outlineView.selectedRowIndexes.compactMap {
                outlineView.item(atRow: $0) as? OutlineNode<SidebarItem>
            }
            guard !selected.isEmpty else { return }

            let sessionIDs = selected.compactMap { node -> UUID? in
                guard case .session(let id) = node.payload else { return nil }
                return id
            }
            // More than one row selected only ever means a batch of sessions —
            // that is what the batch bar acts on.
            if selected.count > 1 || (environment.isMultiSelecting && !sessionIDs.isEmpty) {
                environment.selectedSessionIDs.wrappedValue = Set(sessionIDs)
                return
            }

            environment.selectedSessionIDs.wrappedValue = []
            switch selected[0].payload {
            case .project(let id): environment.selection.wrappedValue = .project(id)
            case .group(let id): environment.selection.wrappedValue = .group(id)
            case .session(let id): environment.selection.wrappedValue = .session(id)
            case .folder: break
            case .more: break
            }
        }

        /// Clicking a project is what opens and closes it.
        ///
        /// The disclosure chevron was an 8pt mark at the far edge of the row
        /// that had to be aimed at; the row itself is the target now. The rule
        /// is the one a disclosure has to have to be predictable: a folded
        /// project opens, and a project you are already on folds away. Landing
        /// on a project from somewhere else only selects it, so arriving at a
        /// project never hides what it is holding.
        ///
        /// Driven by the click rather than by the selection changing, because
        /// the case that matters most — folding the project you are already on
        /// — changes no selection at all, so nothing would ever be reported.
        func projectRowWasClicked(_ row: Int, wasSelectedBefore: Bool) {
            guard let outlineView,
                  let node = outlineView.item(atRow: row) as? OutlineNode<SidebarItem>
            else { return }
            if case .folder(let id) = node.payload {
                CollapsedProjects.shared.set(id, collapsed: !CollapsedProjects.shared.contains(id))
                return
            }
            guard case .project(let id) = node.payload else { return }
            switch ProjectRowClick.outcome(
                isFolded: CollapsedProjects.shared.contains(id),
                wasAlreadySelected: wasSelectedBefore
            ) {
            case .open: CollapsedProjects.shared.set(id, collapsed: false)
            case .fold: CollapsedProjects.shared.set(id, collapsed: true)
            case .leaveAlone: break
            }
        }

        /// Whether this row is the one already selected, asked before the click
        /// lands so that "click the project you are on" can be told apart from
        /// "click your way to a project".
        func isSelectedProjectRow(_ row: Int) -> Bool {
            guard let outlineView, let environment,
                  let node = outlineView.item(atRow: row) as? OutlineNode<SidebarItem>,
                  case .project(let id) = node.payload
            else { return false }
            return environment.selection.wrappedValue == .project(id)
        }

        // MARK: - Dragging

        func outlineView(
            _ outlineView: NSOutlineView, pasteboardWriterForItem item: Any
        ) -> NSPasteboardWriting? {
            guard let environment else { return nil }
            switch node(item).payload {
            case .folder(let id): return SidebarDragPayload.folder(id).pasteboardString as NSString
            case .project(let id):
                return SidebarDragPayload.project(id).pasteboardString as NSString
            case .session(let id):
                // Dragging a row of a multi-selection carries the whole
                // selection, the way the old drag handle did.
                let selected = environment.selectedSessionIDs.wrappedValue
                let ids = selected.contains(id) ? Array(selected) : [id]
                return SidebarDragPayload.sessions(ids).pasteboardString as NSString
            case .more:
                return nil
            case .group:
                // Groups are containers, not payloads: dragging one would have
                // to mean "move its sessions", which the group row already does
                // as a drop target.
                return nil
            }
        }

        func outlineView(
            _ outlineView: NSOutlineView,
            validateDrop info: NSDraggingInfo,
            proposedItem item: Any?,
            proposedChildIndex index: Int
        ) -> NSDragOperation {
            guard let plan = plan(for: info, item: item, childIndex: index, in: outlineView),
                  plan.plan != .refuse else { return [] }
            // Retarget so the insertion point is drawn between the rows the drop
            // will actually land between, rather than on the row under the mouse.
            outlineView.setDropItem(plan.retargetedItem, dropChildIndex: plan.retargetedIndex)
            return .move
        }

        func outlineView(
            _ outlineView: NSOutlineView,
            acceptDrop info: NSDraggingInfo,
            item: Any?,
            childIndex index: Int
        ) -> Bool {
            guard let environment,
                  let resolved = plan(for: info, item: item, childIndex: index, in: outlineView)
            else { return false }
            switch resolved.plan {
            case .refuse:
                return false
            case .relocate(let item, let folderID, let index):
                let parent = resolved.retargetedItem as? OutlineNode<SidebarItem>
                let siblings = (parent?.children ?? root.children).map(\.payload)
                environment.projectStore.moveSidebarItem(item, into: folderID, at: index, siblings: siblings)
                if let folderID { CollapsedProjects.shared.set(folderID, collapsed: false) }
                return true
            case .reorderProjects(let dragged, let toIndex):
                environment.projectStore.moveProject(dragged, toIndex: toIndex)
                return true
            case .moveSessions(let ids, let projectID, let groupID, let toIndex):
                environment.projectStore.moveSessions(
                    ids, toGroup: groupID, inProject: projectID, at: toIndex
                )
                environment.selectedSessionIDs.wrappedValue = []
                if let groupID {
                    environment.selection.wrappedValue = .group(groupID)
                }
                return true
            }
        }

        /// A drag ending outside the window with nothing accepting it opens the
        /// session in its own window — the behaviour the old drag handle had.
        func outlineView(
            _ outlineView: NSOutlineView,
            draggingSession session: NSDraggingSession,
            endedAt screenPoint: NSPoint,
            operation: NSDragOperation
        ) {
            guard let environment,
                  let frame = outlineView.window?.frame,
                  PopoutDragDecision.shouldPopOut(
                      operation: operation, endedAt: screenPoint, windowFrame: frame
                  ),
                  let string = session.draggingPasteboard.string(forType: .string),
                  case .sessions(let ids) = SidebarDragPayload.parse(string),
                  // One window for one session. A dragged-out batch would open a
                  // window per row, which is never what the gesture meant.
                  ids.count == 1, let id = ids.first
            else { return }
            environment.actions.openSessionWindow(id)
        }

        private struct ResolvedDrop {
            let plan: SidebarDropPlan
            let retargetedItem: Any?
            let retargetedIndex: Int
        }

        /// Turns the outline view's proposal into a store mutation, retargeting a
        /// drop *on* a row into an insertion beside it.
        private func plan(
            for info: NSDraggingInfo,
            item: Any?,
            childIndex index: Int,
            in outlineView: NSOutlineView
        ) -> ResolvedDrop? {
            guard let string = info.draggingPasteboard.string(forType: .string),
                  let payload = SidebarDragPayload.parse(string) else { return nil }

            var targetItem = item
            var targetIndex = index
            // A session is a leaf: a drop "on" one means "in front of it".
            if let node = item as? OutlineNode<SidebarItem>,
               node.payload.isLeafRow {
                let parent = outlineView.parent(forItem: node) as? OutlineNode<SidebarItem>
                targetIndex = outlineView.childIndex(forItem: node)
                targetItem = parent
            }

            let parent: SidebarDropParent
            switch (targetItem as? OutlineNode<SidebarItem>)?.payload {
            case .folder(let id): parent = .folder(id)
            case .project(let id): parent = .project(id)
            case .group(let id): parent = .group(id)
            case .session, .more, .none: parent = .root
            }

            let moving: SidebarItem?
            switch payload {
            case .project(let id): moving = .project(id)
            case .folder(let id): moving = .folder(id)
            case .sessions: moving = nil
            }
            if let moving {
                if case .project = parent, let node = targetItem as? OutlineNode<SidebarItem> {
                    targetIndex = outlineView.childIndex(forItem: node)
                    targetItem = outlineView.parent(forItem: node)
                }
                let container = (targetItem as? OutlineNode<SidebarItem>)?.payload
                let destination: UUID?
                switch container {
                case .folder(let id):
                    if case .folder(let movingID) = moving,
                       environment?.projectStore.folder(id, isInside: movingID) == true { return nil }
                    destination = id
                case nil: destination = nil
                default: return nil
                }
                if case .project(let id) = moving,
                   environment?.projectStore.projects.first(where: { $0.id == id })?.isScratchWorkspace == true { return nil }
                if case .folder(let id) = moving,
                   environment?.projectStore.projectFolders.contains(where: { $0.id == id }) != true { return nil }
                return ResolvedDrop(plan: .relocate(moving, folderID: destination, index: targetIndex),
                                    retargetedItem: targetItem, retargetedIndex: targetIndex)
            }

            return ResolvedDrop(
                plan: SidebarDropResolver.plan(
                    payload: payload,
                    parent: parent,
                    childIndex: targetIndex,
                    context: structure.dropContext
                ),
                retargetedItem: targetItem,
                retargetedIndex: targetIndex
            )
        }

        // MARK: - Context menu

        /// Right-click menus are AppKit's, so they work over the whole row and
        /// select the row they act on first — the titles are the ones the rows
        /// used to declare in SwiftUI.
        func menu(for row: Int) -> NSMenu? {
            guard let outlineView,
                  let node = outlineView.item(atRow: row) as? OutlineNode<SidebarItem>,
                  let environment else { return nil }
            let menu = NSMenu()
            switch node.payload {
            case .folder(let id):
                let store = environment.projectStore
                guard let folder = store.projectFolders.first(where: { $0.id == id }) else { return nil }
                add(to: menu, title: String(localized: "Customize Project Folder…")) {
                    environment.actions.editProjectFolder(folder)
                }
                add(to: menu, title: String(localized: "New Folder Inside…")) {
                    environment.actions.createSubfolder(id)
                }
                menu.addItem(.separator())
                if store.effectiveParent(ofFolder: id) != nil {
                    add(to: menu, title: String(localized: "Move to Top Level")) {
                        store.moveSidebarItem(.folder(id), into: nil, at: -1, siblings: [])
                    }
                }
                let targets = store.projectFolders.filter {
                    $0.id != store.effectiveParent(ofFolder: id) && !store.folder($0.id, isInside: id)
                }
                for target in targets.sorted(by: { store.folderPath($0.id) < store.folderPath($1.id) }) {
                    add(to: menu, title: String(localized: "Move into \(store.folderPath(target.id))")) {
                        store.moveSidebarItem(.folder(id), into: target.id, at: -1, siblings: [])
                        CollapsedProjects.shared.set(target.id, collapsed: false)
                    }
                }
                menu.addItem(.separator())
                add(to: menu, title: String(localized: "Remove Project Folder")) {
                    store.removeProjectFolder(id)
                }
            case .project(let id):
                guard let project = environment.projectStore.projects.first(where: { $0.id == id })
                else { return nil }
                // Uncoil's own scratch folder. Pinning and reordering are about
                // where a project sits among the others, and this one always
                // sits last; removing it would strand the sessions inside it
                // and it would come back the next time one was opened.
                if project.isScratchWorkspace {
                    let collapsed = CollapsedProjects.shared.contains(id)
                    add(
                        to: menu,
                        title: collapsed
                            ? String(localized: "Show Sessions")
                            : String(localized: "Hide Sessions")
                    ) {
                        CollapsedProjects.shared.set(id, collapsed: !collapsed)
                    }
                    add(
                        to: menu,
                        title: String(localized: "Open in Finder"),
                        image: OpenDirectoryMenuItems.finderIcon
                    ) {
                        NSWorkspace.shared.open(project.rootURL)
                    }
                    menu.addItem(.separator())
                    add(to: menu, title: String(localized: "Close Scratch")) {
                        environment.actions.closeScratch()
                    }
                    return menu
                }
                add(
                    to: menu,
                    title: project.isPinned == true ? String(localized: "Unpin") : String(localized: "Pin")
                ) { environment.projectStore.toggleProjectPin(id) }
                add(to: menu, title: String(localized: "Move Up")) {
                    environment.projectStore.nudgeProject(id, by: -1)
                }
                add(to: menu, title: String(localized: "Move Down")) {
                    environment.projectStore.nudgeProject(id, by: 1)
                }
                menu.addItem(.separator())
                add(to: menu, title: String(localized: "New Group…")) {
                    environment.actions.createGroup(project)
                }
                if project.folderID != nil {
                    add(to: menu, title: String(localized: "Remove from Project Folder")) {
                        environment.projectStore.moveSidebarItem(.project(id), into: nil, at: -1, siblings: [])
                    }
                }
                let store = environment.projectStore
                for folder in store.projectFolders
                    .filter({ $0.id != project.folderID })
                    .sorted(by: { store.folderPath($0.id) < store.folderPath($1.id) }) {
                    add(to: menu, title: String(localized: "Move to \(store.folderPath(folder.id))")) {
                        store.moveSidebarItem(.project(id), into: folder.id, at: -1, siblings: [])
                        CollapsedProjects.shared.set(folder.id, collapsed: false)
                    }
                }
                add(to: menu, title: String(localized: "Import Sessions…")) {
                    environment.actions.importSessions(project)
                }
                add(to: menu, title: String(localized: "Project Settings…")) {
                    environment.actions.customizeProject(project)
                }
                add(to: menu, title: String(localized: "Apply Blueprint…")) {
                    environment.actions.applyBlueprint(project)
                }
                let collapsed = CollapsedProjects.shared.contains(id)
                add(to: menu, title: collapsed ? String(localized: "Show Sessions") : String(localized: "Hide Sessions")) {
                    CollapsedProjects.shared.set(id, collapsed: !collapsed)
                }
                menu.addItem(.separator())
                for editor in PreferredEditor.available(forDirectory: project.rootURL) {
                    add(
                        to: menu,
                        title: String(localized: "Open in \(editor.displayName)"),
                        image: editor.appIcon
                    ) { editor.openProject(project.rootURL) }
                }
                add(
                    to: menu,
                    title: String(localized: "Open in Finder"),
                    image: OpenDirectoryMenuItems.finderIcon
                ) {
                    NSWorkspace.shared.open(project.rootURL)
                }
                add(to: menu, title: String(localized: "Remove from List")) {
                    environment.projectStore.removeProject(project)
                }
            case .group(let id):
                guard let group = environment.projectStore.sessionGroups
                    .first(where: { $0.id == id }) else { return nil }
                add(to: menu, title: String(localized: "Rename")) {
                    environment.actions.renameGroup(group)
                }
                add(to: menu, title: String(localized: "Delete Group")) {
                    environment.projectStore.removeGroup(id)
                    environment.selection.wrappedValue = .project(group.projectID)
                }
            case .session(let id):
                // Right-clicking inside a selection of several acts on all of
                // them: one Pause, not one per row.
                let batch = environment.selectedSessionIDs.wrappedValue
                if batch.count > 1, batch.contains(id) {
                    addBatchItems(to: menu, ids: batch, environment: environment)
                    return menu
                }
                guard let record = environment.projectStore.sessions.first(where: { $0.id == id })
                else { return nil }
                add(
                    to: menu,
                    title: record.isPinned == true ? String(localized: "Unpin") : String(localized: "Pin")
                ) { environment.projectStore.togglePin(id) }
                add(to: menu, title: String(localized: "Rename…")) {
                    environment.actions.renameSession(record)
                }
                // Ordering a session should not require a steady hand: the same
                // nudges projects have, applied among its siblings.
                add(to: menu, title: String(localized: "Move Up")) {
                    environment.projectStore.nudgeSession(id, by: -1)
                }
                add(to: menu, title: String(localized: "Move Down")) {
                    environment.projectStore.nudgeSession(id, by: 1)
                }
                if record.groupID != nil {
                    add(to: menu, title: String(localized: "Remove from Group")) {
                        environment.projectStore.moveSessions(
                            [id], toGroup: nil, inProject: record.projectID, at: -1
                        )
                    }
                }
                menu.addItem(.separator())
                add(to: menu, title: String(localized: "Open in a New Window")) {
                    environment.actions.openSessionWindow(id)
                }
                addSleepItems(to: menu, record: record, environment: environment)
                menu.addItem(.separator())
                // The session ID is what the control plane and the MCP tools
                // address a session by, so copying it is the fastest way to
                // hand one to an agent.
                add(to: menu, title: String(localized: "Copy the Session ID")) {
                    copyToPasteboard(id.uuidString)
                }
                if let providerID = record.providerSessionID, !providerID.isEmpty {
                    add(to: menu, title: String(localized: "Copy the Provider Session ID")) {
                        copyToPasteboard(providerID)
                    }
                }
                menu.addItem(.separator())
                add(to: menu, title: String(localized: "Delete the Session")) {
                    environment.actions.confirmDeleteSession(record)
                }
            case .more:
                return nil
            }
            return menu
        }

        /// Pause / Hibernate / Wake, offered only when the session's state allows
        /// it.
        ///
        /// Hibernation is absent rather than disabled for a provider that cannot
        /// resume: waking such a session would start a new conversation, and
        /// there is no honest way to label that as picking up where it left off.
        private func addSleepItems(
            to menu: NSMenu,
            record: SessionRecord,
            environment: RowEnvironment
        ) {
            let id = record.id
            let status = environment.sessionStore.status(of: id)
            var items: [(String, () -> Void)] = []

            if SessionSleep.canWake(status: status) {
                items.append((String(localized: "Wake"), {
                    guard let fresh = environment.projectStore.sessions
                        .first(where: { $0.id == id }) else { return }
                    SessionSleepService.wake(
                        fresh,
                        projectStore: environment.projectStore,
                        sessionStore: environment.sessionStore
                    )
                    environment.selection.wrappedValue = .session(id)
                }))
            }
            if case .success = SessionSleep.canSuspend(status: status) {
                items.append((String(localized: "Pause"), {
                    SessionSleepService.sleep(
                        record, mode: .suspended,
                        projectStore: environment.projectStore,
                        sessionStore: environment.sessionStore
                    )
                }))
            }
            if case .success = SessionSleep.canHibernate(
                status: status,
                provider: record.provider,
                providerSessionID: record.providerSessionID
            ) {
                items.append((String(localized: "Hibernate"), {
                    SessionSleepService.sleep(
                        record, mode: .hibernated,
                        projectStore: environment.projectStore,
                        sessionStore: environment.sessionStore
                    )
                }))
            }

            guard !items.isEmpty else { return }
            menu.addItem(.separator())
            for (title, action) in items {
                add(to: menu, title: title, action: action)
            }
        }

        /// The menu for a multi-selection of sessions. Each verb is offered
        /// when at least one selected session can take it, and says how many
        /// it will act on; sessions that cannot take it are left alone.
        private func addBatchItems(
            to menu: NSMenu,
            ids: Set<UUID>,
            environment: RowEnvironment
        ) {
            let projectStore = environment.projectStore
            let sessionStore = environment.sessionStore
            let records = projectStore.sessions.filter { ids.contains($0.id) }
            let header = NSMenuItem(
                title: String(localized: "\(records.count) Sessions Selected"),
                action: nil, keyEquivalent: ""
            )
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())

            func status(_ record: SessionRecord) -> AgentSessionStatus {
                sessionStore.status(of: record.id)
            }
            let working = records.filter { status($0).isWorking }
            let pausable = records.filter {
                if case .success = SessionSleep.canSuspend(status: status($0)) { return true }
                return false
            }
            let hibernatable = records.filter {
                if case .success = SessionSleep.canHibernate(
                    status: status($0), provider: $0.provider, providerSessionID: $0.providerSessionID
                ) { return true }
                return false
            }
            let wakeable = records.filter { SessionSleep.canWake(status: status($0)) }
            let live = records.filter {
                let s = status($0)
                return s != .terminated && s != .hibernated && s != .suspended
            }

            if !working.isEmpty {
                add(to: menu, title: String(localized: "Interrupt \(working.count) Working")) {
                    for record in working { TerminalRegistry.shared.interrupt(record.id) }
                }
            }
            if !pausable.isEmpty {
                add(to: menu, title: String(localized: "Pause \(pausable.count)")) {
                    for record in pausable {
                        SessionSleepService.sleep(
                            record, mode: .suspended,
                            projectStore: projectStore, sessionStore: sessionStore
                        )
                    }
                }
            }
            if !hibernatable.isEmpty {
                add(to: menu, title: String(localized: "Hibernate \(hibernatable.count)")) {
                    for record in hibernatable {
                        SessionSleepService.sleep(
                            record, mode: .hibernated,
                            projectStore: projectStore, sessionStore: sessionStore
                        )
                    }
                }
            }
            if !wakeable.isEmpty {
                add(to: menu, title: String(localized: "Wake \(wakeable.count)")) {
                    for record in wakeable {
                        guard let fresh = projectStore.sessions.first(where: { $0.id == record.id })
                        else { continue }
                        SessionSleepService.wake(
                            fresh, projectStore: projectStore, sessionStore: sessionStore
                        )
                    }
                }
            }
            if !live.isEmpty {
                menu.addItem(.separator())
                add(to: menu, title: String(localized: "End \(live.count) Sessions")) {
                    let actions = SessionActions(projects: projectStore, sessions: sessionStore)
                    for record in live { actions.close(record.id) }
                }
            }
            menu.addItem(.separator())
            add(to: menu, title: String(localized: "Delete \(records.count) Sessions…")) {
                environment.actions.confirmDeleteSelection()
            }
        }

        /// The menu for the space below the rows.
        func emptyAreaMenu() -> NSMenu? {
            guard let environment else { return nil }
            let menu = NSMenu()
            add(to: menu, title: String(localized: "New Project…")) {
                environment.actions.addProject()
            }
            add(to: menu, title: String(localized: "New Project Folder…")) { environment.actions.createProjectFolder() }
            menu.addItem(.separator())
            // The other way in, for whoever right-clicks before reaching for
            // the palette.
            for provider in environment.settings.launcherProviders {
                add(
                    to: menu,
                    title: String(localized: "One-off \(provider.displayName) Session")
                ) {
                    environment.actions.newScratchSession(provider)
                }
            }
            return menu
        }

        private func add(
            to menu: NSMenu, title: String, image: NSImage? = nil, action: @escaping () -> Void
        ) {
            let item = MenuItem(title: title, action: action)
            item.image = image
            menu.addItem(item)
        }

        /// Carries its own closure so menu actions do not need a selector
        /// per entry.
        private final class MenuItem: NSMenuItem {
            private let handler: () -> Void

            init(title: String, action: @escaping () -> Void) {
                handler = action
                super.init(title: title, action: #selector(fire), keyEquivalent: "")
                target = self
            }

            @available(*, unavailable)
            required init(coder: NSCoder) { fatalError("not supported") }

            @objc private func fire() { handler() }
        }
    }
}

/// Menu actions run outside the coordinator's lifetime expectations, so the
/// clipboard write stays a free function rather than a captured method.
private func copyToPasteboard(_ string: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
}

/// The outline view itself, for the two behaviours that need the mouse before
/// the table's default handling gets it.
final class SidebarOutlineView: NSOutlineView {
    weak var coordinator: SidebarOutline.Coordinator?

    override func layout() {
        super.layout()
        guard let column = tableColumns.first, let scrollView = enclosingScrollView else { return }
        let available = max(0, scrollView.contentSize.width - intercellSpacing.width)
        if abs(column.width - available) > 0.5 { column.width = available }
    }

    /// The whole row, edge to edge. An outline column insets its cells — room
    /// for a disclosure triangle and the intercell gap — which this list draws
    /// none of, so the rows started further in than the pinned tiles above
    /// them and stopped short of the right edge by a different amount. The
    /// rows inset themselves (`SidebarIndent.outer`), like everything else in
    /// the sidebar.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let rowRect = rect(ofRow: row)
        guard rowRect.width > 0 else { return super.frameOfCell(atColumn: column, row: row) }
        return rowRect
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        // Below the last row there is no project to act on, and right-clicking
        // there did nothing at all — including on a first run, where the empty
        // sidebar *is* the whole window and adding a project is the only thing
        // to do.
        guard row >= 0 else { return coordinator?.emptyAreaMenu() }
        // Right-clicking acts on the row under the cursor, so it becomes the
        // selected one unless it is already part of a selection being acted on.
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return coordinator?.menu(for: row)
    }

    /// Hides AppKit's disclosure triangle — the rows have no chevron of their
    /// own either — without telling the outline view the item has no outline
    /// cell, which is what would make the item impossible to collapse.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    /// A click on a project row opens or closes it, as well as selecting it.
    ///
    /// After `super`, not before: the table view's own mouse handling runs
    /// until the button comes back up — it is what starts a drag — so folding
    /// first would rearrange the rows under a click that had not finished, and
    /// the row it eventually acted on would be the wrong one.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let isPlainClick = event.clickCount == 1
            && event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control])
        let wasSelected = row >= 0 && coordinator?.isSelectedProjectRow(row) == true
        let start = NSEvent.mouseLocation

        super.mouseDown(with: event)

        guard isPlainClick, row >= 0 else { return }
        // A drag is not a click. Reordering a project by dragging it ends with
        // the same row selected, and folding it away underneath would be the
        // app answering a move with a disappearance.
        let end = NSEvent.mouseLocation
        guard abs(end.x - start.x) < 4, abs(end.y - start.y) < 4 else { return }
        coordinator?.projectRowWasClicked(row, wasSelectedBefore: wasSelected)
    }
}

/// The handful of things a sidebar row cannot do on its own, because they open a
/// window or a sheet owned by the screen around it.
struct SidebarRowActions {
    var openSessionWindow: (UUID) -> Void
    var customizeProject: (Project) -> Void
    /// Hands a stored setup prompt to a new session in this project.
    var applyBlueprint: (Project) -> Void
    /// Conversations Claude Code or Codex already has for the project.
    var importSessions: (Project) -> Void
    var createGroup: (Project) -> Void
    var renameGroup: (SessionGroup) -> Void
    var renameSession: (SessionRecord) -> Void
    var confirmDeleteSession: (SessionRecord) -> Void
    /// Raised from the empty space below the rows, where there is no project to
    /// act on and adding one is the only thing that makes sense.
    var addProject: () -> Void
    /// A session in Uncoil's scratch folder, belonging to no project.
    var newScratchSession: (AgentProvider) -> Void
    /// Closes the scratch workspace and the sessions in it. Asks first — the
    /// sessions are what it really removes.
    var closeScratch: () -> Void
    var createProjectFolder: () -> Void = {}
    var editProjectFolder: (ProjectFolder) -> Void = { _ in }
    /// A new folder inside the given one.
    var createSubfolder: (UUID) -> Void = { _ in }
    /// Asks before deleting every session in the current multi-selection.
    var confirmDeleteSelection: () -> Void = {}
}
