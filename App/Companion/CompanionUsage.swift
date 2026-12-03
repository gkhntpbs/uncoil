import Foundation

/// Turning the usage layer's cache into what a paired device is told.
///
/// Pure: the entries, a way to name an account, and the redaction switch go
/// in; a report comes out. Nothing from `UsageIdentity` leaves the Mac but the
/// plan — no email, no organisation — and with "Redact details" on, not even
/// the plan or the account's name. Errors and provenance stay home too: the
/// device gets a short reason code, never the text a provider sent.
enum CompanionUsageMapper {
    /// Providers in the order a reader expects them; any other after these.
    static let providerOrder: [AgentProvider] = [.claude, .codex, .antigravity, .gemini]

    /// At most this many windows per account. A provider that lists a quota
    /// per model would otherwise fill a watch screen with one account.
    static let maxWindows = 4

    /// - Parameters:
    ///   - canonical: maps the provider-default key (`accountID == nil`) to
    ///     the account it stands for, so the same account read both ways is
    ///     reported once — the newer reading wins.
    ///   - accountName: the account's name in Uncoil's account list, or nil
    ///     when the provider has only its default account.
    static func report(
        entries: [UsageKey: UsageEntry],
        canonical: (UsageKey) -> UsageKey = { $0 },
        accountName: (UsageKey) -> String?,
        redact: Bool,
        now: Date
    ) -> CompanionUsageReport {
        var chosen: [UsageKey: UsageSnapshot] = [:]
        for (key, entry) in entries {
            guard let snapshot = entry.snapshot, key.provider.isAgent else { continue }
            let canonicalKey = canonical(key)
            if let existing = chosen[canonicalKey], existing.updatedAt >= snapshot.updatedAt { continue }
            chosen[canonicalKey] = snapshot
        }
        let accounts = chosen.map { key, snapshot in
            account(key: key, snapshot: snapshot, name: redact ? nil : clean(accountName(key)), redact: redact)
        }
        .sorted { lhs, rhs in
            let left = order(lhs.provider), right = order(rhs.provider)
            if left != right { return left < right }
            let leftName = lhs.accountName ?? "", rightName = rhs.accountName ?? ""
            return leftName == rightName ? lhs.id < rhs.id : leftName.localizedStandardCompare(rightName) == .orderedAscending
        }
        return CompanionUsageReport(generatedAt: now, accounts: accounts)
    }

    static func account(key: UsageKey, snapshot: UsageSnapshot, name: String?, redact: Bool) -> CompanionUsageAccount {
        var windows: [CompanionUsageWindow] = []
        if let primary = snapshot.primaryWindow { windows.append(window(primary, kind: .session)) }
        if let secondary = snapshot.secondaryWindow { windows.append(window(secondary, kind: .weekly)) }
        windows += snapshot.extraWindows.map { window($0, kind: .other) }
        return CompanionUsageAccount(
            id: accountID(key),
            provider: key.provider.rawValue,
            providerName: key.provider.displayName,
            accountName: name,
            plan: redact ? nil : clean(snapshot.identity?.plan),
            windows: Array(windows.prefix(maxWindows)),
            limitReached: snapshot.limitReached,
            stale: snapshot.stale,
            updatedAt: snapshot.updatedAt,
            unavailable: snapshot.unavailable.map(reason),
            bestEffort: snapshot.source.isBestEffort
        )
    }

    /// The provider-default key (`accountID == nil`) stands for the account
    /// with no directory of its own, when there is one; any other key is
    /// itself.
    static func canonical(_ key: UsageKey, accounts: [AccountProfile]) -> UsageKey {
        guard key.accountID == nil,
              let profile = accounts.first(where: { $0.provider == key.provider && $0.directoryName == nil })
        else { return key }
        return UsageKey(provider: key.provider, accountID: profile.id)
    }

    /// The account's id in a report — stable across reads, and what both the
    /// Mac's "send to devices" list and the watch's own layout key on.
    static func accountID(_ key: UsageKey) -> String {
        "\(key.provider.rawValue).\(key.accountID?.uuidString ?? "default")"
    }

    /// The report with the accounts the Mac keeps to itself taken out. Applied
    /// to everything a device is sent — `GET /v1/usage` and the `usage`
    /// event — so a hidden account never leaves the Mac.
    static func filtered(_ report: CompanionUsageReport, hiding hidden: Set<String>) -> CompanionUsageReport {
        guard !hidden.isEmpty else { return report }
        return CompanionUsageReport(
            generatedAt: report.generatedAt,
            accounts: report.accounts.filter { !hidden.contains($0.id) }
        )
    }

    static func window(_ window: UsageWindow, kind: CompanionUsageWindowKind) -> CompanionUsageWindow {
        CompanionUsageWindow(
            kind: kind,
            title: clean(window.title) ?? window.title,
            usedPercent: window.usedPercent,
            resetsAt: window.resetsAt,
            resetNote: clean(window.resetNote)
        )
    }

    static func reason(_ reason: UsageUnavailability) -> CompanionUsageUnavailable {
        switch reason {
        case .noCredentials: .notSignedIn
        case .credentialsRejected: .signInAgain
        case .planReportsNoQuota: .noLimits
        case .accountTierUnsupported, .authenticationTypeUnsupported, .providerUnsupported: .notReported
        case .allStrategiesFailed: .unreadable
        case .workspaceTrustRequired: .needsApproval
        }
    }

    private static func order(_ provider: String) -> Int {
        providerOrder.firstIndex { $0.rawValue == provider } ?? providerOrder.count
    }

    /// One bounded line, the same rule event names follow.
    private static func clean(_ value: String?) -> String? {
        guard let line = CompanionEventMapper.clean(value) else { return nil }
        return line.count > 40 ? String(line.prefix(39)) + "…" : line
    }
}

/// One row of Settings › Watch & iPhone › Usage on Devices: an account the
/// Mac could send, whether or not it has been read yet.
struct CompanionUsageAccountOption: Identifiable, Equatable {
    let id: String
    let provider: AgentProvider
    /// The account's name in Uncoil, or nil for a provider's default login
    /// that has no profile of its own.
    let accountName: String?

    var title: String {
        accountName.map { "\(provider.displayName) · \($0)" } ?? provider.displayName
    }

    /// Every account the usage layer knows of: each agent provider that is
    /// installed, has an account in Uncoil, or has been read — with its
    /// accounts, plus its default login when no account stands for it (the
    /// same set `POST /v1/usage/refresh` reads). Ordered like a report.
    ///
    /// - Parameter reported: usage keys already read, mapped through the same
    ///   `canonical` the report uses, so a reading of the default login lands
    ///   on the account that stands for it.
    static func all(
        installed: Set<AgentProvider>,
        accounts: [AccountProfile],
        reported: [UsageKey]
    ) -> [CompanionUsageAccountOption] {
        let reportedProviders = Set(reported.map(\.provider))
        var options: [CompanionUsageAccountOption] = []
        let providers = CompanionUsageMapper.providerOrder
            + AgentProvider.agents.filter { !CompanionUsageMapper.providerOrder.contains($0) }
        for provider in providers where provider.isAgent {
            let profiles = accounts.filter { $0.provider == provider }
            guard installed.contains(provider) || !profiles.isEmpty || reportedProviders.contains(provider) else { continue }
            var keys: [(UsageKey, String?)] = []
            if !profiles.contains(where: { $0.directoryName == nil }) {
                keys.append((UsageKey(provider: provider, accountID: nil), nil))
            }
            keys += profiles.map { (UsageKey(provider: provider, accountID: $0.id), $0.displayName) }
            // Read once under an account that is gone from the list: still
            // shown, so it can be hidden.
            for key in reported where key.provider == provider && !keys.contains(where: { $0.0 == key }) {
                keys.append((key, String(localized: "Removed account")))
            }
            // A bare provider name is clear alone; beside its other accounts
            // the default login needs a name too.
            if keys.count > 1, let index = keys.firstIndex(where: { $0.0.accountID == nil }) {
                keys[index].1 = String(localized: "Default")
            }
            options += keys.map {
                CompanionUsageAccountOption(id: CompanionUsageMapper.accountID($0.0), provider: provider, accountName: $0.1)
            }
        }
        return options
    }
}

/// When a changed usage report may go out on the event streams.
///
/// Usage changes in bursts — the quota monitor refreshes every account one
/// after another — and a watch on battery does not need each step. A report
/// identical to the last one sent is dropped; a different one goes out at once
/// if the last went out at least `interval` ago, or else when that interval is
/// up (the caller schedules the retry, and the latest report is what is sent).
struct CompanionUsageThrottle: Equatable {
    enum Decision: Equatable {
        case send
        /// Not yet: offer it again after this many seconds.
        case wait(TimeInterval)
        /// Nothing changed since the last report sent.
        case skip
    }

    var interval: TimeInterval
    private(set) var lastSent: Data?
    private(set) var lastSentAt: Date?

    init(interval: TimeInterval) {
        self.interval = interval
    }

    /// `content` is the report without its timestamp, so the same figures
    /// read twice compare equal.
    func decide(_ content: Data, now: Date) -> Decision {
        if content == lastSent { return .skip }
        if let lastSentAt {
            let elapsed = now.timeIntervalSince(lastSentAt)
            if elapsed >= 0, elapsed < interval { return .wait(interval - elapsed) }
        }
        return .send
    }

    mutating func sent(_ content: Data, at now: Date) {
        lastSent = content
        lastSentAt = now
    }

    /// Forget what was sent — a fresh bridge run, or redaction turned on, so
    /// the next report goes out even if it looks the same.
    mutating func reset() {
        lastSent = nil
        lastSentAt = nil
    }
}

extension CompanionEventMapper {
    /// Sessions with a finished turn nobody has looked at yet, sorted.
    static func unseenDone(_ ledger: AttentionLedger) -> [String] {
        ledger.entries.keys
            .filter { ledger.unread($0) == .turnDone }
            .map(\.uuidString)
            .sorted()
    }
}
