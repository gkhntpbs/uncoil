import Foundation

// MARK: - Lifecycle

/// Where an agent CLI is in its own life.
///
/// CLIs get renamed and retired — the Gemini CLI stopped serving consumer
/// accounts on 18 June 2026 and Antigravity CLI replaced it. Stated as data on
/// the descriptor so the next rename is a new row, not a hunt through every
/// screen for `.gemini`: which providers a picker offers, which banner is
/// shown and what a migration would change are all derived from this.
struct ProviderLifecycle: Equatable, Sendable {
    enum Stage: String, Equatable, Sendable, Codable {
        /// Offered and recommended.
        case current
        /// Still works for some accounts; offered only where it is already
        /// configured, and pointed at its successor.
        case legacy
        /// No longer works at all. Existing sessions stay readable.
        case retired
    }

    var stage: Stage
    /// What replaces it, when something does.
    var successor: AgentProvider?
    /// The day the change took effect.
    var effectiveDate: DateComponents?
    /// Who it still works for, in a sentence — localized.
    var stillWorksFor: String?
    /// The short qualifier shown next to the name in lists — localized.
    var qualifier: String?
    var learnMoreURL: URL?
    /// Names the Uncoil-side migration to the successor, and keys a notice's
    /// dismissal. Versioned: a second, different migration gets a new id and
    /// is offered again.
    var migrationID: String?

    static let current = ProviderLifecycle(stage: .current)

    /// The Gemini CLI, as of Google's "Transitioning Gemini CLI to Antigravity
    /// CLI" (19 May 2026): consumer tiers stopped on 18 June 2026; paid API
    /// keys and Code Assist Standard/Enterprise keep working.
    ///
    /// A computed property rather than a constant so the localized strings
    /// follow the interface language at the moment they are read.
    static var geminiCLI: ProviderLifecycle {
        ProviderLifecycle(
            stage: .legacy,
            successor: .antigravity,
            effectiveDate: DateComponents(year: 2026, month: 6, day: 18),
            stillWorksFor: String(localized: "Gemini CLI still works with paid Gemini API keys and Code Assist Standard or Enterprise."),
            qualifier: String(localized: "API key only"),
            learnMoreURL: URL(string: "https://antigravity.google/docs"),
            migrationID: ProviderMigrationID.geminiToAntigravity
        )
    }

    var isCurrent: Bool { stage == .current }

    /// The date the change took effect, for display.
    var effectiveDay: Date? {
        effectiveDate.flatMap { Calendar(identifier: .gregorian).date(from: $0) }
    }
}

enum ProviderMigrationID {
    static let geminiToAntigravity = "gemini-to-antigravity.v1"
}

extension AgentDescriptor {
    /// "Gemini CLI — API key only" for a legacy provider, the plain full name
    /// otherwise.
    var lifecycleName: String {
        guard !lifecycle.isCurrent, let qualifier = lifecycle.qualifier else { return fullName }
        return "\(fullName) — \(qualifier)"
    }
}

// MARK: - Detection

/// What is known about how each provider is set up on this Mac — the inputs
/// to every lifecycle decision, gathered in one value so the decisions stay
/// pure and testable.
struct ProviderDetection: Equatable, Sendable {
    /// Providers whose binary was found.
    var installed: Set<AgentProvider> = []
    /// Providers with an account profile the user created (not the implicit
    /// default every provider has).
    var namedAccounts: Set<AgentProvider> = []
    /// Providers at least one session record runs.
    var referencedBySessions: Set<AgentProvider> = []
    /// Providers named by a session preset, the default-provider setting or
    /// the launcher strip.
    var referencedBySettings: Set<AgentProvider> = []
    /// Providers set up with an API key or Vertex rather than a consumer
    /// login — for Gemini, the accounts the retirement did not touch.
    var apiKeyAuthenticated: Set<AgentProvider> = []
    /// Migrations already applied (and not undone), by id.
    var appliedMigrations: Set<String> = []

    /// Whether the user has actually set this provider up, as opposed to
    /// merely having a binary on the PATH.
    func isConfigured(_ provider: AgentProvider) -> Bool {
        guard installed.contains(provider) else { return false }
        return namedAccounts.contains(provider)
            || referencedBySessions.contains(provider)
            || referencedBySettings.contains(provider)
            || apiKeyAuthenticated.contains(provider)
    }

    /// Whether anything of the user's refers to it, installed or not.
    func isReferenced(_ provider: AgentProvider) -> Bool {
        referencedBySessions.contains(provider) || referencedBySettings.contains(provider)
    }
}

// MARK: - Offering

/// Which providers a "new session" choice offers.
///
/// `AgentProvider.agents` stays the complete list — decoders, tests and the
/// control plane depend on it. A chooser asks this instead: a current provider
/// is always offered, a legacy one only where the user has configured it, and
/// a retired one never. Existing sessions are not choosers; they launch
/// whatever they were.
enum ProviderOffering {
    static func isOffered(_ provider: AgentProvider, detection: ProviderDetection) -> Bool {
        switch provider.descriptor.lifecycle.stage {
        case .current: true
        case .legacy: detection.isConfigured(provider)
        case .retired: false
        }
    }

    static func offered(
        _ candidates: [AgentProvider] = AgentProvider.sessionKinds,
        detection: ProviderDetection
    ) -> [AgentProvider] {
        candidates.filter { isOffered($0, detection: detection) }
    }

    /// The offered list, keeping `selection` in it even when it would be
    /// hidden — a picker must show the value it holds.
    static func offered(
        _ candidates: [AgentProvider],
        detection: ProviderDetection,
        keeping selection: AgentProvider?
    ) -> [AgentProvider] {
        candidates.filter { isOffered($0, detection: detection) || $0 == selection }
    }
}

// MARK: - Notices

/// Dismissed lifecycle notices, keyed by migration id. Persisted in settings.
struct ProviderNoticeDismissals: Codable, Equatable, Sendable {
    struct Record: Codable, Equatable, Sendable {
        /// Whether the successor was installed when the notice was dismissed.
        /// A dismissal made before it was installed is offered once more
        /// after it is.
        var successorInstalled: Bool
        /// Dismissed for good — the API-key variant, which has nothing left
        /// to say.
        var permanent: Bool = false
    }

    var records: [String: Record] = [:]

    func record(for migrationID: String) -> Record? { records[migrationID] }

    mutating func dismiss(_ notice: ProviderNotice) {
        records[notice.migrationID] = Record(
            successorInstalled: notice.successorInstalled,
            permanent: notice.kind == .stillWorks
        )
    }
}

/// One thing worth telling the user about a provider's lifecycle.
struct ProviderNotice: Equatable, Identifiable, Sendable {
    enum Kind: String, Equatable, Sendable {
        /// The provider is legacy and the user relies on it.
        case legacy
        /// The successor has since been installed: migrate Uncoil's setup?
        case successorInstalled
        /// The user's own setup is one the change did not touch.
        case stillWorks
    }

    var provider: AgentProvider
    var successor: AgentProvider?
    var migrationID: String
    var kind: Kind
    var successorInstalled: Bool

    var id: String { "\(migrationID).\(kind.rawValue)" }

    /// Whether the banner offers "Review migration".
    var offersMigration: Bool { successor != nil }

    var title: String {
        let name = provider.descriptor.fullName
        switch kind {
        case .legacy:
            return String(localized: "\(name) is now legacy")
        case .successorInstalled:
            let successorName = successor?.descriptor.fullName ?? ""
            return String(localized: "\(successorName) is installed")
        case .stillWorks:
            return String(localized: "\(name) keeps working for you")
        }
    }

    var message: String {
        let lifecycle = provider.descriptor.lifecycle
        let successorName = successor?.descriptor.fullName ?? ""
        switch kind {
        case .legacy:
            if provider == .gemini {
                return String(localized: "Gemini CLI no longer serves Google AI Pro/Ultra and free accounts. Antigravity CLI replaces it.")
            }
            return String(localized: "\(provider.descriptor.fullName) is being replaced by \(successorName).")
        case .successorInstalled:
            return String(localized: "\(successorName) is installed — migrate Uncoil's setup?")
        case .stillWorks:
            let works = lifecycle.stillWorksFor ?? ""
            return String(localized: "Your setup uses an API key, so nothing is broken. \(works)")
        }
    }

    /// The notices to show, given what is installed and what was dismissed.
    ///
    /// Pure. Nothing is shown to a user who never configured the legacy
    /// provider; an applied migration ends the conversation; a dismissal
    /// sticks per migration id, except that it returns once when the
    /// successor becomes installed afterwards.
    static func notices(
        for providers: [AgentProvider] = AgentProvider.agents,
        detection: ProviderDetection,
        dismissals: ProviderNoticeDismissals
    ) -> [ProviderNotice] {
        providers.compactMap { provider in
            let lifecycle = provider.descriptor.lifecycle
            guard lifecycle.stage != .current,
                  let migrationID = lifecycle.migrationID,
                  detection.isConfigured(provider) || detection.referencedBySessions.contains(provider),
                  !detection.appliedMigrations.contains(migrationID)
            else { return nil }
            let successorInstalled = lifecycle.successor.map(detection.installed.contains) ?? false
            let apiKey = detection.apiKeyAuthenticated.contains(provider)
            let kind: Kind = apiKey ? .stillWorks : .legacy
            if let record = dismissals.record(for: migrationID) {
                if record.permanent { return nil }
                // Re-offered exactly once: dismissed before the successor was
                // there, and it is there now.
                guard !record.successorInstalled, successorInstalled else { return nil }
                return ProviderNotice(
                    provider: provider,
                    successor: lifecycle.successor,
                    migrationID: migrationID,
                    kind: .successorInstalled,
                    successorInstalled: true
                )
            }
            return ProviderNotice(
                provider: provider,
                successor: lifecycle.successor,
                migrationID: migrationID,
                kind: kind,
                successorInstalled: successorInstalled
            )
        }
    }

    /// Whether a migration is still pending — what badges the Agents pane.
    /// Independent of dismissal: hiding the banner does not do the migration.
    static func pendingMigrations(
        for providers: [AgentProvider] = AgentProvider.agents,
        detection: ProviderDetection
    ) -> [AgentProvider] {
        providers.filter { provider in
            let lifecycle = provider.descriptor.lifecycle
            guard lifecycle.stage != .current, let id = lifecycle.migrationID,
                  lifecycle.successor != nil else { return false }
            return detection.isConfigured(provider)
                && !detection.apiKeyAuthenticated.contains(provider)
                && !detection.appliedMigrations.contains(id)
        }
    }
}
