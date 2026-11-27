import Foundation

// MARK: - Plan

/// What a provider migration would change, worked out before anything is.
///
/// Pure: built from a snapshot of Uncoil's stores and of the two CLIs'
/// config files, so the preview the user reads and the change that is applied
/// come from the same list. Generic over the two providers — the Gemini →
/// Antigravity migration is the first instance, not a special case.
struct ProviderMigrationPlan: Equatable {
    /// A remote MCP server's transport, as the legacy config spelled it.
    enum MCPKind: String, Equatable, Codable {
        case stdio
        /// Streamable HTTP (`httpUrl` in the Gemini CLI's settings).
        case streamableHTTP
        /// Server-sent events (`url` in the Gemini CLI's settings).
        case sse
    }

    struct MCPCandidate: Equatable {
        var name: String
        var kind: MCPKind
        var command: String?
        var arguments: [String] = []
        var environment: [String: String] = [:]
        var url: String?
    }

    enum SessionChoice: String, Equatable, Codable {
        /// Provider becomes the successor; the stored conversation id is
        /// cleared, so the next launch starts a new conversation.
        case convert
        case keep
    }

    enum Item: Equatable, Identifiable {
        /// The successor's hooks into its own hook file.
        case installHooks
        /// A user MCP server copied into the successor's config.
        case carryMCPServer(MCPCandidate)
        /// A user MCP server that cannot be carried, and why.
        case refuseMCPServer(name: String, reason: String)
        case defaultProvider
        case providerBehavior
        /// Listed for the user to re-enter: flags differ between the CLIs.
        case extraArguments(String)
        case preset(id: String, name: String)
        case launcherEntry
        case uncoilAutoAgent
        case convertSession(id: UUID, title: String)
        case keepSession(id: UUID, title: String)
        /// Running now: never converted in place.
        case deferSession(id: UUID, title: String)
        /// A project with workspace files to rename — reported only, and
        /// offered as its own action.
        case renameWorkspaceSkills(projectID: UUID, path: String)

        var id: String {
            switch self {
            case .installHooks: "hooks"
            case .carryMCPServer(let candidate): "mcp.\(candidate.name)"
            case .refuseMCPServer(let name, _): "mcp-refused.\(name)"
            case .defaultProvider: "defaultProvider"
            case .providerBehavior: "providerBehavior"
            case .extraArguments: "extraArguments"
            case .preset(let id, _): "preset.\(id)"
            case .launcherEntry: "launcher"
            case .uncoilAutoAgent: "uncoilAuto"
            case .convertSession(let id, _), .keepSession(let id, _), .deferSession(let id, _):
                "session.\(id.uuidString)"
            case .renameWorkspaceSkills(let id, _): "skills.\(id.uuidString)"
            }
        }

        /// Whether "Migrate" changes something for this item, as opposed to
        /// reporting it.
        var isChange: Bool {
            switch self {
            case .installHooks, .carryMCPServer, .defaultProvider, .providerBehavior,
                 .preset, .launcherEntry, .uncoilAutoAgent, .convertSession:
                true
            case .refuseMCPServer, .extraArguments, .keepSession, .deferSession,
                 .renameWorkspaceSkills:
                false
            }
        }
    }

    var migrationID: String
    var from: AgentProvider
    var to: AgentProvider
    var items: [Item]

    var changes: [Item] { items.filter(\.isChange) }
    var reportOnly: [Item] { items.filter { !$0.isChange } }
    /// Nothing left to do — re-running an applied migration lands here.
    var isEmpty: Bool { changes.isEmpty }

    /// Everything the plan reads, gathered by the caller.
    struct Input {
        var migrationID: String
        var from: AgentProvider
        var to: AgentProvider
        var defaultProvider: AgentProvider
        var providerBehaviors: [String: ProviderBehavior]
        var extraArguments: [String: String]
        var presets: [SessionPreset]?
        var launcherOrder: [AgentProvider]
        var uncoilAutoAllowedAgents: [String]?
        var sessions: [SessionRecord]
        var runningSessionIDs: Set<UUID> = []
        /// Per-session choices the user made; a missing one takes the default.
        var sessionChoices: [UUID: SessionChoice] = [:]
        /// API-key users keep their sessions unless they say otherwise.
        var keepSessionsByDefault = false
        /// Whether the successor's hooks are already in. nil = the successor
        /// has no hooks to install.
        var successorHooksInstalled: Bool?
        var legacyMCPServers: [MCPCandidate] = []
        var successorMCPServerNames: Set<String> = []
        /// Projects whose root holds the legacy workspace skills folder.
        var projectsWithLegacySkills: [(id: UUID, path: String)] = []
    }

    static func make(_ input: Input) -> ProviderMigrationPlan {
        var items: [Item] = []
        if input.successorHooksInstalled == false { items.append(.installHooks) }

        for server in input.legacyMCPServers.sorted(by: { $0.name < $1.name })
        where !input.successorMCPServerNames.contains(server.name) {
            // The CLI's own first-run import may already have carried it; the
            // plan diffs against the destination rather than copying blindly.
            switch server.kind {
            case .stdio, .streamableHTTP:
                items.append(.carryMCPServer(server))
            case .sse:
                items.append(.refuseMCPServer(
                    name: server.name,
                    reason: String(localized: "\(input.to.descriptor.fullName) does not support SSE servers.")
                ))
            }
        }

        if input.defaultProvider == input.from { items.append(.defaultProvider) }
        if input.providerBehaviors[input.from.rawValue] != nil,
           input.providerBehaviors[input.to.rawValue] == nil {
            items.append(.providerBehavior)
        }
        if let arguments = input.extraArguments[input.from.rawValue]?
            .trimmingCharacters(in: .whitespaces), !arguments.isEmpty {
            items.append(.extraArguments(arguments))
        }
        for preset in input.presets ?? [] where preset.provider == input.from {
            items.append(.preset(id: preset.id, name: preset.name))
        }
        if input.launcherOrder.contains(input.from) { items.append(.launcherEntry) }
        if let allowed = input.uncoilAutoAllowedAgents,
           allowed.contains(input.from.rawValue), !allowed.contains(input.to.rawValue) {
            items.append(.uncoilAutoAgent)
        }
        for session in input.sessions where session.provider == input.from {
            let title = session.displayTitle
            if input.runningSessionIDs.contains(session.id) {
                items.append(.deferSession(id: session.id, title: title))
                continue
            }
            let choice = input.sessionChoices[session.id]
                ?? (input.keepSessionsByDefault ? .keep : .convert)
            items.append(choice == .convert
                ? .convertSession(id: session.id, title: title)
                : .keepSession(id: session.id, title: title))
        }
        for project in input.projectsWithLegacySkills {
            items.append(.renameWorkspaceSkills(projectID: project.id, path: project.path))
        }
        return ProviderMigrationPlan(
            migrationID: input.migrationID, from: input.from, to: input.to, items: items
        )
    }

    /// The Gemini CLI's MCP servers, from its `settings.json` text.
    static func legacyGeminiMCPServers(fromSettings raw: String) -> [MCPCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return [] }
        return servers.keys.sorted().compactMap { name in
            guard let entry = servers[name] as? [String: Any] else { return nil }
            if let command = entry["command"] as? String {
                return MCPCandidate(
                    name: name, kind: .stdio, command: command,
                    arguments: entry["args"] as? [String] ?? [],
                    environment: entry["env"] as? [String: String] ?? [:]
                )
            }
            if let url = entry["httpUrl"] as? String {
                return MCPCandidate(name: name, kind: .streamableHTTP, url: url)
            }
            if let url = entry["url"] as? String {
                return MCPCandidate(name: name, kind: .sse, url: url)
            }
            return nil
        }
    }
}

extension ProviderMigrationPlan.Item {
    /// One line for the preview, naming the two providers of `plan`.
    func summary(in plan: ProviderMigrationPlan) -> String {
        let from = plan.from.descriptor.displayName
        let to = plan.to.descriptor.displayName
        let toFull = plan.to.descriptor.fullName
        let fromFull = plan.from.descriptor.fullName
        return switch self {
        case .installHooks:
            String(localized: "Install Uncoil's hooks for \(toFull), so its sessions report their status")
        case .carryMCPServer(let candidate):
            String(localized: "Copy the MCP server \(candidate.name) into \(toFull)'s MCP config")
        case .refuseMCPServer(let name, let reason):
            String(localized: "Not copied: MCP server \(name) — \(reason)")
        case .defaultProvider:
            String(localized: "Make \(to) the default agent")
        case .providerBehavior:
            String(localized: "Carry \(from)'s terminal settings over to \(to)")
        case .extraArguments(let arguments):
            String(localized: "Not copied — the flags differ; re-enter for \(to) if still wanted: \(arguments)")
        case .preset(_, let name):
            String(localized: "Session preset “\(name)” runs \(to)")
        case .launcherEntry:
            String(localized: "Replace \(from) with \(to) in the launcher")
        case .uncoilAutoAgent:
            String(localized: "Let Uncoil Auto reach \(to)")
        case .convertSession(_, let title):
            String(localized: "Convert session “\(title)” — its next launch starts a new \(to) conversation")
        case .keepSession(_, let title):
            String(localized: "Keep session “\(title)” on \(fromFull)")
        case .deferSession(_, let title):
            String(localized: "Session “\(title)” is running — close it, then run the migration again to convert it")
        case .renameWorkspaceSkills(_, let path):
            String(localized: "\(path)/.gemini/skills should be renamed to .agents/skills — a separate action")
        }
    }
}

// MARK: - Ledger

/// `provider-migrations.json`: what each applied migration changed, so it can
/// be undone item by item, and so it is never applied twice.
struct ProviderMigrationLedger: Codable, Equatable {
    static let fileName = "provider-migrations.json"

    struct Change: Codable, Equatable {
        /// The plan item's id.
        var item: String
        var before: JSONValue?
        var after: JSONValue?
    }

    struct Entry: Codable, Equatable {
        var migrationID: String
        var appliedAt: Date
        /// The `BackupService` snapshot taken first, relative to the data
        /// directory.
        var backupFile: String
        var changes: [Change]
        /// The MCP config write, so it can be rolled back through its own
        /// backup. `pendingContent` is cleared before it is stored.
        var mcpTransaction: ConfigurationTransaction?
        /// Whether the successor's hook file existed before Uncoil's hooks.
        var installedHooks: Bool
        var undoneAt: Date?

        var isActive: Bool { undoneAt == nil }
    }

    var schemaVersion = UncoilSchema.providerMigrations.currentVersion
    var entries: [Entry] = []

    func activeEntry(for migrationID: String) -> Entry? {
        entries.last { $0.migrationID == migrationID && $0.isActive }
    }

    var appliedMigrationIDs: Set<String> {
        Set(entries.filter(\.isActive).map(\.migrationID))
    }

    static func load(dataDirectory: URL) -> ProviderMigrationLedger {
        let url = dataDirectory.appendingPathComponent(fileName)
        guard let data = FileManager.default.contents(atPath: url.path) else { return ProviderMigrationLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ledger = try? decoder.decode(ProviderMigrationLedger.self, from: data),
              UncoilSchema.providerMigrations.canRead(version: ledger.schemaVersion)
        else { return ProviderMigrationLedger() }
        return ledger
    }

    func save(dataDirectory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(
            to: dataDirectory.appendingPathComponent(Self.fileName), options: .atomic
        )
    }
}
