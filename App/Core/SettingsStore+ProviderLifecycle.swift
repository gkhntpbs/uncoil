import Foundation

/// The lifecycle questions settings can answer: which providers a "new
/// session" choice offers, and which notices are due.
extension SettingsStore {
    /// Everything a lifecycle decision needs, from what settings knows.
    var providerDetection: ProviderDetection {
        var settingsReferences = Set(configuredPresets?.map(\.provider) ?? [])
        settingsReferences.insert(defaultProvider)
        settingsReferences.formUnion(launcher.order)
        return ProviderDetection(
            installed: installedProviders,
            namedAccounts: Set(accounts.filter { $0.directoryName != nil }.map(\.provider)),
            referencedBySessions: providersInSessions,
            referencedBySettings: settingsReferences,
            apiKeyAuthenticated: apiKeyProviders,
            appliedMigrations: appliedProviderMigrations
        )
    }

    /// The agents a new session may be started with, in the usual order.
    var offeredAgents: [AgentProvider] {
        ProviderOffering.offered(AgentProvider.agents, detection: providerDetection)
    }

    /// Agents plus the terminal (and Uncoil Auto), as a "new session" menu.
    var offeredSessionKinds: [AgentProvider] {
        ProviderOffering.offered(AgentProvider.sessionKinds, detection: providerDetection)
    }

    /// Installed and offered — what the launcher strip and Uncoil Auto reach.
    var offeredInstalledProviders: Set<AgentProvider> {
        let detection = providerDetection
        return installedProviders.filter { ProviderOffering.isOffered($0, detection: detection) }
    }

    func isOffered(_ provider: AgentProvider) -> Bool {
        ProviderOffering.isOffered(provider, detection: providerDetection)
    }

    /// The offered list for a picker, keeping the value it holds.
    func offeredAgents(keeping selection: AgentProvider?) -> [AgentProvider] {
        ProviderOffering.offered(AgentProvider.agents, detection: providerDetection, keeping: selection)
    }

    var providerNotices: [ProviderNotice] {
        ProviderNotice.notices(detection: providerDetection, dismissals: providerNoticeDismissals)
    }

    var pendingProviderMigrations: [AgentProvider] {
        ProviderNotice.pendingMigrations(detection: providerDetection)
    }

    func dismissProviderNotice(_ notice: ProviderNotice) {
        var next = providerNoticeDismissals
        next.dismiss(notice)
        providerNoticeDismissals = next
        save()
    }

    /// Reads, from each legacy provider's own config, whether it is set up
    /// with an API key — the accounts a retirement did not touch.
    func refreshAPIKeyProviders(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        var found: Set<AgentProvider> = []
        let gemini = GeminiAuthMode.read(settingsAt: home.appendingPathComponent(".gemini/settings.json"))
        if gemini == .apiKey || gemini == .vertexAI
            || !(environment["GEMINI_API_KEY"] ?? "").isEmpty
            || !(environment["GOOGLE_GENAI_USE_VERTEXAI"] ?? "").isEmpty {
            found.insert(.gemini)
        }
        if found != apiKeyProviders { apiKeyProviders = found }
    }
}

extension SettingsStore {
    /// Re-reads settings.json, after a restore wrote it underneath the store.
    func reloadFromDisk() {
        reloadSettingsFile()
    }
}
