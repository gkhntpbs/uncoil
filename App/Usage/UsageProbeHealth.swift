import Foundation

/// Whether the route Uncoil prefers for an account — the provider's own CLI —
/// is actually working, and if not, what is in the way.
///
/// Derived from the last refresh rather than probed separately: the probe
/// result always decides. It exists so that one fixable setup problem (the
/// CLI's one-time folder trust question) can be named and offered a button,
/// instead of surfacing as whatever the fallback route complained about.
enum UsageProbeHealth: Equatable {
    /// The CLI answered.
    case ok
    /// The CLI is not installed where Uncoil can find it.
    case cliMissing
    /// The CLI is waiting for a "trust this folder" answer for this account.
    case trustRequired(UsageKey)
    /// No login, or a rejected one.
    case notSignedIn
    /// The CLI failed and only the Keychain-backed route answered.
    case keychainOnly
    /// Not read yet, or failed for a reason none of the above describes.
    case unknown

    /// The diagnostic spelling, for the debug bundle.
    var code: String {
        switch self {
        case .ok: "ok"
        case .cliMissing: "cliMissing"
        case .trustRequired: "trustRequired"
        case .notSignedIn: "notSignedIn"
        case .keychainOnly: "keychainOnly"
        case .unknown: "unknown"
        }
    }

    var needsTrustFix: Bool {
        if case .trustRequired = self { return true }
        return false
    }

    static func evaluate(_ entry: UsageEntry, key: UsageKey) -> UsageProbeHealth {
        let trustFailed = entry.attempts.contains { $0.error?.kind == .workspaceTrustRequired }
            || entry.snapshot?.unavailable == .workspaceTrustRequired
        if trustFailed { return .trustRequired(key) }

        let preferred: UsageSource? = key.provider == .claude ? .claudeCLIProbe : nil
        if let preferred, let cli = entry.attempts.first(where: { $0.source == preferred }) {
            if cli.succeeded { return .ok }
            if cli.skipped { return .cliMissing }
            if entry.attempts.contains(where: \.succeeded) { return .keychainOnly }
        } else if entry.attempts.contains(where: \.succeeded) {
            return .ok
        }

        switch entry.snapshot?.unavailable {
        case .noCredentials, .credentialsRejected: return .notSignedIn
        default: return .unknown
        }
    }

    /// The one-line state the onboarding Accounts step and the troubleshooting
    /// list show beside an account.
    func readingLabel(isRefreshing: Bool) -> String {
        if isRefreshing, !needsTrustFix { return String(localized: "Checking…") }
        switch self {
        case .ok: return String(localized: "Ready")
        case .cliMissing: return String(localized: "CLI not found")
        case .trustRequired: return String(localized: "Needs one-time approval")
        case .notSignedIn: return String(localized: "Not signed in")
        case .keychainOnly: return String(localized: "Read through the Keychain")
        case .unknown: return String(localized: "Not checked yet")
        }
    }
}

// MARK: - Claude's own record (read-only)

/// Reads — never writes — whether Claude Code has recorded the trust answer
/// for a folder.
///
/// Only a hint. The file is large, undocumented and rewritten by every running
/// `claude`, so Uncoil does not depend on its shape and never edits it; the
/// probe's own result is what decides whether the Fix is offered.
enum ClaudeConfigPeek {
    /// `.claude.json` for an account: inside its `CLAUDE_CONFIG_DIR` for an
    /// isolated profile, in the home folder for the default one.
    static func configFile(configDirectory: URL?, home: URL) -> URL {
        if let configDirectory {
            return configDirectory.appendingPathComponent(".claude.json")
        }
        return home.appendingPathComponent(".claude.json")
    }

    /// `projects[<folder>].hasTrustDialogAccepted`, or nil when the file says
    /// nothing about the folder.
    static func trustAccepted(inConfig data: Data, probeDirectory: URL) -> Bool? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let projects = json.objectValue?["projects"]?.objectValue else { return nil }
        for path in candidatePaths(probeDirectory) {
            if let project = projects[path]?.objectValue {
                return project["hasTrustDialogAccepted"]?.boolValue ?? false
            }
        }
        return nil
    }

    static func trustAccepted(configDirectory: URL?, home: URL, probeDirectory: URL) -> Bool? {
        let url = configFile(configDirectory: configDirectory, home: home)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return trustAccepted(inConfig: data, probeDirectory: probeDirectory)
    }

    /// The spellings the CLI may have recorded the folder under.
    private static func candidatePaths(_ directory: URL) -> [String] {
        var paths: [String] = []
        for path in [directory.path, directory.standardizedFileURL.path, directory.resolvingSymlinksInPath().path] {
            let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            if !paths.contains(trimmed) { paths.append(trimmed) }
        }
        return paths
    }
}

// MARK: - The Fix

/// The one-click way out of `.trustRequired`.
///
/// First it simply reads again — the user may already have answered the
/// question in a terminal. If the CLI still stops on it, the user answers it
/// themselves in a small terminal running `claude` in the probe folder under
/// the account's own config directory, which makes the CLI write its own
/// record. Uncoil never writes that record for it.
enum UsageTrustRepair {
    enum Step: Equatable {
        /// Usage reads again; nothing more to do.
        case resolved
        /// Still blocked: open the terminal.
        case openTerminal
    }

    /// The instruction shown above the terminal.
    static var instruction: String {
        String(localized: "Choose \"Yes, I trust this folder\", then type /exit.")
    }

    static func isOffered(for entry: UsageEntry, key: UsageKey) -> Bool {
        UsageProbeHealth.evaluate(entry, key: key).needsTrustFix
    }

    static func nextStep(after health: UsageProbeHealth) -> Step {
        health.needsTrustFix ? .openTerminal : .resolved
    }

    /// Reads once more, then says whether the terminal is still needed.
    @MainActor
    static func reprobe(
        store: UsageStore, key: UsageKey, account: UsageAccountContext
    ) async -> Step {
        // The trust fixture is a picture of the blocked state; reading for
        // real would replace it with whatever this Mac's CLI says.
        if LaunchConfig.shared.usageFixtureTrust { return .openTerminal }
        let entry = await store.refresh(key: key, account: account, userInitiated: true)
        return nextStep(after: UsageProbeHealth.evaluate(entry, key: key))
    }

    /// The same thing as a command to paste into any terminal.
    static func command(probeDirectory: URL, configDirectory: URL?) -> String {
        var parts = ["cd \(shellQuoted(probeDirectory.path))", "&&"]
        if let configDirectory {
            parts.append("CLAUDE_CONFIG_DIR=\(shellQuoted(configDirectory.path))")
        }
        parts.append("claude")
        return parts.joined(separator: " ")
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
