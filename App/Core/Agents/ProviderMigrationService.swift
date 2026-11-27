import Foundation

/// Applies and undoes a `ProviderMigrationPlan` against Uncoil's stores and the
/// successor CLI's config files.
///
/// The order is the safety argument:
/// 1. a `BackupService` snapshot of the touched stores, written to disk first;
/// 2. external config writes — hooks through their installer, MCP servers
///    through the adapter's `ConfigurationTransaction`, which keeps its own
///    backup;
/// 3. Uncoil's own stores;
/// 4. the ledger, which records every change's before and after.
///
/// A failure anywhere rolls back what was done and restores the snapshot. Undo
/// walks the ledger: each store value goes back to its "before", the MCP write
/// is rolled back, and the hooks are removed if the migration installed them.
/// Nothing here runs on its own — only from the user's Migrate and Undo.
@MainActor
struct ProviderMigrationService {
    var settings: SettingsStore
    var projects: ProjectStore
    var dataDirectory: URL
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    /// Hook install/uninstall, injectable so tests never need a helper binary.
    var installHooks: () throws -> Void = { try AntigravityHookInstaller.install() }
    var uninstallHooks: () throws -> Void = { try AntigravityHookInstaller.uninstall() }
    /// Test seam: fail after this many store changes, to exercise rollback.
    var failAfterStoreChanges: Int?

    enum Failure: Error, Equatable {
        case alreadyApplied
        case nothingToUndo
        case configWriteFailed(String)
        case injected
    }

    // MARK: - Planning

    /// The plan for a migration, read from the stores and config files now.
    func plan(
        migrationID: String,
        from: AgentProvider,
        to: AgentProvider,
        runningSessionIDs: Set<UUID>,
        sessionChoices: [UUID: ProviderMigrationPlan.SessionChoice] = [:]
    ) -> ProviderMigrationPlan {
        let ledger = ProviderMigrationLedger.load(dataDirectory: dataDirectory)
        guard ledger.activeEntry(for: migrationID) == nil else {
            return ProviderMigrationPlan(migrationID: migrationID, from: from, to: to, items: [])
        }
        let legacyRaw = (try? String(
            contentsOf: home.appendingPathComponent(".gemini/settings.json"), encoding: .utf8
        )) ?? ""
        let successorAdapter = JSONMCPAdapter(layout: .antigravity, homeDirectory: home)
        let successorRaw = (try? String(
            contentsOf: home.appendingPathComponent(JSONMCPConfigLayout.antigravity.configRelativePath),
            encoding: .utf8
        )) ?? ""
        let successorNames = Set(
            ((try? JSONMCPAdapter.parseServers(successorRaw, layout: successorAdapter.layout)) ?? [])
                .map(\.name)
        )
        let hooksRoot = (try? JSONSerialization.jsonObject(
            with: FileManager.default.contents(atPath: AntigravityHookInstaller.hooksURL(home: home).path) ?? Data()
        ) as? [String: Any]) ?? [:]
        let hooksInstalled = AntigravityHookInstaller.status(in: hooksRoot) == .installed
        return ProviderMigrationPlan.make(ProviderMigrationPlan.Input(
            migrationID: migrationID,
            from: from,
            to: to,
            defaultProvider: settings.defaultProvider,
            providerBehaviors: settings.providerBehaviors,
            extraArguments: settings.extraArguments,
            presets: settings.configuredPresets,
            launcherOrder: settings.launcher.order,
            uncoilAutoAllowedAgents: settings.uncoilAuto.allowedAgents,
            sessions: projects.sessions,
            runningSessionIDs: runningSessionIDs,
            sessionChoices: sessionChoices,
            keepSessionsByDefault: settings.apiKeyProviders.contains(from),
            successorHooksInstalled: to.reportsStatusThroughHooks ? hooksInstalled : nil,
            legacyMCPServers: from == .gemini
                ? ProviderMigrationPlan.legacyGeminiMCPServers(fromSettings: legacyRaw) : [],
            successorMCPServerNames: successorNames,
            projectsWithLegacySkills: projects.projectsWithWorkspaceFolder(".gemini/skills")
                .map { (id: $0.id, path: $0.rootPath) }
        ))
    }

    // MARK: - Applying

    @discardableResult
    func apply(_ plan: ProviderMigrationPlan, now: Date = .now) throws -> ProviderMigrationLedger.Entry {
        var ledger = ProviderMigrationLedger.load(dataDirectory: dataDirectory)
        guard ledger.activeEntry(for: plan.migrationID) == nil else { throw Failure.alreadyApplied }

        // 1. Snapshot.
        let backupService = BackupService(
            dataDirectory: dataDirectory,
            extensionLayout: ExtensionStoreLayout(root: dataDirectory.appendingPathComponent("extensions")),
            appVersion: appVersion
        )
        let snapshot = backupService.build(contents: [.settings, .sessions, .presets, .providerMigrations], now: now)
        let backupDirectory = dataDirectory.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let backupName = "provider-migration-\(plan.migrationID)-\(Int(now.timeIntervalSince1970)).json"
        try backupService.write(snapshot, to: backupDirectory.appendingPathComponent(backupName))

        var entry = ProviderMigrationLedger.Entry(
            migrationID: plan.migrationID,
            appliedAt: now,
            backupFile: "backups/\(backupName)",
            changes: [],
            mcpTransaction: nil,
            installedHooks: false
        )

        do {
            // 2. External config.
            if plan.changes.contains(.installHooks) {
                try installHooks()
                entry.installedHooks = true
            }
            let carried = plan.changes.compactMap { item -> ProviderMigrationPlan.MCPCandidate? in
                if case .carryMCPServer(let candidate) = item { return candidate }
                return nil
            }
            if !carried.isEmpty {
                entry.mcpTransaction = try writeMCPServers(carried)
            }

            // 3. Stores.
            var storeChanges = 0
            for item in plan.changes {
                if let failAfterStoreChanges, storeChanges >= failAfterStoreChanges {
                    throw Failure.injected
                }
                if let change = applyStoreChange(item, plan: plan) {
                    entry.changes.append(change)
                    storeChanges += 1
                }
            }

            // 4. Ledger.
            ledger.entries.append(entry)
            try ledger.save(dataDirectory: dataDirectory)
        } catch {
            rollback(entry, snapshot: snapshot, backupService: backupService)
            throw error
        }
        settings.appliedProviderMigrations = ledger.appliedMigrationIDs
        return entry
    }

    // MARK: - Undoing

    func undo(migrationID: String, now: Date = .now) throws {
        var ledger = ProviderMigrationLedger.load(dataDirectory: dataDirectory)
        guard let index = ledger.entries.lastIndex(where: { $0.migrationID == migrationID && $0.isActive })
        else { throw Failure.nothingToUndo }
        let entry = ledger.entries[index]
        revert(entry)
        ledger.entries[index].undoneAt = now
        try ledger.save(dataDirectory: dataDirectory)
        settings.appliedProviderMigrations = ledger.appliedMigrationIDs
    }

    // MARK: - Internals

    private func writeMCPServers(_ candidates: [ProviderMigrationPlan.MCPCandidate]) throws -> ConfigurationTransaction {
        let adapter = JSONMCPAdapter(layout: .antigravity, homeDirectory: home, binaryPathOverride: "agy")
        let path = home.appendingPathComponent(JSONMCPConfigLayout.antigravity.configRelativePath).path
        let installation = AgentInstallation(
            agent: .antigravity,
            binaryPath: "agy",
            configDirectory: home.appendingPathComponent(".gemini").path,
            skillsDirectory: nil,
            mcpConfigPath: path,
            version: nil,
            isAuthenticated: nil,
            detectedAt: .now
        )
        let configuration = try adapter.readConfiguration(installation)
        let changes = candidates.map { candidate in
            ConfigurationChange.addMCPServer(MCPServerDefinition(
                id: "antigravity:\(candidate.name)",
                name: candidate.name,
                transport: candidate.kind == .stdio ? .stdio : .http,
                command: candidate.command,
                arguments: candidate.arguments,
                url: candidate.url,
                environmentKeys: [],
                environment: candidate.environment,
                isEnabled: true
            ))
        }
        let planned = try adapter.plan(changes, for: configuration)
        var applied = JSONMCPAdapter.performApply(planned)
        guard applied.status == .applied else {
            throw Failure.configWriteFailed(applied.failureReason ?? applied.status.rawValue)
        }
        // The ledger must not carry the user's config contents.
        applied.pendingContent = nil
        return applied
    }

    private func rollbackMCP(_ transaction: ConfigurationTransaction) {
        if transaction.backupPath != nil {
            _ = JSONMCPAdapter.performRollback(transaction)
        } else {
            // There was no file before: the migration created it.
            try? FileManager.default.removeItem(atPath: transaction.configPath)
        }
    }

    private func rollback(
        _ entry: ProviderMigrationLedger.Entry,
        snapshot: UncoilBackup,
        backupService: BackupService
    ) {
        revert(entry, storesToo: false)
        // The snapshot is the authority for Uncoil's own files.
        _ = try? backupService.restore(snapshot)
        settings.reloadFromDisk()
        projects.reloadFromDisk()
    }

    private func revert(_ entry: ProviderMigrationLedger.Entry, storesToo: Bool = true) {
        if storesToo {
            for change in entry.changes.reversed() { revertStoreChange(change) }
        }
        if let transaction = entry.mcpTransaction { rollbackMCP(transaction) }
        if entry.installedHooks { try? uninstallHooks() }
    }

    /// Applies one store item; returns what it changed, or nil when it
    /// touched nothing (an external or report-only item).
    private func applyStoreChange(
        _ item: ProviderMigrationPlan.Item,
        plan: ProviderMigrationPlan
    ) -> ProviderMigrationLedger.Change? {
        let from = plan.from, to = plan.to
        switch item {
        case .defaultProvider:
            let before = settings.defaultProvider
            settings.defaultProvider = to
            settings.save()
            return .init(item: item.id, before: .string(before.rawValue), after: .string(to.rawValue))
        case .providerBehavior:
            guard let behavior = settings.providerBehaviors[from.rawValue] else { return nil }
            var copied = behavior
            // A working mode the successor does not have is not carried.
            if let mode = copied.workingMode, !AgentWorkingMode.options(for: to).contains(mode) {
                copied.workingMode = nil
            }
            settings.providerBehaviors[to.rawValue] = copied
            settings.save()
            return .init(item: item.id, before: nil, after: .string(to.rawValue))
        case .preset(let id, _):
            guard var presets = settings.configuredPresets,
                  let index = presets.firstIndex(where: { $0.id == id }) else { return nil }
            presets[index].provider = to
            settings.configuredPresets = presets
            settings.save()
            return .init(item: item.id, before: .string(from.rawValue), after: .string(to.rawValue))
        case .launcherEntry:
            let before = settings.launcher.order
            var order = before.map { $0 == from ? to : $0 }
            var seen = Set<AgentProvider>()
            order = order.filter { seen.insert($0).inserted }
            settings.restoreLauncherOrder(order)
            return .init(
                item: item.id,
                before: .array(before.map { .string($0.rawValue) }),
                after: .array(order.map { .string($0.rawValue) })
            )
        case .uncoilAutoAgent:
            let before = settings.uncoilAuto.allowedAgents
            settings.updateUncoilAuto { auto in
                var list = auto.allowedAgents ?? []
                if !list.contains(to.rawValue) { list.append(to.rawValue) }
                auto.allowedAgents = list
            }
            return .init(
                item: item.id,
                before: before.map { .array($0.map(JSONValue.string)) } ?? .null,
                after: .bool(true)
            )
        case .convertSession(let id, _):
            guard let record = projects.sessions.first(where: { $0.id == id }),
                  record.provider == from else { return nil }
            projects.setSessionProvider(id, to: to, providerSessionID: nil)
            return .init(
                item: item.id,
                before: .object([
                    "provider": .string(from.rawValue),
                    "providerSessionID": .string(optional: record.providerSessionID),
                ]),
                after: .string(to.rawValue)
            )
        case .installHooks, .carryMCPServer, .refuseMCPServer, .extraArguments,
             .keepSession, .deferSession, .renameWorkspaceSkills:
            return nil
        }
    }

    private func revertStoreChange(_ change: ProviderMigrationLedger.Change) {
        if change.item == "defaultProvider",
           let raw = change.before?.stringValue, let provider = AgentProvider(rawValue: raw) {
            settings.defaultProvider = provider
            settings.save()
        } else if change.item == "providerBehavior", let key = change.after?.stringValue {
            // The plan only copies when the successor had none, so removing
            // it is the "before".
            settings.providerBehaviors.removeValue(forKey: key)
            settings.save()
        } else if change.item.hasPrefix("preset."),
                  let raw = change.before?.stringValue, let provider = AgentProvider(rawValue: raw) {
            let id = String(change.item.dropFirst("preset.".count))
            guard var presets = settings.configuredPresets,
                  let index = presets.firstIndex(where: { $0.id == id }) else { return }
            presets[index].provider = provider
            settings.configuredPresets = presets
            settings.save()
        } else if change.item == "launcher", let values = change.before?.arrayValue {
            settings.restoreLauncherOrder(values.compactMap { $0.stringValue.flatMap(AgentProvider.init(rawValue:)) })
        } else if change.item == "uncoilAuto" {
            let before = change.before?.arrayValue?.compactMap(\.stringValue)
            settings.updateUncoilAuto { $0.allowedAgents = before }
        } else if change.item.hasPrefix("session."),
                  let id = UUID(uuidString: String(change.item.dropFirst("session.".count))),
                  let object = change.before?.objectValue,
                  let raw = object["provider"]?.stringValue,
                  let provider = AgentProvider(rawValue: raw) {
            projects.setSessionProvider(id, to: provider, providerSessionID: object["providerSessionID"]?.stringValue)
        }
    }
}
