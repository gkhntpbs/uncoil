import Foundation

/// Where an alert on the Settings gear leads.
///
/// The gear's red badge counts agents with a CLI update waiting. A badge that
/// opens Settings at whatever page was last shown leaves the user to hunt for
/// its cause, so the click follows the badge to its source instead.
enum SettingsAttention {
    /// The pane to open for these pending updates: the agent's own page when
    /// there is exactly one, the agent list (which marks each one) otherwise,
    /// and nil — keep the last page — when nothing is waiting.
    static func pane(for pendingUpdates: [AgentProvider]) -> String? {
        switch pendingUpdates.count {
        case 0: nil
        case 1: SettingsView.Pane.agent(pendingUpdates[0]).id
        default: SettingsView.Pane.agents.id
        }
    }

    /// The same, with the usage reading's one-time folder approval counted.
    ///
    /// Updates keep the first claim on the click — they were there first and
    /// they each have a page — and an approval on its own opens General, where
    /// the usage troubleshooting list and its Fix button live. It is a setup
    /// problem, so it badges Settings rather than the Attention Center.
    static func pane(for pendingUpdates: [AgentProvider], usageTrustRequired: Bool) -> String? {
        if let pane = pane(for: pendingUpdates) { return pane }
        return usageTrustRequired ? SettingsView.Pane.general.id : nil
    }

    /// What the gear's badge counts.
    static func badgeCount(pendingUpdates: [AgentProvider], usageTrustRequired: Bool) -> Int {
        pendingUpdates.count + (usageTrustRequired ? 1 : 0)
    }

    /// The same, with pending provider migrations counted: a legacy agent
    /// the user relies on badges its own page (or the list, when updates or
    /// several migrations compete), where the migration button is.
    static func pane(
        for pendingUpdates: [AgentProvider],
        usageTrustRequired: Bool,
        pendingMigrations: [AgentProvider]
    ) -> String? {
        if let pane = pane(for: pendingUpdates) {
            return pendingMigrations.isEmpty ? pane : SettingsView.Pane.agents.id
        }
        if let pane = pane(for: pendingMigrations) { return pane }
        return usageTrustRequired ? SettingsView.Pane.general.id : nil
    }

    static func badgeCount(
        pendingUpdates: [AgentProvider],
        usageTrustRequired: Bool,
        pendingMigrations: [AgentProvider]
    ) -> Int {
        badgeCount(pendingUpdates: pendingUpdates, usageTrustRequired: usageTrustRequired)
            + pendingMigrations.count
    }
}
