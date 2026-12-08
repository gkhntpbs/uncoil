import AppKit
import Combine
import Foundation

/// Persists projects and session records as JSON under Application Support/Uncoil.
@MainActor
final class ProjectStore: ObservableObject {
    nonisolated static let currentSessionSchemaVersion = SessionRecord.currentMetadataVersion

    /// `sessions.json`. Read record by record: a record this build cannot
    /// decode — a provider added by a newer build, typically — is kept as raw
    /// JSON in `preserved` and written back unchanged, rather than failing the
    /// whole file and with it every other session.
    struct SessionDocument: Codable, Equatable {
        var schemaVersion: Int
        var sessions: [SessionRecord]
        /// Records this build could not read, exactly as they were.
        var preserved: [JSONValue] = []

        init(schemaVersion: Int, sessions: [SessionRecord], preserved: [JSONValue] = []) {
            self.schemaVersion = schemaVersion
            self.sessions = sessions
            self.preserved = preserved
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
            case sessions
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            let lenient = try container.decode(LenientArray<SessionRecord>.self, forKey: .sessions)
            sessions = lenient.elements
            preserved = lenient.preserved
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(schemaVersion, forKey: .schemaVersion)
            try container.encode(
                LenientArray(elements: sessions, preserved: preserved), forKey: .sessions
            )
        }
    }

    /// Session records from `sessions.json` this build could not read. Kept
    /// so a save never drops what a newer build wrote.
    private(set) var preservedSessionRecords: [JSONValue] = []

    @Published private(set) var projectFolders: [ProjectFolder] = []
    @Published private(set) var projects: [Project] = []
    @Published private(set) var sessions: [SessionRecord] = []
    @Published private(set) var sessionGroups: [SessionGroup] = []
    /// Every SSH host Uncoil knows, global; projects refer to them by alias.
    @Published private(set) var sshHosts: [SSHHost] = []

    /// Capabilities stamped onto newly created sessions; nil = the control
    /// plane's own default grant set.
    ///
    /// Mirrored here by `SettingsStore` rather than read from it: session
    /// creation happens in a dozen places that have no business knowing about
    /// settings, and the value is a single user preference either way.
    static var defaultSessionCapabilities: [String]?

    private let projectFoldersURL: URL
    private let projectsURL: URL
    private let sessionsURL: URL
    private let sessionGroupsURL: URL
    private let sshHostsURL: URL
    /// Where Uncoil keeps its own data — the scratch workspace lives under it.
    private let dataDirectory: URL

    init(directory: URL? = nil) {
        let base = directory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dataDirectory = base
        projectFoldersURL = base.appendingPathComponent("project-folders.json")
        projectsURL = base.appendingPathComponent("projects.json")
        sessionsURL = base.appendingPathComponent("sessions.json")
        sessionGroupsURL = base.appendingPathComponent("session-groups.json")
        sshHostsURL = base.appendingPathComponent("ssh-hosts.json")
        load()
        // A workspace whose sessions were pruned while the app was closed has
        // nothing left to show; it should not greet the next launch.
        closeScratchWorkspaceIfEmpty()
    }

    nonisolated static func defaultDirectory() -> URL {
        if let override = LaunchConfig.shared.dataDirectoryOverride {
            return override
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uncoil", isDirectory: true)
    }

    func saveProjectFolder(_ folder: ProjectFolder) {
        guard !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var folder = folder
        folder.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = projectFolders.firstIndex(where: { $0.id == folder.id }) {
            projectFolders[index] = folder
        } else {
            projectFolders.append(folder)
        }
        save()
    }

    /// Removing a folder keeps what was in it: its projects and sub-folders
    /// move up into the folder it sat in.
    func removeProjectFolder(_ id: UUID) {
        let parent = projectFolders.first { $0.id == id }?.parentID
        for index in projects.indices where projects[index].folderID == id {
            projects[index].folderID = parent
        }
        for index in projectFolders.indices where projectFolders[index].parentID == id {
            projectFolders[index].parentID = parent
        }
        projectFolders.removeAll { $0.id == id }
        save()
    }

    /// The folder a folder effectively sits in: nil when its parent no longer
    /// exists or the chain loops, so a damaged file never hides a folder.
    func effectiveParent(ofFolder id: UUID) -> UUID? {
        guard let parent = projectFolders.first(where: { $0.id == id })?.parentID,
              projectFolders.contains(where: { $0.id == parent }) else { return nil }
        var seen: Set<UUID> = [id]
        var cursor: UUID? = parent
        while let current = cursor {
            guard seen.insert(current).inserted else { return nil }
            cursor = projectFolders.first { $0.id == current }?.parentID
        }
        return parent
    }

    /// Whether `id` is `ancestor` or sits anywhere inside it.
    func folder(_ id: UUID, isInside ancestor: UUID) -> Bool {
        var cursor: UUID? = id
        var seen: Set<UUID> = []
        while let current = cursor, seen.insert(current).inserted {
            if current == ancestor { return true }
            cursor = effectiveParent(ofFolder: current)
        }
        return false
    }

    /// Every project in a folder or any folder inside it.
    func projectIDs(inFolder id: UUID) -> [UUID] {
        projects.filter { project in
            guard let folderID = project.folderID,
                  projectFolders.contains(where: { $0.id == folderID }) else { return false }
            return folder(folderID, isInside: id)
        }.map(\.id)
    }

    /// "Clients › Acme" — a folder's name with the folders above it.
    func folderPath(_ id: UUID) -> String {
        var names: [String] = []
        var cursor: UUID? = id
        var seen: Set<UUID> = []
        while let current = cursor, seen.insert(current).inserted,
              let folder = projectFolders.first(where: { $0.id == current }) {
            names.insert(folder.name, at: 0)
            cursor = effectiveParent(ofFolder: current)
        }
        return names.joined(separator: " › ")
    }

    func sidebarRoots(projectIDs: Set<UUID>? = nil) -> [SidebarItem] {
        sidebarChildren(of: nil, projectIDs: projectIDs)
    }

    /// The rows directly inside a folder (nil: the top of the sidebar), in
    /// order — sub-folders and projects interleaved by their sort index.
    func sidebarChildren(of folderID: UUID?, projectIDs: Set<UUID>? = nil) -> [SidebarItem] {
        let visible = projects.filter { projectIDs?.contains($0.id) ?? true }
        let folders = Set(projectFolders.map(\.id))
        let rows: [(SidebarItem, Double, Int)] = projectFolders.compactMap { folder in
            guard effectiveParent(ofFolder: folder.id) == folderID else { return nil }
            return (.folder(folder.id), folder.sortIndex, 0)
        } + visible.enumerated().compactMap { index, project in
            let home = project.folderID.flatMap { folders.contains($0) ? $0 : nil }
            guard home == folderID else { return nil }
            let rank = project.isScratchWorkspace ? 2 : (project.isPinned == true ? -1 : 0)
            return (.project(project.id), project.sortIndex ?? Double(index), rank)
        }
        return rows.sorted {
            if $0.2 != $1.2 { return $0.2 < $1.2 }
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            return $0.0.nodeID < $1.0.nodeID
        }.map { $0.0 }
    }

    func moveSidebarItem(_ item: SidebarItem, into folderID: UUID?, at index: Int, siblings: [SidebarItem]) {
        if let folderID, !projectFolders.contains(where: { $0.id == folderID }) { return }
        switch item {
        case .project(let id):
            guard let position = projects.firstIndex(where: { $0.id == id }),
                  !projects[position].isScratchWorkspace else { return }
            projects[position].folderID = folderID
        case .folder(let id):
            // A folder can go into another folder, never into itself or into
            // one of its own sub-folders.
            if let folderID, folder(folderID, isInside: id) { return }
            guard let position = projectFolders.firstIndex(where: { $0.id == id }) else { return }
            projectFolders[position].parentID = folderID
        default: return
        }
        let before = index >= 0 && index < siblings.count ? siblings[index...].first(where: { $0 != item }) : nil
        var order: [SidebarItem] = sidebarChildren(of: folderID)
        order.removeAll { $0 == item }
        let insertion = before.flatMap { order.firstIndex(of: $0) } ?? order.count
        order.insert(item, at: insertion)
        for (offset, row) in order.enumerated() {
            switch row {
            case .project(let id):
                if let position = projects.firstIndex(where: { $0.id == id }) {
                    projects[position].sortIndex = Double(offset)
                }
            case .folder(let id):
                if let position = projectFolders.firstIndex(where: { $0.id == id }) {
                    projectFolders[position].sortIndex = Double(offset)
                }
            default: break
            }
        }
        sortProjects()
        save()
    }

    // MARK: - Projects

    /// The scratch workspace, created the first time something asks for it.
    ///
    /// Lazily rather than at launch: someone who never opens a one-off session
    /// should not find a folder they did not ask for.
    @discardableResult
    func ensureScratchProject() -> Project {
        let directory = ScratchWorkspace.ensureDirectory(dataDirectory: dataDirectory)
        if let existing = scratchProject {
            // The folder can be deleted from under the record; the record is
            // what everything else refers to, so it is kept and the folder put
            // back rather than the other way round.
            return existing
        }
        var project = Project(name: ScratchWorkspace.name, rootPath: directory.path)
        project.isScratch = true
        project.iconName = "flask"
        projects.append(project)
        sortProjects()
        save()
        return project
    }

    /// Opens a one-off session and returns it. The whole feature, from the
    /// caller's side.
    @discardableResult
    func createScratchSession(
        provider: AgentProvider, accountID: UUID? = nil, now: Date = .now
    ) -> SessionRecord {
        let project = ensureScratchProject()
        return createSession(
            projectID: project.id,
            provider: provider,
            accountID: accountID,
            title: ScratchWorkspace.sessionTitle(for: provider, at: now)
        )
    }

    /// Adds a folder as a project and returns it, or nil when the folder is
    /// already one.
    ///
    /// Returning the project is not a convenience. `sortProjects` puts the
    /// scratch workspace last, so a caller reaching for `projects.last` gets
    /// Scratch rather than the folder the user just chose — and gets the wrong
    /// answer again when the add was a no-op. The only reliable way to know
    /// what was created is to be told.
    @discardableResult
    func addProject(at url: URL) -> Project? {
        let path = url.standardizedFileURL.path
        guard !projects.contains(where: { $0.rootPath == path }) else { return nil }
        let project = Project(name: url.lastPathComponent, rootPath: path)
        projects.append(project)
        sortProjects()
        save()
        return project
    }

    /// The projects the user opened. Excludes the scratch workspace, which is
    /// Uncoil's own folder and has no business in a list of someone's projects
    /// — a picker offering "apply this to Scratch" is offering nonsense.
    ///
    /// The sidebar deliberately does *not* use this: a one-off session has to
    /// be reachable, it just belongs at the bottom and marked as what it is.
    var visibleProjects: [Project] {
        projects.filter { !$0.isScratchWorkspace }
    }

    var scratchProject: Project? {
        projects.first { $0.isScratchWorkspace }
    }

    /// Sidebar order: pinned first, then whatever the user dragged into place,
    /// then the order they were added in — and the scratch workspace last
    /// whatever else is true of it.
    func sortProjects() {
        projects.sort {
            let leftRank = ProjectSortRank.rank(
                isScratch: $0.isScratchWorkspace, isPinned: $0.isPinned ?? false
            )
            let rightRank = ProjectSortRank.rank(
                isScratch: $1.isScratchWorkspace, isPinned: $1.isPinned ?? false
            )
            if leftRank != rightRank { return leftRank < rightRank }
            switch ($0.sortIndex, $1.sortIndex) {
            case let (left?, right?): return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return $0.createdAt < $1.createdAt
            }
        }
    }

    /// Drag-reorder: places `draggedID` before `targetID`. The first manual move
    /// freezes the current display order into indexes.
    func moveProject(_ draggedID: UUID, before targetID: UUID) {
        guard draggedID != targetID,
              let from = projects.firstIndex(where: { $0.id == draggedID }),
              var to = projects.firstIndex(where: { $0.id == targetID }) else { return }
        var ordered = projects
        let moved = ordered.remove(at: from)
        if from < to { to -= 1 }
        ordered.insert(moved, at: to)
        for (index, project) in ordered.enumerated() {
            guard let position = projects.firstIndex(where: { $0.id == project.id }) else { continue }
            projects[position].sortIndex = Double(index)
        }
        sortProjects()
        save()
    }

    /// Drag-reorder to an exact slot: `index` is a position in the current
    /// display order, the way an insertion point between two rows reads. Pinned
    /// projects still sort first afterwards, so a slot above them is honoured
    /// only as far as the pin allows.
    func moveProject(_ draggedID: UUID, toIndex index: Int) {
        guard projects.contains(where: { $0.id == draggedID }) else { return }
        let ordered = SidebarReorder.moved(projects.map(\.id), dragged: draggedID, toIndex: index)
        applyProjectOrder(ordered)
    }

    private func applyProjectOrder(_ ordered: [UUID]) {
        for (index, id) in ordered.enumerated() {
            guard let position = projects.firstIndex(where: { $0.id == id }) else { continue }
            projects[position].sortIndex = Double(index)
        }
        sortProjects()
        save()
    }

    /// Moves a project one step up or down among its peers, for the context
    /// menu — dragging is not the only way to reorder.
    func nudgeProject(_ id: UUID, by offset: Int) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard projects.indices.contains(target) else { return }
        // Crossing the pinned boundary takes the pinned state along; otherwise
        // the sort would put the project straight back where it was.
        if (projects[index].isPinned ?? false) != (projects[target].isPinned ?? false) {
            projects[index].isPinned = projects[target].isPinned
        }
        projects.swapAt(index, target)
        for position in projects.indices {
            projects[position].sortIndex = Double(position)
        }
        sortProjects()
        save()
    }

    func toggleProjectPin(_ id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].isPinned = !(projects[index].isPinned ?? false)
        sortProjects()
        save()
    }

    /// Longest-prefix match so agents running in worktree subdirectories
    /// still resolve to their project.
    func project(containing path: String) -> Project? {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return projects
            .filter { normalized == $0.rootPath || normalized.hasPrefix($0.rootPath + "/") }
            .max { $0.rootPath.count < $1.rootPath.count }
    }

    func updateProject(_ id: UUID, mutate: (inout Project) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        mutate(&projects[index])
        save()
    }

    func removeProject(_ project: Project) {
        projects.removeAll { $0.id == project.id }
        sessions.removeAll { $0.projectID == project.id }
        sessionGroups.removeAll { $0.projectID == project.id }
        // The cached page and task stores are kept alive per project so
        // reopening one is instant; a project that is gone keeps nothing.
        ProjectPageStore.shared.forget(project.id)
        ProjectTaskStores.forget(projectID: project.id)
        ProjectNotesStore.forget(projectID: project.id)
        // A removed project's secrets would otherwise stay in the Keychain
        // with nothing left that can show or delete them.
        VaultStore.shared(for: project.id).deleteEverything()
        VaultStore.forget(projectID: project.id)
        save()
    }

    // MARK: - SSH hosts

    func sshHost(alias: String) -> SSHHost? {
        sshHosts.first { $0.alias == alias }
    }

    /// The hosts a project's agents are told about.
    func sshHosts(for project: Project) -> [SSHHost] {
        ProjectContextBuilder.hosts(for: project, in: sshHosts)
    }

    func projects(usingSSHHost alias: String) -> [Project] {
        projects.filter { $0.sshHostAliases?.contains(alias) == true }
    }

    /// The block handed to agents started in this project; nil = nothing to say.
    func agentContext(for projectID: UUID) -> String? {
        guard let project = projects.first(where: { $0.id == projectID }) else { return nil }
        return ProjectContextBuilder.build(for: project, hosts: sshHosts)
    }

    /// Adds a host, or replaces the one called `previousAlias` — carrying every
    /// project association over to the new alias, so a rename is not a delete.
    func saveSSHHost(_ host: SSHHost, replacing previousAlias: String? = nil) {
        let oldAlias = previousAlias ?? host.alias
        if let index = sshHosts.firstIndex(where: { $0.alias == oldAlias }) {
            sshHosts[index] = host
        } else {
            sshHosts.append(host)
        }
        if oldAlias != host.alias {
            sshHosts.removeAll { $0.alias == host.alias && $0 != host }
            for index in projects.indices {
                guard var aliases = projects[index].sshHostAliases, aliases.contains(oldAlias) else { continue }
                aliases = aliases.map { $0 == oldAlias ? host.alias : $0 }
                projects[index].sshHostAliases = Self.unique(aliases)
            }
            save()
        }
        sshHosts.sort { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
        saveSSHHosts()
    }

    /// Forgets a host and every project's association with it.
    func removeSSHHost(alias: String) {
        sshHosts.removeAll { $0.alias == alias }
        var changed = false
        for index in projects.indices where projects[index].sshHostAliases?.contains(alias) == true {
            projects[index].sshHostAliases?.removeAll { $0 == alias }
            if projects[index].sshHostAliases?.isEmpty == true { projects[index].sshHostAliases = nil }
            changed = true
        }
        if changed { save() }
        saveSSHHosts()
    }

    func setSSHHost(_ alias: String, associated: Bool, with projectID: UUID) {
        updateProject(projectID) { project in
            var aliases = project.sshHostAliases ?? []
            if associated {
                if !aliases.contains(alias) { aliases.append(alias) }
            } else {
                aliases.removeAll { $0 == alias }
            }
            project.sshHostAliases = aliases.isEmpty ? nil : aliases
        }
    }

    /// Brings the snapshot of each remembered system host up to date with what
    /// the user's SSH config says now. The note is Uncoil's and is kept.
    func refreshSystemHosts(from entries: [SSHConfigEntry]) {
        var changed = false
        for index in sshHosts.indices where sshHosts[index].origin == .system {
            guard let entry = entries.first(where: { $0.alias == sshHosts[index].alias }) else { continue }
            var updated = entry.asHost
            updated.note = sshHosts[index].note
            if updated != sshHosts[index] {
                sshHosts[index] = updated
                changed = true
            }
        }
        if changed { saveSSHHosts() }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    func groups(for projectID: UUID) -> [SessionGroup] {
        sessionGroups
            .filter { $0.projectID == projectID }
            .sorted {
                switch ($0.sortIndex, $1.sortIndex) {
                case let (left?, right?): return left < right
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return $0.createdAt < $1.createdAt
                }
            }
    }

    @discardableResult
    func createGroup(projectID: UUID, name: String) -> SessionGroup? {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              projects.contains(where: { $0.id == projectID }) else { return nil }
        let group = SessionGroup(projectID: projectID, name: normalized)
        sessionGroups.append(group)
        save()
        return group
    }

    func updateGroup(_ id: UUID, mutate: (inout SessionGroup) -> Void) {
        guard let index = sessionGroups.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sessionGroups[index])
        save()
    }

    func removeGroup(_ id: UUID) {
        sessionGroups.removeAll { $0.id == id }
        for index in sessions.indices where sessions[index].groupID == id {
            sessions[index].groupID = nil
        }
        save()
    }

    func assignSessions(_ ids: Set<UUID>, to groupID: UUID?) {
        let projectID = groupID.flatMap { id in
            sessionGroups.first(where: { $0.id == id })?.projectID
        }
        for index in sessions.indices where ids.contains(sessions[index].id) {
            if let projectID, sessions[index].projectID != projectID { continue }
            sessions[index].groupID = groupID
        }
        save()
    }

    // MARK: - Sessions

    func sessions(for projectID: UUID) -> [SessionRecord] {
        sessions
            .filter { $0.projectID == projectID }
            .sorted {
                let leftPinned = $0.isPinned ?? false
                let rightPinned = $1.isPinned ?? false
                if leftPinned != rightPinned { return leftPinned }
                switch ($0.sortIndex, $1.sortIndex) {
                case let (left?, right?): return left < right
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return $0.lastActivityAt > $1.lastActivityAt
                }
            }
    }

    func sessions(in groupID: UUID) -> [SessionRecord] {
        guard let group = sessionGroups.first(where: { $0.id == groupID }) else { return [] }
        return sessions(for: group.projectID).filter { $0.groupID == groupID }
    }

    func activeSessions(for projectID: UUID) -> [SessionRecord] {
        sessions(for: projectID).filter { $0.endedAt == nil }
    }

    func sessionHistory(for projectID: UUID) -> [SessionRecord] {
        sessions(for: projectID)
            .filter { $0.endedAt != nil }
            .sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
    }

    /// Drag-reorder: places `draggedID` before `targetID` in its project.
    /// The first manual move freezes the current display order into indexes.
    func moveSession(_ draggedID: UUID, before targetID: UUID) {
        guard draggedID != targetID,
              let dragged = sessions.first(where: { $0.id == draggedID }) else { return }
        var ordered = sessions(for: dragged.projectID)
        guard let from = ordered.firstIndex(where: { $0.id == draggedID }),
              var to = ordered.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = ordered.remove(at: from)
        if from < to { to -= 1 }
        ordered.insert(moved, at: to)
        for (index, record) in ordered.enumerated() {
            updateSessionQuietly(record.id) { $0.sortIndex = Double(index) }
        }
        save()
        objectWillChange.send()
    }

    /// Drag-reorder plus regroup in one write: moves `ids` into `groupID`
    /// (`nil` meaning "out of any group") at child slot `index`.
    ///
    /// Session order is stored project-wide, so the slot — which the sidebar
    /// expresses relative to the rows of one group — is translated into a new
    /// order for every session in the project. One `save()`, one change
    /// notification, so the sidebar does not animate the regroup and the
    /// reorder as two separate steps.
    func moveSessions(
        _ ids: [UUID],
        toGroup groupID: UUID?,
        inProject projectID: UUID,
        at index: Int
    ) {
        if let groupID, sessionGroups.first(where: { $0.id == groupID })?.projectID != projectID {
            return
        }
        let moving = ids.filter { id in
            sessions.first(where: { $0.id == id })?.projectID == projectID
        }
        guard !moving.isEmpty else { return }

        let ordered = sessions(for: projectID)
        let siblings = ordered.filter { $0.groupID == groupID }.map(\.id)
        let newOrder = SidebarReorder.moved(
            ordered.map(\.id), siblings: siblings, dragged: moving, toIndex: index
        )
        for id in moving {
            updateSessionQuietly(id) { $0.groupID = groupID }
        }
        for (position, id) in newOrder.enumerated() {
            updateSessionQuietly(id) { $0.sortIndex = Double(position) }
        }
        save()
        objectWillChange.send()
    }

    /// Moves a session one step up or down among its siblings — the sessions in
    /// its own group, or the project's loose ones — for the context menu.
    ///
    /// Pinned sessions sort ahead of the rest, so a step that would cross that
    /// boundary carries the pin with it; otherwise the sort would put the
    /// session straight back where it was.
    func nudgeSession(_ id: UUID, by offset: Int) {
        guard let record = sessions.first(where: { $0.id == id }) else { return }
        let ordered = sessions(for: record.projectID)
        let siblings = ordered.filter { $0.groupID == record.groupID }
        guard let position = siblings.firstIndex(where: { $0.id == id }) else { return }
        let target = position + offset
        guard siblings.indices.contains(target) else { return }

        if (siblings[position].isPinned ?? false) != (siblings[target].isPinned ?? false) {
            updateSessionQuietly(id) { $0.isPinned = siblings[target].isPinned }
        }
        let newOrder = SidebarReorder.moved(
            ordered.map(\.id),
            siblings: siblings.map(\.id),
            dragged: [id],
            // A swap expressed as an insertion: stepping down lands past the
            // neighbour, which pre-removal indexing puts one further along.
            toIndex: offset < 0 ? target : target + 1
        )
        for (index, sessionID) in newOrder.enumerated() {
            updateSessionQuietly(sessionID) { $0.sortIndex = Double(index) }
        }
        save()
        objectWillChange.send()
    }

    private func updateSessionQuietly(_ id: UUID, mutate: (inout SessionRecord) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sessions[index])
    }

    /// Moves a session to another provider, for a provider migration and its
    /// undo. Writes nothing but the two fields: the activity time, title and
    /// order stay as they were, so an undo can put the record back exactly.
    func setSessionProvider(_ id: UUID, to provider: AgentProvider, providerSessionID: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].provider = provider
        sessions[index].providerSessionID = providerSessionID
        saveSessions()
    }

    /// Projects whose root still has a legacy workspace skills folder — for
    /// Gemini → Antigravity, `.gemini/skills`, which Antigravity reads as
    /// `.agents/skills`.
    func projectsWithWorkspaceFolder(_ relativePath: String) -> [Project] {
        projects.filter { project in
            var isDirectory: ObjCBool = false
            let path = project.rootURL.appendingPathComponent(relativePath).path
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
    }

    /// Names a session after its first prompt, and only then: a session whose
    /// title says something already keeps it, whether the user typed that
    /// title or an earlier prompt did.
    func adoptAutomaticTitle(_ candidate: String, for id: UUID) {
        guard let record = sessions.first(where: { $0.id == id }),
              record.hasPlaceholderTitle else { return }
        updateSession(id) { $0.title = candidate }
    }

    /// How stale `lastActivityAt` may get before a hook event refreshes it.
    static let activityResolution: TimeInterval = 30

    /// Stamps a session as active, at most once per `activityResolution`.
    ///
    /// Every hook event used to write `lastActivityAt = .now`, which published
    /// `sessions` and saved the whole file several times a second while an
    /// agent worked — re-rendering every screen observing this store, the task
    /// list with hundreds of rows included. Recency only has to be right to
    /// the half-minute for ordering and "active N minutes ago".
    func noteActivity(_ id: UUID, at now: Date = .now) {
        guard let record = sessions.first(where: { $0.id == id }) else { return }
        let elapsed = now.timeIntervalSince(record.lastActivityAt)
        if elapsed >= 0, elapsed < Self.activityResolution { return }
        updateSession(id) { $0.lastActivityAt = now }
    }

    /// Gives a session the name the user typed. An empty name hands it back
    /// to automatic naming: the placeholder returns, and the next prompt
    /// titles the session as it would a new one.
    func renameSession(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateSession(id) { record in
            if !trimmed.isEmpty {
                record.title = trimmed
            } else if record.provider == .terminal {
                record.title = "terminal"
            } else {
                record.title = "\(record.provider.rawValue): new session"
            }
        }
    }

    /// Conversations some session already points at, as
    /// `ImportableSession.key`s. Across every project: a conversation lives in
    /// one directory, and two sessions resuming it would be two agents writing
    /// one transcript.
    var importedConversationKeys: Set<String> {
        Set(sessions.compactMap { record in
            guard let id = record.providerSessionID, !id.isEmpty else { return nil }
            return ImportableSession.key(provider: record.provider, providerSessionID: id)
        })
    }

    /// Records conversations found in an agent's own store as sessions of
    /// this project.
    ///
    /// Each one arrives hibernated — the state of a session whose process is
    /// gone and whose conversation is not: waking it relaunches the agent with
    /// `--resume`, the same path a session put to sleep in Uncoil takes. Dates
    /// are the conversation's own, so recency and "active N days ago" are
    /// true from the start; they are recorded oldest first, so the newest ends
    /// up where a new session would, at the end of the list.
    ///
    /// A conversation some session already points at is skipped, so importing
    /// twice — or a list that went stale while it was open — adds nothing.
    @discardableResult
    func importSessions(_ items: [ImportableSession], into projectID: UUID) -> [SessionRecord] {
        guard projects.contains(where: { $0.id == projectID }) else { return [] }
        var taken = importedConversationKeys
        var imported: [SessionRecord] = []
        for item in items.sorted(by: { $0.startedAt < $1.startedAt })
        where item.provider.resumesConversation && taken.insert(item.id).inserted {
            var record = SessionRecord(
                projectID: projectID,
                provider: item.provider,
                accountID: item.accountID,
                title: item.title,
                worktreePath: item.worktreePath,
                createdAt: item.startedAt
            )
            record.lastActivityAt = item.lastActivityAt
            record.providerSessionID = item.providerSessionID
            record.capabilities = Self.defaultSessionCapabilities
            record.sortIndex = nextSortIndex(inProject: projectID)
            record.sleepMode = .hibernated
            record.sleptAt = item.lastActivityAt
            sessions.append(record)
            imported.append(record)
        }
        if !imported.isEmpty { save() }
        return imported
    }

    func togglePin(_ id: UUID) {
        updateSession(id) { $0.isPinned = !($0.isPinned ?? false) }
    }

    @discardableResult
    func createSession(
        projectID: UUID,
        provider: AgentProvider,
        accountID: UUID?,
        title: String,
        worktreePath: String? = nil,
        launchSelection: AgentLaunchSelection? = nil
    ) -> SessionRecord {
        var record = SessionRecord(
            projectID: projectID,
            provider: provider,
            accountID: accountID,
            title: title,
            worktreePath: worktreePath
        )
        // nil when default: an empty selection must not read as "configured".
        record.launchSelection = launchSelection?.isDefault == false ? launchSelection : nil
        record.capabilities = Self.defaultSessionCapabilities
        // Stamped at birth so the row never moves on its own afterwards.
        record.sortIndex = nextSortIndex(inProject: projectID)
        sessions.append(record)
        save()
        return record
    }

    func updateSession(_ id: UUID, mutate: (inout SessionRecord) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sessions[index])
        save()
    }

    func markSessionStarted(_ id: UUID) {
        updateSession(id) {
            if $0.endedAt != nil {
                $0.restartCount = ($0.restartCount ?? 0) + 1
            }
            $0.endedAt = nil
            $0.exitCode = nil
            $0.lastActivityAt = .now
            $0.metadataVersion = Self.currentSessionSchemaVersion
        }
    }

    func markSessionEnded(_ id: UUID, exitCode: Int32?) {
        updateSession(id) {
            $0.endedAt = .now
            $0.exitCode = exitCode
            $0.lastActivityAt = .now
            $0.metadataVersion = Self.currentSessionSchemaVersion
        }
    }

    /// Records that a session went to sleep. The record is untouched otherwise:
    /// a sleeping session is not a closed one, so `endedAt` stays nil and the
    /// session keeps its place, its title and its provider session id — which is
    /// the very thing waking it needs.
    func markSessionAsleep(_ id: UUID, mode: SessionSleepMode) {
        updateSession(id) {
            $0.sleepMode = mode
            $0.sleptAt = .now
            $0.metadataVersion = Self.currentSessionSchemaVersion
        }
    }

    func markSessionAwake(_ id: UUID) {
        updateSession(id) {
            $0.sleepMode = nil
            $0.sleptAt = nil
            $0.lastActivityAt = .now
            $0.metadataVersion = Self.currentSessionSchemaVersion
        }
    }

    /// Forgets a provider session id the provider itself no longer has.
    ///
    /// Without this the record stays bound to a conversation that is gone, and
    /// because a bound record is not a candidate for binding, it can never
    /// learn the id of the session that started in its place — so every later
    /// launch would try the same dead id again.
    func clearProviderSessionID(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].providerSessionID != nil
        else { return }
        sessions[index].providerSessionID = nil
        sessions[index].metadataVersion = Self.currentSessionSchemaVersion
        saveSessions()
        objectWillChange.send()
    }

    /// Points a session at the conversation its agent is in *now*, replacing
    /// whatever it pointed at before.
    ///
    /// For an agent that can switch conversations from inside itself — Codex's
    /// `/new` and `/resume` — so the record follows it rather than resuming the
    /// thread it started in. Refused when another session already owns the id.
    @discardableResult
    func bindProviderSessionID(_ providerSessionID: String, for id: UUID) -> Bool {
        guard !providerSessionID.isEmpty,
              !sessions.contains(where: {
                  $0.id != id && $0.providerSessionID == providerSessionID
              }),
              let index = sessions.firstIndex(where: { $0.id == id })
        else { return false }
        guard sessions[index].providerSessionID != providerSessionID else { return true }
        sessions[index].providerSessionID = providerSessionID
        sessions[index].metadataVersion = Self.currentSessionSchemaVersion
        saveSessions()
        objectWillChange.send()
        return true
    }

    @discardableResult
    func claimProviderSessionID(_ providerSessionID: String, for id: UUID) -> Bool {
        guard !providerSessionID.isEmpty,
              !sessions.contains(where: {
                  $0.id != id && $0.providerSessionID == providerSessionID
              }),
              let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].providerSessionID == nil
        else { return false }
        sessions[index].providerSessionID = providerSessionID
        sessions[index].metadataVersion = Self.currentSessionSchemaVersion
        saveSessions()
        objectWillChange.send()
        return true
    }

    func removeSession(_ id: UUID) {
        removeSessions([id])
    }

    func removeSessions(_ ids: Set<UUID>) {
        // Before the records go: the images a session was handed live in a
        // directory named after it, and once the record is gone there is
        // nothing left to say which directory that was.
        let leaving = sessions.filter { ids.contains($0.id) }
        sessions.removeAll { ids.contains($0.id) }
        save()
        discardDroppedImages(of: leaving)
        closeScratchWorkspaceIfEmpty()
    }

    /// Takes the scratch workspace out of the sidebar once nothing is in it.
    ///
    /// A one-off session is a thing you finish. The row that held it is not
    /// worth keeping afterwards: it says nothing, and it comes straight back
    /// the next time one is opened. An *ended* session still counts as
    /// something — its recording is still readable, and clearing the row would
    /// take that away without being asked.
    ///
    /// The folder is left alone. It is on disk, it may hold something worth
    /// keeping, and nothing here is entitled to delete a user's files.
    func closeScratchWorkspaceIfEmpty() {
        guard let scratch = scratchProject,
              sessions(for: scratch.id).isEmpty else { return }
        projects.removeAll { $0.id == scratch.id }
        ProjectPageStore.shared.forget(scratch.id)
        ProjectTaskStores.forget(projectID: scratch.id)
        save()
    }

    /// Closes the scratch workspace and everything in it.
    ///
    /// Deliberately not `removeProject`: that is for a folder the user added
    /// and can add again, while this one is Uncoil's and comes back on its own.
    /// What it really removes is the sessions — which is why the caller asks
    /// first.
    func closeScratchWorkspace() {
        guard let scratch = scratchProject else { return }
        let ids = Set(sessions(for: scratch.id).map(\.id))
        for id in ids {
            TerminalRegistry.shared.closeTerminal(for: id)
        }
        removeSessions(ids)
        // `removeSessions` clears it once it is empty; this covers a workspace
        // that was already empty when the user asked.
        closeScratchWorkspaceIfEmpty()
    }

    /// Deletes the dropped-image directories of sessions that have just gone.
    private func discardDroppedImages(of records: [SessionRecord]) {
        let directories: [(UUID, String)] = records.compactMap { record in
            guard let project = projects.first(where: { $0.id == record.projectID })
            else { return nil }
            return (record.id, record.workingDirectory(in: project))
        }
        guard !directories.isEmpty else { return }
        Task.detached(priority: .utility) {
            for (id, workingDirectory) in directories {
                SessionImageDropService.removeDirectory(
                    sessionID: id, workingDirectory: workingDirectory
                )
            }
        }
    }

    /// Sweeps drop directories no live session owns, per project root.
    ///
    /// A session removed while Uncoil was not running — or on another machine —
    /// leaves its images behind, and nothing else would ever clear them.
    func pruneDroppedImages() {
        var roots: [String: [UUID]] = [:]
        for project in projects {
            roots[project.rootPath] = []
        }
        for record in sessions {
            guard let project = projects.first(where: { $0.id == record.projectID })
            else { continue }
            roots[record.workingDirectory(in: project), default: []].append(record.id)
        }
        let snapshot = roots
        Task.detached(priority: .utility) {
            for (root, live) in snapshot {
                SessionImageDropService.pruneOrphans(
                    workingDirectory: root, liveSessionIDs: live
                )
            }
        }
    }

    // MARK: - Persistence

    /// Re-reads every file, after a restore wrote them underneath the store.
    func reloadFromDisk() {
        preservedSessionRecords = []
        load()
    }

    private func load() {
        if let data = try? Data(contentsOf: projectFoldersURL),
           let decoded = VersionedDocument<[ProjectFolder]>.decode(data, schema: .projectFolders) {
            projectFolders = decoded.payload
        }
        var needsSessionSave = false
        // A document written by a newer build is read but never rewritten:
        // saving it back would stamp our own, lower schema onto it.
        var sessionsAreOursToRewrite = true
        // Versioned document, falling back to the bare array an older build
        // wrote so an existing installation keeps its projects.
        if let data = try? Data(contentsOf: projectsURL),
           let decoded = VersionedDocument<[Project]>.decode(data, schema: .projects) {
            projects = decoded.payload
            sortProjects()
        }
        if let data = try? Data(contentsOf: sessionsURL) {
            if let document = try? JSONDecoder().decode(SessionDocument.self, from: data) {
                sessions = migrate(
                    document.sessions,
                    from: document.schemaVersion
                )
                preservedSessionRecords = document.preserved
                if document.schemaVersion < Self.currentSessionSchemaVersion {
                    needsSessionSave = true
                }
                sessionsAreOursToRewrite =
                    document.schemaVersion <= Self.currentSessionSchemaVersion
            } else if let legacy = try? JSONDecoder().decode(LenientArray<SessionRecord>.self, from: data) {
                sessions = migrate(legacy.elements, from: 1)
                preservedSessionRecords = legacy.preserved
                needsSessionSave = true
            }
        }
        if let data = try? Data(contentsOf: sessionGroupsURL),
           let decoded = VersionedDocument<[SessionGroup]>.decode(data, schema: .sessionGroups) {
            sessionGroups = decoded.payload
        }
        if let data = try? Data(contentsOf: sshHostsURL),
           let decoded = VersionedDocument<[SSHHost]>.decode(data, schema: .sshHosts) {
            sshHosts = decoded.payload
        }
        for index in sessions.indices
        where SessionAutoTitle.isTerminalReply(sessions[index].displayTitle) {
            sessions[index].title = "\(sessions[index].provider.rawValue): new session"
            if sessionsAreOursToRewrite { needsSessionSave = true }
        }
        if adoptMissingSortIndexes(), sessionsAreOursToRewrite {
            needsSessionSave = true
        }
        if needsSessionSave {
            saveSessions()
        }
    }

    /// Freezes the display order of every session that has never been given
    /// one, once, at load.
    ///
    /// Without an index the sort falls back to `lastActivityAt`, which moves
    /// every time an agent does anything — so the sidebar reshuffled itself
    /// while the user watched. Stamping the order they already see keeps it,
    /// and from then on only a drag or a nudge changes it.
    @discardableResult
    private func adoptMissingSortIndexes() -> Bool {
        let projectIDs = Set(sessions.filter { $0.sortIndex == nil }.map(\.projectID))
        guard !projectIDs.isEmpty else { return false }
        for projectID in projectIDs {
            for (index, record) in sessions(for: projectID).enumerated() {
                updateSessionQuietly(record.id) { $0.sortIndex = Double(index) }
            }
        }
        return true
    }

    /// The slot a newly created session takes: the end of its project's order.
    private func nextSortIndex(inProject projectID: UUID) -> Double {
        let highest = sessions
            .filter { $0.projectID == projectID }
            .compactMap(\.sortIndex)
            .max()
        return (highest ?? -1) + 1
    }

    private func save() {
        if let data = try? JSONEncoder().encode(VersionedDocument(
            schemaVersion: UncoilSchema.projectFolders.currentVersion, payload: projectFolders
        )) {
            try? data.write(to: projectFoldersURL, options: .atomic)
        }
        if let data = try? JSONEncoder().encode(VersionedDocument(
            schemaVersion: UncoilSchema.projects.currentVersion, payload: projects
        )) {
            try? data.write(to: projectsURL, options: .atomic)
        }
        saveSessions()
        if let data = try? JSONEncoder().encode(VersionedDocument(
            schemaVersion: UncoilSchema.sessionGroups.currentVersion, payload: sessionGroups
        )) {
            try? data.write(to: sessionGroupsURL, options: .atomic)
        }
    }

    private func saveSSHHosts() {
        if let data = try? JSONEncoder().encode(VersionedDocument(
            schemaVersion: UncoilSchema.sshHosts.currentVersion, payload: sshHosts
        )) {
            try? data.write(to: sshHostsURL, options: .atomic)
        }
    }

    private func saveSessions() {
        let document = SessionDocument(
            schemaVersion: Self.currentSessionSchemaVersion,
            sessions: sessions,
            preserved: preservedSessionRecords
        )
        if let data = try? JSONEncoder().encode(document) {
            try? data.write(to: sessionsURL, options: .atomic)
        }
    }

    private func migrate(
        _ records: [SessionRecord],
        from schemaVersion: Int
    ) -> [SessionRecord] {
        records.map { record in
            var migrated = record
            if schemaVersion < 2 {
                migrated.metadataVersion = Self.currentSessionSchemaVersion
                migrated.restartCount = migrated.restartCount ?? 0
            }
            return migrated
        }
    }
}

/// Runtime status per session record (in-memory; terminals do not survive quit).
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var statuses: [UUID: AgentSessionStatus] = [:]
    @Published private(set) var details: [UUID: String] = [:]
    @Published private(set) var codexAuthentication: [UUID: CodexAuthenticationState] = [:]
    @Published private(set) var codexApprovals: [UUID: CodexApprovalRequest] = [:]
    /// The model an agent said it was using, when its hook payload carried one.
    /// Only the agent can see a `/model` typed inside the session.
    @Published private(set) var reportedModel: [UUID: String] = [:]

    func setReportedModel(_ model: String, for recordID: UUID) {
        guard !model.isEmpty, reportedModel[recordID] != model else { return }
        reportedModel[recordID] = model
    }

    /// Bumped to force a session's terminal view to rebuild (palette "restart").
    @Published private(set) var restartCounter: [UUID: Int] = [:]

    func bumpRestart(_ id: UUID) {
        restartCounter[id, default: 0] += 1
    }
    var hookServer: HookServer?
    /// Retains the control-plane socket server (MCP → app) for its lifetime.
    var controlServer: ControlPlaneServer?
    var extensionSecretServer: ExtensionSecretServer?
    /// Directional control-plane permission requests (shared with the UI).
    var permissionService: PermissionService?
    /// Who has been notified about what, and when. Backs both the once-per-state
    /// dedup and the repeat reminders.
    var notificationLedger = NotificationLedger()
    /// Says whether an event for a session stays quiet because an Uncoil Auto
    /// conversation is directing it. nil ⇒ nothing is muted.
    var directedNotificationFilter: (@MainActor (UUID, NotificationEvent) -> Bool)?
    /// Repeats reminders for states nobody has answered yet.
    var reminderTimer: Timer?

    /// Sessions carrying an event the user has not looked at yet.
    ///
    /// Status alone cannot carry this: a finished turn goes back to `.idle`,
    /// which is also what every quiet session looks like. Derived from
    /// `attentionLedger`, which is the one notion of "seen" — the sidebar, the
    /// Dock badge and the Attention Center all read it.
    @Published var unseenAttention: Set<UUID> = []

    /// Occurrences and acknowledgements per session (`AttentionLedger`).
    @Published var attentionLedger = AttentionLedger()
    /// Marked rows the list-level `AttentionBudget` lets move.
    @Published var animatingAttention: Set<UUID> = []
    /// What each surface (main detail, split pane, pop-out) is showing.
    var attentionViewers: [String: AttentionViewer] = [:]
    /// Whether Uncoil is frontmost. Injected so tests need no running app.
    var appIsActive: @MainActor () -> Bool = { NSApp?.isActive ?? false }
    /// The attention settings in force; `AttentionMotion` mirrors the store's.
    var attentionSettings: @MainActor () -> AttentionSettings = { AttentionMotion.shared.settings }
    /// Whether an Uncoil Auto conversation is driving a session.
    var isDirectedByUncoilAuto: @MainActor (UUID) -> Bool = { _ in false }
    /// The Attention Center whose rows share this store's read state.
    weak var attentionCenter: AttentionStore?
    /// Off in tests that drive the dwell with an explicit clock.
    var scheduleAcknowledgementChecks = true
    /// Where an event goes once the policy says yes. Empty ⇒ the banner alone.
    var notificationSinks: [NotificationSink] = []
    /// Whether the companion bridge runs with a device paired — the condition
    /// under which the Watch/iPhone channel is a way out at all.
    var companionDelivering: @MainActor () -> Bool = { false }
    private var attentionSettingsObserver: AnyCancellable?

    /// Sub-agents each session's agent is still running. Not published: the
    /// status it drives is.
    var subagents = SubagentLedger()

    init() {
        attentionSettingsObserver = AttentionMotion.shared.$settings
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.recomputeAttentionBudget() }
            }
    }

    /// A notification-worthy moment, by hand. Kept for the callers and tests
    /// that predate the ledger; it is an `unread` occurrence now.
    func markAttention(_ recordID: UUID) {
        attentionLedger.occur(recordID, trigger: .unread, unread: true, at: Date())
        syncUnseenAttention()
    }

    /// Marks the session seen, whatever the acknowledgement mode says about
    /// viewing — this is the explicit "I have looked" path.
    func clearAttention(_ recordID: UUID) {
        acknowledge(recordID, origin: .explicit)
    }

    func wantsAttention(_ recordID: UUID) -> Bool {
        unseenAttention.contains(recordID) || status(of: recordID).needsAttention
    }

    func status(of recordID: UUID) -> AgentSessionStatus {
        statuses[recordID] ?? .unknown
    }

    /// Sessions the daemon did not list, counted per handshake.
    ///
    /// One absence is not a death. The daemon can answer `list` in the moment
    /// between restarting and re-adopting what it had, and the old code wrote
    /// that moment straight to disk: a daemon that hiccuped closed every
    /// running agent in the sidebar, permanently, with no way back.
    private var missedHandshakes: [UUID: Int] = [:]

    /// How many consecutive handshakes may miss a session before it counts as
    /// gone. Two, and the second is asked for deliberately a moment later.
    static let handshakesBeforeEnded = 2

    /// Brings the sidebar back in line with what the runtime daemon actually
    /// still has, after a launch or a reconnect.
    ///
    /// Statuses are transient — they live in memory and start empty — while
    /// agents live in the daemon and outlive the app. So every restored session
    /// read as Closed until it was clicked, including the ones still working,
    /// and the record's own `endedAt` said the opposite. The daemon is the only
    /// thing that knows; this asks it and makes both agree.
    ///
    /// Sessions the daemon has never heard of are genuinely gone: the
    /// in-process fallback dies with the app, and so does anything it ran.
    /// - Returns: the sessions the daemon did not account for and that are not
    ///   yet being called closed — the caller asks the daemon again, and the
    ///   second answer is the one that decides.
    @discardableResult
    func reconcile(
        aliveSessionIDs: Set<UUID>,
        records: [SessionRecord],
        markEnded: (UUID) -> Void
    ) -> Set<UUID> {
        var unaccountedFor: Set<UUID> = []
        for record in records {
            // The record says this session is over. A status still claiming
            // otherwise is the stale one — the old code skipped these records
            // entirely, so nothing ever corrected that direction.
            guard record.endedAt == nil else {
                if status(of: record.id).isKnownLive {
                    setStatus(.terminated, origin: .lifecycle, for: record.id)
                }
                missedHandshakes[record.id] = nil
                continue
            }
            // Uncoil Auto lives in the app, not in the daemon: it has no
            // process to be missing, and its absence from the list says nothing.
            if record.provider == .uncoil {
                missedHandshakes[record.id] = nil
                if !status(of: record.id).isKnownLive { setStatus(.idle, origin: .lifecycle, for: record.id) }
                continue
            }
            // A sleeping session is absent from the daemon on purpose — a
            // hibernated one has no process at all — so the daemon's list says
            // nothing about it. Reconciling it would answer "I put this to
            // sleep" with "this session is over".
            if let mode = record.sleepMode {
                setStatus(SessionSleep.status(for: mode), origin: .lifecycle, for: record.id)
                missedHandshakes[record.id] = nil
                continue
            }
            if aliveSessionIDs.contains(record.id) {
                missedHandshakes[record.id] = nil
                // Alive, but nothing has happened in it since the app started.
                // For an agent the hooks will refine this within a turn.
                if !status(of: record.id).isKnownLive {
                    setStatus(.idle, origin: .lifecycle, for: record.id)
                }
            } else {
                let misses = (missedHandshakes[record.id] ?? 0) + 1
                missedHandshakes[record.id] = misses
                if misses >= Self.handshakesBeforeEnded {
                    missedHandshakes[record.id] = nil
                    setStatus(.terminated, origin: .lifecycle, for: record.id)
                    markEnded(record.id)
                } else {
                    // Missing once. Say so plainly instead of announcing a
                    // death the next answer may well contradict.
                    setStatus(.unknown, origin: .lifecycle, for: record.id)
                    unaccountedFor.insert(record.id)
                }
            }
        }
        return unaccountedFor
    }

    func detail(of recordID: UUID) -> String? {
        details[recordID]
    }

    /// Changes a session's status if the transition is legal for `origin`
    /// (see `AgentSessionStatus.allowsTransition`). A refused change leaves the
    /// detail line alone too, so a stale event cannot rewrite it either.
    @discardableResult
    func setStatus(
        _ status: AgentSessionStatus,
        detail: String? = nil,
        origin: AgentSessionStatus.Origin = .event,
        for recordID: UUID
    ) -> Bool {
        guard self.status(of: recordID).allowsTransition(to: status, from: origin) else {
            return false
        }
        // Hook and PTY events repeat the same status many times per second;
        // publishing only real changes keeps the whole window from re-rendering
        // on every event.
        let previous = self.status(of: recordID)
        if statuses[recordID] != status {
            plainInputPrompt.remove(recordID)
            statuses[recordID] = status
            recordStatusOccurrence(status, previous: previous, for: recordID)
            recomputeAttentionBudget()
            ActivityRecorder.shared?.statusChanged(recordID, to: status)
        }
        if details[recordID] != detail { details[recordID] = detail }
        return true
    }

    /// Sessions whose "waiting for input" came with positive evidence of a
    /// plain input prompt (`ClaudeInputPromptEvidence`). Any status change
    /// clears it; only a reply from a device reads it.
    private(set) var plainInputPrompt: Set<UUID> = []

    /// Records whether the current "waiting for input" is a plain prompt.
    /// Ignored for any other status.
    func setInputPromptEvidence(_ confirmed: Bool, for recordID: UUID) {
        guard confirmed, status(of: recordID) == .waitingForInput else {
            plainInputPrompt.remove(recordID)
            return
        }
        plainInputPrompt.insert(recordID)
    }

    func isAtPlainInputPrompt(_ recordID: UUID) -> Bool {
        status(of: recordID) == .waitingForInput && plainInputPrompt.contains(recordID)
    }

    func setCodexAuthentication(_ state: CodexAuthenticationState, for recordID: UUID) {
        codexAuthentication[recordID] = state
    }

    func setCodexApproval(_ request: CodexApprovalRequest?, for recordID: UUID) {
        codexApprovals[recordID] = request
    }

    /// Providers whose hook events always carry `uncoil_provider`.
    nonisolated static let providersThatNameThemselves: Set<AgentProvider> = [.antigravity]

    /// The session a hook event belongs to.
    ///
    /// The agent tells us who it is — every Claude hook payload carries its own
    /// `session_id`, which Uncoil already stores on the record as
    /// `providerSessionID`. Matching on that first is what keeps two agents in
    /// one project apart; without it every event in a project landed on
    /// whichever session started last, so one agent's "running / waiting for
    /// permission" was shown on all of them.
    ///
    /// The fallbacks only cover the moment before an agent has identified
    /// itself: prefer a live session in the event's own directory that is not
    /// yet bound to any provider session, then any unbound live session, and
    /// only then the newest live one.
    func sessionID(
        forProviderSessionID providerSessionID: String?,
        cwd: String?,
        projectSessions: [SessionRecord],
        project: Project,
        eventProvider: AgentProvider? = nil
    ) -> UUID? {
        // An event that says which agent sent it lands only on that agent's
        // sessions, and one that does not — Claude Code's, Hermes' — never
        // lands on a session whose agent always says. Antigravity's events
        // name their provider, so a Claude event can no longer be guessed onto
        // an Antigravity row, nor the other way round.
        let projectSessions = projectSessions.filter { record in
            if let eventProvider { return record.provider == eventProvider }
            return !Self.providersThatNameThemselves.contains(record.provider)
        }
        // Agent sessions only. A hook event comes from an agent, and every
        // branch below ends in a guess — nearest cwd, then newest live session
        // — so leaving terminal sessions in the pool let those guesses land on
        // a plain shell, which is how a terminal row ended up announcing that
        // Claude was waiting for input.
        //
        // A session that has told us its own id is matched whatever state it
        // is in short of closed: one restored at launch reads as `unknown`
        // until the daemon answers, and it is exactly then — the first hook of
        // the session — that we most need to recognise it.
        let notClosed = projectSessions.filter {
            $0.provider.isAgent && status(of: $0.id) != .terminated
        }

        if let providerSessionID,
           let bound = notClosed.first(where: { $0.providerSessionID == providerSessionID }) {
            return bound.id
        }

        // Every branch from here is a guess, so the pool narrows to sessions
        // that could actually have sent this: known to be alive, and running a
        // provider that reports through hooks at all. Gemini emits nothing and
        // never binds a provider session id, which made every unattributed
        // Claude event land on a Gemini row and show one agent's work as
        // another's.
        let live = notClosed.filter {
            status(of: $0.id).isKnownLive && $0.provider.reportsStatusThroughHooks
        }

        let unbound = live.filter { $0.providerSessionID == nil }
        if let cwd {
            let target = Self.normalizedPath(cwd)
            let here = unbound.filter {
                Self.normalizedPath($0.workingDirectory(in: project)) == target
            }
            if let match = here.max(by: { $0.createdAt < $1.createdAt }) { return match.id }
        }
        if let match = unbound.max(by: { $0.createdAt < $1.createdAt }) { return match.id }

        // An event that names a provider session nobody is bound to belongs to
        // an agent Uncoil does not own — a sub-agent spawned by the Task tool
        // carries its own session id — and attributing it to the newest live
        // session means writing one agent's activity onto another's row.
        //
        // That is what made a waiting agent notify over and over: the sub-agent's
        // tool events flipped the parent out of `waitingForInput`, the reminder
        // sweep dropped the ledger entry because the status no longer matched,
        // and the parent's next wait counted as a first banner rather than a
        // capped reminder. So the guess stops here when the event identifies
        // itself; only an event naming no session at all may fall through.
        guard providerSessionID == nil else { return nil }
        return live.max(by: { $0.createdAt < $1.createdAt })?.id
    }

    /// Trailing-slash and symlink differences are not a different directory.
    static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
