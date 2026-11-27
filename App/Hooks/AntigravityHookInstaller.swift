import Foundation

/// Installs Uncoil's event hooks into Antigravity CLI's `~/.gemini/config/hooks.json`.
///
/// The counterpart of `HookInstaller` (Claude Code) and `HermesHookInstaller`,
/// with the same contract:
/// - a timestamped backup is written before every modification
/// - only Uncoil's own hook group is touched; every other group is carried
///   through at the JSON level
/// - installing twice is the same as installing once, and a hook that points
///   at a helper that has moved is repaired in place
/// - uninstalling after an install that was the only change restores the
///   original file byte for byte — or removes it, if there was none
///
/// Antigravity reads hooks from `hooks.json` only — entries placed in its
/// `settings.json` are documented as **not** loaded — and groups them under a
/// name of the hook's choosing:
/// `{"<hookName>": {"PreToolUse": [{"matcher": "…", "hooks": [{"type": "command", …}]}]}}`.
/// Uncoil's group is `uncoil`.
enum AntigravityHookInstaller {
    /// Antigravity's own event names. They are passed to the helper verbatim
    /// and mapped onto session status in `SessionStore.reduce`.
    static let managedEvents = [
        "SessionStart", "PreInvocation", "PreToolUse", "PostToolUse",
        "PostInvocation", "Stop",
    ]

    /// The documented events with no counterpart: none says "waiting for
    /// permission", so that state is never reported for an Antigravity
    /// session. Stated so nobody goes looking for it.
    static let unmappedUncoilEvents = ["Notification"]

    /// The hook group Uncoil owns inside `hooks.json`.
    static let groupName = "uncoil"
    static let providerArgument = AgentProvider.antigravity.rawValue
    static let helperName = HookInstaller.helperName

    typealias Status = HookInstaller.Status

    enum InstallerError: LocalizedError {
        case helperMissing
        case invalidJSON(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .helperMissing:
                "The uncoil-hook helper was not found in the app bundle."
            case .invalidJSON(let path):
                "\(path) is not valid JSON — the hooks cannot be installed until it is fixed by hand."
            case .writeFailed(let detail):
                "hooks.json could not be written: \(detail)"
            }
        }
    }

    // MARK: - Locations

    /// `~/.gemini/config/hooks.json`. The directory is shared with the legacy
    /// Gemini CLI's `~/.gemini/settings.json`, which this never touches.
    static func hooksURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/config/hooks.json")
    }

    /// Where the file's original bytes are kept between install and uninstall.
    static func originalURL(dataDirectory: URL = ProjectStore.defaultDirectory()) -> URL {
        dataDirectory.appendingPathComponent("config-backups/antigravity-hooks.original.json")
    }

    private static func backupDirectory(dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("config-backups", isDirectory: true)
    }

    // MARK: - Pure

    /// The command Antigravity runs for one event. Quoted throughout: the
    /// helper's path routinely contains spaces.
    static func command(helperPath: String, socketPath: String, event: String) -> String {
        "\"\(helperPath)\" \"\(socketPath)\" \"\(event)\" \"\(providerArgument)\""
    }

    /// Uncoil's group, as it should read for this helper.
    static func group(helperPath: String, socketPath: String) -> [String: Any] {
        var group: [String: Any] = [:]
        for event in managedEvents {
            var entry: [String: Any] = [
                "hooks": [[
                    "type": "command",
                    "command": command(helperPath: helperPath, socketPath: socketPath, event: event),
                    // Seconds. The helper returns in milliseconds and never
                    // blocks; the cap is for a wedged socket.
                    "timeout": 10,
                ]],
            ]
            if event == "PreToolUse" || event == "PostToolUse" {
                entry["matcher"] = "*"
            }
            group[event] = [entry]
        }
        return group
    }

    static func status(in root: [String: Any]) -> Status {
        guard let group = root[groupName] as? [String: Any] else { return .notInstalled }
        let missing = managedEvents.filter { event in
            let entries = group[event] as? [[String: Any]] ?? []
            return !entries.contains { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String)?.contains(helperName) == true
                }
            }
        }
        if missing.isEmpty { return .installed }
        if missing.count == managedEvents.count { return .notInstalled }
        return .partiallyInstalled(missing: missing)
    }

    static func staleCommands(in root: [String: Any], helperPath: String, socketPath: String) -> [String] {
        guard let group = root[groupName] as? [String: Any] else { return [] }
        return managedEvents.flatMap { event -> [String] in
            let expected = command(helperPath: helperPath, socketPath: socketPath, event: event)
            return (group[event] as? [[String: Any]] ?? []).flatMap { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).compactMap { hook in
                    guard let command = hook["command"] as? String,
                          command.contains(helperName), command != expected else { return nil }
                    return command
                }
            }
        }
    }

    // MARK: - File operations

    static func inspect(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> (status: Status, hasStaleCommands: Bool) {
        guard let root = try? load(hooksURL(home: home)) else { return (.notInstalled, false) }
        let stale = HookInstaller.helperURL.map {
            !staleCommands(in: root, helperPath: $0.path, socketPath: HookInstaller.socketPath).isEmpty
        } ?? false
        return (status(in: root), stale)
    }

    static func install() throws {
        guard let helper = HookInstaller.helperURL else { throw InstallerError.helperMissing }
        try install(helperPath: helper.path, socketPath: HookInstaller.socketPath)
    }

    /// Writes Uncoil's group. Idempotent: the group is replaced, never
    /// appended to, so a second install — or one over a stale path — leaves
    /// exactly one current group.
    static func install(
        helperPath: String,
        socketPath: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        dataDirectory: URL = ProjectStore.defaultDirectory()
    ) throws {
        let url = hooksURL(home: home)
        let existing = FileManager.default.contents(atPath: url.path)
        var root = try load(url)
        let desired = group(helperPath: helperPath, socketPath: socketPath)
        if let current = root[groupName] as? [String: Any],
           NSDictionary(dictionary: current).isEqual(to: desired) {
            return
        }
        try backup(url, dataDirectory: dataDirectory)
        // Remember what the file was before Uncoil first touched it, so an
        // uninstall can put it back exactly.
        let original = originalURL(dataDirectory: dataDirectory)
        if root[groupName] == nil, !FileManager.default.fileExists(atPath: original.path) {
            try FileManager.default.createDirectory(
                at: original.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let record: [String: Any] = existing.map {
                ["existed": true, "content": $0.base64EncodedString()]
            } ?? ["existed": false]
            try JSONSerialization.data(withJSONObject: record).write(to: original, options: .atomic)
        }
        root[groupName] = desired
        try write(root, to: url)
    }

    /// Re-points an existing group at this bundle's helper. A group the user
    /// removed stays removed.
    @discardableResult
    static func repairStalePaths() throws -> Int {
        guard let helper = HookInstaller.helperURL else { return 0 }
        let root = try load(hooksURL())
        let stale = staleCommands(in: root, helperPath: helper.path, socketPath: HookInstaller.socketPath)
        guard !stale.isEmpty else { return 0 }
        try install(helperPath: helper.path, socketPath: HookInstaller.socketPath)
        return stale.count
    }

    static func uninstall() throws {
        try uninstall(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Removes Uncoil's group. When nothing else changed since the install,
    /// the original bytes come back (or the file goes, if Uncoil created it).
    static func uninstall(
        home: URL,
        dataDirectory: URL = ProjectStore.defaultDirectory()
    ) throws {
        let url = hooksURL(home: home)
        var root = try load(url)
        let originalRecord = originalURL(dataDirectory: dataDirectory)
        defer { try? FileManager.default.removeItem(at: originalRecord) }
        guard root[groupName] != nil else { return }
        try backup(url, dataDirectory: dataDirectory)
        root.removeValue(forKey: groupName)

        if let data = FileManager.default.contents(atPath: originalRecord.path),
           let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let existed = record["existed"] as? Bool ?? true
            let originalBytes = (record["content"] as? String).flatMap { Data(base64Encoded: $0) }
            let originalRoot = originalBytes.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            } ?? [:]
            if NSDictionary(dictionary: root).isEqual(to: originalRoot) {
                if !existed {
                    try? FileManager.default.removeItem(at: url)
                } else if let originalBytes {
                    try originalBytes.write(to: url, options: .atomic)
                }
                return
            }
        }
        try write(root, to: url)
    }

    // MARK: - Internals

    private static func load(_ url: URL) throws -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: url.path), !data.isEmpty else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallerError.invalidJSON(url.path)
        }
        return object
    }

    private static func backup(_ url: URL, dataDirectory: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let directory = backupDirectory(dataDirectory: dataDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let destination = directory.appendingPathComponent(
            "antigravity-hooks-\(formatter.string(from: .now)).json"
        )
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: url, to: destination)
    }

    private static func write(_ root: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw InstallerError.invalidJSON(url.path)
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            throw InstallerError.writeFailed(error.localizedDescription)
        }
    }
}
