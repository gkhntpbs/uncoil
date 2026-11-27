import Foundation

/// The theme side of the bridge: what `ThemeStore` does, as a protocol, so the
/// bridge can be tested without writing the user's real `theme.json`.
@MainActor
protocol InterfaceThemeTarget: AnyObject {
    var palette: ThemePalette { get }
    var appearance: ThemeAppearance { get }
    func applyInterfaceTheme(_ section: InterfaceThemeSection)
}

extension ThemeStore: InterfaceThemeTarget {}

/// Anything that can be read into, and written from, `InterfaceSettings`.
@MainActor
protocol InterfaceSettingsApplying {
    func capture() -> InterfaceSettings
    @discardableResult
    func apply(_ settings: InterfaceSettings) -> InterfaceApplyReport
}

/// What applying left undone, for the user to read.
struct InterfaceApplyReport: Equatable {
    /// Quick-launch entries for agents that are not installed on this Mac.
    var skippedLauncherEntries: [AgentProvider] = []

    var isEmpty: Bool { skippedLauncherEntries.isEmpty }
}

/// Reads and writes interface settings through the stores that own them.
///
/// Never around them: every write goes through the store's own setter, so the
/// mirrors those setters keep — `AttentionMotion.shared`, the live terminals'
/// Option key, the link opener — stay in step with what was applied. Only the
/// sections a value carries are touched.
@MainActor
struct InterfaceSettingsBridge: InterfaceSettingsApplying {
    /// The two `@AppStorage` keys the sidebar reads.
    static let sidebarVisibleKey = "sidebarVisible"
    static let sidebarWidthKey = "sidebarWidth"

    let settings: SettingsStore
    let theme: InterfaceThemeTarget
    var defaults: UserDefaults = .standard

    func capture() -> InterfaceSettings {
        let behaviors = settings.providerBehaviors.compactMapValues(\.shiftEnterNewline)
            .filter { AgentProvider(rawValue: $0.key)?.isAgent == true }
        return InterfaceSettings(
            theme: InterfaceThemeSection(appearance: theme.appearance, palette: theme.palette),
            attention: settings.attention,
            notifications: settings.notifications,
            menuBar: settings.menuBar,
            sidebar: InterfaceSidebarSection(
                sessionLimit: settings.sidebarSessionLimit,
                visible: defaults.object(forKey: Self.sidebarVisibleKey) as? Bool ?? true,
                width: (defaults.object(forKey: Self.sidebarWidthKey) as? Double
                    ?? InterfaceSidebarSection.defaultWidth)
                    .clamped(to: InterfaceSidebarSection.widthRange)
            ),
            launcher: settings.launcher,
            terminal: InterfaceTerminalSection(
                optionAsMetaKey: settings.optionAsMetaKey,
                imagePasteMode: settings.imagePasteMode,
                links: InterfaceTerminalLinksSection(settings.terminalLinks),
                shiftEnterNewline: behaviors
            ),
            usageDisplay: InterfaceUsageDisplaySection(
                warningsEnabled: settings.usageWarningsEnabled,
                warningThreshold: settings.usageWarningThreshold
            ),
            shortcuts: InterfaceShortcutsSection(commandPalette: settings.commandPaletteHotkey)
        )
    }

    @discardableResult
    func apply(_ value: InterfaceSettings) -> InterfaceApplyReport {
        var report = InterfaceApplyReport()
        if let section = value.theme {
            theme.applyInterfaceTheme(section)
        }
        if let sidebar = value.sidebar {
            defaults.set(sidebar.visible, forKey: Self.sidebarVisibleKey)
            defaults.set(sidebar.width, forKey: Self.sidebarWidthKey)
        }
        settings.performBatch {
            if let attention = value.attention {
                settings.setAttention(attention)
            }
            if let notifications = value.notifications {
                // The user's per-project entries stay: they are about their
                // projects, and a preset never carries them.
                var next = notifications
                next.perProject = settings.notifications.perProject
                if next != settings.notifications {
                    settings.notifications = next
                    settings.save()
                }
            }
            if let menuBar = value.menuBar, menuBar != settings.menuBar {
                settings.menuBar = menuBar
                settings.save()
            }
            if let sidebar = value.sidebar {
                settings.setSidebarSessionLimit(sidebar.sessionLimit)
            }
            if let launcher = value.launcher {
                report.skippedLauncherEntries = applyLauncher(launcher)
            }
            if let terminal = value.terminal {
                applyTerminal(terminal)
            }
            if let usage = value.usageDisplay {
                settings.setUsageWarningsEnabled(usage.warningsEnabled)
                settings.setUsageWarningThreshold(usage.warningThreshold)
            }
            if let shortcuts = value.shortcuts, shortcuts.commandPalette.isTextSafe {
                settings.setCommandPaletteHotkey(shortcuts.commandPalette)
            }
        }
        return report
    }

    /// Entries for agents this Mac does not have are left out: a button for a
    /// CLI that is not installed can only fail. When that would leave nothing,
    /// the strip the user has now is kept.
    private func applyLauncher(_ launcher: LauncherPrefs) -> [AgentProvider] {
        let installed = settings.installedProviders
        var seen = Set<AgentProvider>()
        let unique = launcher.order.filter { seen.insert($0).inserted }
        let usable = unique.filter { !$0.isAgent || installed.contains($0) }
        let skipped = unique.filter { !usable.contains($0) }
        if unique.isEmpty {
            settings.restoreLauncherOrder([])
        } else if usable.count >= LauncherPrefs.minimumItems {
            settings.restoreLauncherOrder(usable)
        }
        return skipped
    }

    private func applyTerminal(_ terminal: InterfaceTerminalSection) {
        if terminal.optionAsMetaKey != settings.optionAsMetaKey {
            settings.setOptionAsMetaKey(terminal.optionAsMetaKey)
        }
        settings.setImagePasteMode(terminal.imagePasteMode)
        let links = terminal.links.applied(to: settings.terminalLinks)
        if links != settings.terminalLinks {
            settings.terminalLinks = links
            settings.save()
        }
        // Only the newline switch; the working mode in the same record is not
        // a preset's to change.
        var behaviors = settings.providerBehaviors
        for provider in AgentProvider.agents {
            var behavior = behaviors[provider.rawValue] ?? ProviderBehavior()
            behavior.shiftEnterNewline = terminal.shiftEnterNewline[provider.rawValue]
            if behavior.shiftEnterNewline == nil, behavior.workingMode == nil {
                behaviors[provider.rawValue] = nil
            } else {
                behaviors[provider.rawValue] = behavior
            }
        }
        if behaviors != settings.providerBehaviors {
            settings.providerBehaviors = behaviors
            settings.save()
        }
    }
}
