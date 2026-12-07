import Foundation

// MARK: - Sections

/// One group of interface settings a preset can carry.
///
/// "Interface" on purpose: Uncoil already has *session* presets
/// (`SessionPreset`, `presets.json`) — roles a child session may take — and
/// Blueprints. An interface preset is neither; it is how the app looks,
/// moves and interrupts.
enum InterfaceSection: String, CaseIterable, Codable, Identifiable {
    case theme
    case attention
    case notifications
    case menuBar
    case sidebar
    case launcher
    case terminal
    case usageDisplay
    case shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .theme: String(localized: "Theme")
        case .attention: String(localized: "Attention")
        case .notifications: String(localized: "Notifications")
        case .menuBar: String(localized: "Menu Bar")
        case .sidebar: String(localized: "Sidebar")
        case .launcher: String(localized: "Quick Launch")
        case .terminal: String(localized: "Terminal")
        case .usageDisplay: String(localized: "Usage warnings")
        case .shortcuts: String(localized: "Shortcuts")
        }
    }
}

/// Dark, light or system, and — for light and dark — the palette itself.
///
/// Following the Mac has no palette of its own: `ThemeStore` swaps between the
/// shipped light and dark presets as the system changes, so a custom palette
/// next to `system` would be thrown away on the next appearance change.
struct InterfaceThemeSection: Equatable {
    var appearance: ThemeAppearance = .system
    var palette: ThemePalette?

    init(appearance: ThemeAppearance = .system, palette: ThemePalette? = nil) {
        self.appearance = appearance
        self.palette = appearance == .system ? nil : palette
    }
}

extension InterfaceThemeSection: Codable {
    private enum CodingKeys: String, CodingKey { case appearance, palette }
    private enum PaletteKeys: String, CodingKey { case isLight, colors }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = (try? c.decodeIfPresent(ThemeAppearance.self, forKey: .appearance)) ?? .system
        palette = nil
        guard appearance != .system,
              let nested = try? c.nestedContainer(keyedBy: PaletteKeys.self, forKey: .palette)
        else { return }
        let isLight = (try? nested.decodeIfPresent(Bool.self, forKey: .isLight)) ?? (appearance == .light)
        let colors = (try? nested.decodeIfPresent([String: String].self, forKey: .colors)) ?? [:]
        palette = ThemePalette.fromInterfaceColors(colors, isLight: isLight)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appearance, forKey: .appearance)
        guard appearance != .system, let palette else { return }
        var nested = c.nestedContainer(keyedBy: PaletteKeys.self, forKey: .palette)
        try nested.encode(palette.isLight, forKey: .isLight)
        try nested.encode(palette.interfaceColors, forKey: .colors)
    }
}

extension ThemePalette {
    /// Every colour slot a palette has, by its `theme.json` name. Read off the
    /// light preset, which sets every optional brand mark, so a slot added
    /// later is picked up without touching this list.
    static let interfaceColorTokens: [String] = {
        guard let data = try? JSONEncoder().encode(ThemePalette.light),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return object.keys.filter { $0 != "version" && $0 != "isLight" }.sorted()
    }()

    /// The palette's colours as `#RRGGBB`, the form a preset file carries.
    var interfaceColors: [String: String] {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var colors: [String: String] = [:]
        for token in Self.interfaceColorTokens {
            guard let number = object[token] as? NSNumber else { continue }
            colors[token] = String(format: "#%06X", number.uint32Value & 0xFFFFFF)
        }
        return colors
    }

    /// A palette from a preset's colours, laid over the shipped preset of the
    /// same mode so a slot the file does not mention keeps a sensible value.
    static func fromInterfaceColors(_ colors: [String: String], isLight: Bool) -> ThemePalette {
        let base: ThemePalette = isLight ? .light : .dark
        guard let data = try? JSONEncoder().encode(base),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return base }
        for (token, value) in colors where interfaceColorTokens.contains(token) {
            guard let hex = Self.parseHexColor(value) else { continue }
            object[token] = hex
        }
        object["version"] = ThemePalette.currentVersion
        object["isLight"] = isLight
        guard let merged = try? JSONSerialization.data(withJSONObject: object),
              let palette = try? JSONDecoder().decode(ThemePalette.self, from: merged)
        else { return base }
        return palette
    }

    /// `#RRGGBB`, exactly; nothing else is a colour in a preset.
    static func parseHexColor(_ raw: String) -> UInt32? {
        guard raw.count == 7, raw.hasPrefix("#") else { return nil }
        let digits = raw.dropFirst()
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(digits, radix: 16)
    }
}

/// The sidebar's look: how many sessions a list shows, and whether and how
/// wide it is drawn.
struct InterfaceSidebarSection: Equatable {
    var sessionLimit = SidebarSessionLimit.default
    var visible = true
    var width = InterfaceSidebarSection.defaultWidth

    static let defaultWidth: Double = 252
    static let sessionLimitRange = 0...200
    static let widthRange: ClosedRange<Double> = 120...800

    init(sessionLimit: Int = SidebarSessionLimit.default, visible: Bool = true, width: Double = defaultWidth) {
        self.sessionLimit = sessionLimit
        self.visible = visible
        self.width = width
    }
}

extension InterfaceSidebarSection: Codable {
    private enum CodingKeys: String, CodingKey { case sessionLimit, visible, width }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterfaceSidebarSection()
        sessionLimit = ((try? c.decodeIfPresent(Int.self, forKey: .sessionLimit)) ?? d.sessionLimit)
            .clamped(to: Self.sessionLimitRange)
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? d.visible
        width = ((try? c.decodeIfPresent(Double.self, forKey: .width)) ?? d.width)
            .clamped(to: Self.widthRange)
    }
}

/// How terminal links open, minus the browser: a bundle id is the name of an
/// app on one machine, not a style, and it is free text.
struct InterfaceTerminalLinksSection: Equatable {
    var controlClickOpens = true
    var fileTarget: TerminalFileLinkTarget = .editor
    var advertiseHyperlinks = true

    init(controlClickOpens: Bool = true, fileTarget: TerminalFileLinkTarget = .editor, advertiseHyperlinks: Bool = true) {
        self.controlClickOpens = controlClickOpens
        self.fileTarget = fileTarget
        self.advertiseHyperlinks = advertiseHyperlinks
    }

    init(_ prefs: TerminalLinkPrefs) {
        controlClickOpens = prefs.controlClickOpens
        fileTarget = prefs.fileTarget
        advertiseHyperlinks = prefs.advertiseHyperlinks
    }

    /// `prefs` with this section's fields laid over it; the browser stays.
    func applied(to prefs: TerminalLinkPrefs) -> TerminalLinkPrefs {
        var next = prefs
        next.controlClickOpens = controlClickOpens
        next.fileTarget = fileTarget
        next.advertiseHyperlinks = advertiseHyperlinks
        return next
    }
}

extension InterfaceTerminalLinksSection: Codable {
    private enum CodingKeys: String, CodingKey { case controlClickOpens, fileTarget, advertiseHyperlinks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterfaceTerminalLinksSection()
        controlClickOpens = (try? c.decodeIfPresent(Bool.self, forKey: .controlClickOpens)) ?? d.controlClickOpens
        fileTarget = (try? c.decodeIfPresent(TerminalFileLinkTarget.self, forKey: .fileTarget)) ?? d.fileTarget
        advertiseHyperlinks = (try? c.decodeIfPresent(Bool.self, forKey: .advertiseHyperlinks)) ?? d.advertiseHyperlinks
    }
}

/// Keyboard and terminal behaviour that is a matter of taste.
///
/// Per provider, only the Shift+Enter newline travels. The working mode lives
/// in the same `ProviderBehavior` record and is deliberately left out: it
/// decides how much an agent may do without asking, and importing a preset
/// must never be a way to hand an agent more autonomy.
struct InterfaceTerminalSection: Equatable {
    var optionAsMetaKey = false
    var imagePasteMode: ImagePasteMode = .default
    var links = InterfaceTerminalLinksSection()
    /// Provider raw value → Shift+Enter sends a newline. A provider missing
    /// here follows its own default.
    var shiftEnterNewline: [String: Bool] = [:]

    init(
        optionAsMetaKey: Bool = false,
        imagePasteMode: ImagePasteMode = .default,
        links: InterfaceTerminalLinksSection = .init(),
        shiftEnterNewline: [String: Bool] = [:]
    ) {
        self.optionAsMetaKey = optionAsMetaKey
        self.imagePasteMode = imagePasteMode
        self.links = links
        self.shiftEnterNewline = shiftEnterNewline
    }
}

extension InterfaceTerminalSection: Codable {
    private enum CodingKeys: String, CodingKey { case optionAsMetaKey, imagePasteMode, links, shiftEnterNewline }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterfaceTerminalSection()
        optionAsMetaKey = (try? c.decodeIfPresent(Bool.self, forKey: .optionAsMetaKey)) ?? d.optionAsMetaKey
        imagePasteMode = (try? c.decodeIfPresent(ImagePasteMode.self, forKey: .imagePasteMode)) ?? d.imagePasteMode
        links = (try? c.decodeIfPresent(InterfaceTerminalLinksSection.self, forKey: .links)) ?? d.links
        let table = (try? c.decodeIfPresent([String: Bool].self, forKey: .shiftEnterNewline)) ?? [:]
        shiftEnterNewline = table.filter { AgentProvider(rawValue: $0.key)?.isAgent == true }
    }
}

/// When an account running low is worth a warning.
struct InterfaceUsageDisplaySection: Equatable {
    var warningsEnabled = true
    var warningThreshold = UsageAlert.defaultThreshold

    static let thresholdRange: ClosedRange<Double> = 1...90

    init(warningsEnabled: Bool = true, warningThreshold: Double = UsageAlert.defaultThreshold) {
        self.warningsEnabled = warningsEnabled
        self.warningThreshold = warningThreshold
    }
}

extension InterfaceUsageDisplaySection: Codable {
    private enum CodingKeys: String, CodingKey { case warningsEnabled, warningThreshold }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterfaceUsageDisplaySection()
        warningsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .warningsEnabled)) ?? d.warningsEnabled
        warningThreshold = ((try? c.decodeIfPresent(Double.self, forKey: .warningThreshold)) ?? d.warningThreshold)
            .clamped(to: Self.thresholdRange)
    }
}

/// App-wide shortcuts. Captured locally; a community upload leaves it out by
/// default, because a shortcut is muscle memory rather than a look.
struct InterfaceShortcutsSection: Equatable {
    var commandPalette: HotkeyBinding = .commandPaletteDefault

    init(commandPalette: HotkeyBinding = .commandPaletteDefault) {
        self.commandPalette = commandPalette
    }
}

extension InterfaceShortcutsSection: Codable {
    private enum CodingKeys: String, CodingKey { case commandPalette }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let binding = try? c.decodeIfPresent(HotkeyBinding.self, forKey: .commandPalette)
        commandPalette = binding.flatMap { $0.isTextSafe ? $0 : nil } ?? .commandPaletteDefault
    }
}

// MARK: - The settings a preset carries

/// Every interface setting, each section optional.
///
/// A section that is absent is not touched when the preset is applied — which
/// is what lets "Quiet" change how sessions get your attention without also
/// resetting your colours. The payload holds only enums, numbers, booleans and
/// colours: no paths, no names, no free text.
struct InterfaceSettings: Equatable {
    var theme: InterfaceThemeSection?
    var attention: AttentionSettings?
    /// Without per-project entries, which are about this user's projects.
    var notifications: NotificationPrefs?
    var menuBar: MenuBarPrefs?
    var sidebar: InterfaceSidebarSection?
    var launcher: LauncherPrefs?
    var terminal: InterfaceTerminalSection?
    var usageDisplay: InterfaceUsageDisplaySection?
    var shortcuts: InterfaceShortcutsSection?

    init(
        theme: InterfaceThemeSection? = nil,
        attention: AttentionSettings? = nil,
        notifications: NotificationPrefs? = nil,
        menuBar: MenuBarPrefs? = nil,
        sidebar: InterfaceSidebarSection? = nil,
        launcher: LauncherPrefs? = nil,
        terminal: InterfaceTerminalSection? = nil,
        usageDisplay: InterfaceUsageDisplaySection? = nil,
        shortcuts: InterfaceShortcutsSection? = nil
    ) {
        self.theme = theme
        self.attention = attention
        self.notifications = notifications.map(Self.strippingProjects)
        self.menuBar = menuBar
        self.sidebar = sidebar
        self.launcher = launcher
        self.terminal = terminal
        self.usageDisplay = usageDisplay
        self.shortcuts = shortcuts
    }

    /// Every section at the app's own defaults.
    static let defaults = InterfaceSettings(
        theme: InterfaceThemeSection(),
        attention: .default,
        notifications: NotificationPrefs(),
        menuBar: MenuBarPrefs(),
        sidebar: InterfaceSidebarSection(),
        launcher: .default,
        terminal: InterfaceTerminalSection(),
        usageDisplay: InterfaceUsageDisplaySection(),
        shortcuts: InterfaceShortcutsSection()
    )

    static func strippingProjects(_ prefs: NotificationPrefs) -> NotificationPrefs {
        var copy = prefs
        copy.perProject = [:]
        return copy
    }

    /// The sections this value carries, in declaration order.
    var sections: [InterfaceSection] {
        InterfaceSection.allCases.filter(contains)
    }

    var isEmpty: Bool { sections.isEmpty }

    func contains(_ section: InterfaceSection) -> Bool {
        switch section {
        case .theme: theme != nil
        case .attention: attention != nil
        case .notifications: notifications != nil
        case .menuBar: menuBar != nil
        case .sidebar: sidebar != nil
        case .launcher: launcher != nil
        case .terminal: terminal != nil
        case .usageDisplay: usageDisplay != nil
        case .shortcuts: shortcuts != nil
        }
    }

    /// Only the listed sections; the rest set to nil.
    func restricted(to sections: [InterfaceSection]) -> InterfaceSettings {
        let keep = Set(sections)
        return InterfaceSettings(
            theme: keep.contains(.theme) ? theme : nil,
            attention: keep.contains(.attention) ? attention : nil,
            notifications: keep.contains(.notifications) ? notifications : nil,
            menuBar: keep.contains(.menuBar) ? menuBar : nil,
            sidebar: keep.contains(.sidebar) ? sidebar : nil,
            launcher: keep.contains(.launcher) ? launcher : nil,
            terminal: keep.contains(.terminal) ? terminal : nil,
            usageDisplay: keep.contains(.usageDisplay) ? usageDisplay : nil,
            shortcuts: keep.contains(.shortcuts) ? shortcuts : nil
        )
    }

    /// Without the sections a community upload leaves out by default.
    var forPublishing: InterfaceSettings {
        restricted(to: sections.filter { $0 != .shortcuts })
    }
}

extension InterfaceSettings: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case theme, attention, notifications, menuBar, sidebar, launcher, terminal, usageDisplay, shortcuts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            theme: try? c.decodeIfPresent(InterfaceThemeSection.self, forKey: .theme),
            attention: try? c.decodeIfPresent(AttentionSettings.self, forKey: .attention),
            notifications: try? c.decodeIfPresent(NotificationPrefs.self, forKey: .notifications),
            menuBar: try? c.decodeIfPresent(MenuBarPrefs.self, forKey: .menuBar),
            sidebar: try? c.decodeIfPresent(InterfaceSidebarSection.self, forKey: .sidebar),
            launcher: try? c.decodeIfPresent(LauncherPrefs.self, forKey: .launcher),
            terminal: try? c.decodeIfPresent(InterfaceTerminalSection.self, forKey: .terminal),
            usageDisplay: try? c.decodeIfPresent(InterfaceUsageDisplaySection.self, forKey: .usageDisplay),
            shortcuts: try? c.decodeIfPresent(InterfaceShortcutsSection.self, forKey: .shortcuts)
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(theme, forKey: .theme)
        try c.encodeIfPresent(attention, forKey: .attention)
        try c.encodeIfPresent(notifications.map(Self.strippingProjects), forKey: .notifications)
        try c.encodeIfPresent(menuBar, forKey: .menuBar)
        try c.encodeIfPresent(sidebar, forKey: .sidebar)
        try c.encodeIfPresent(launcher, forKey: .launcher)
        try c.encodeIfPresent(terminal, forKey: .terminal)
        try c.encodeIfPresent(usageDisplay, forKey: .usageDisplay)
        try c.encodeIfPresent(shortcuts, forKey: .shortcuts)
    }
}

// MARK: - The preset

/// Which build wrote a preset. Structured rather than a free-text string, so
/// the envelope has no field a person could write prose into besides the name,
/// description and tags.
struct InterfacePresetOrigin: Codable, Equatable {
    var app: String = "Uncoil"
    var version: String
    var build: Int?

    static var current: InterfacePresetOrigin {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = (info["CFBundleVersion"] as? String).flatMap(Int.init)
        return InterfacePresetOrigin(version: version, build: build)
    }
}

/// A named set of interface settings, in the shape a preset file has on disk —
/// the same envelope whether it is local, exported, or (later) published.
struct InterfacePreset: Identifiable, Equatable {
    static let schemaIdentifier = "uncoil.interface-preset"
    static let currentVersion = 1
    static let builtInPrefix = "builtin."

    var id: String
    var name: String
    var description: String
    var tags: [String]
    var createdWith: InterfacePresetOrigin?
    var settings: InterfaceSettings

    init(
        id: String = InterfacePreset.newID(),
        name: String,
        description: String = "",
        tags: [String] = [],
        createdWith: InterfacePresetOrigin? = nil,
        settings: InterfaceSettings
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.tags = tags
        self.createdWith = createdWith
        self.settings = settings
    }

    var isBuiltIn: Bool { id.hasPrefix(Self.builtInPrefix) }

    static func newID() -> String { UUID().uuidString.lowercased() }
}

extension InterfacePreset: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case schema, version, id, name, description, tags, createdWith, settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        createdWith = try? c.decodeIfPresent(InterfacePresetOrigin.self, forKey: .createdWith)
        settings = (try? c.decodeIfPresent(InterfaceSettings.self, forKey: .settings)) ?? InterfaceSettings()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schemaIdentifier, forKey: .schema)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(tags, forKey: .tags)
        try c.encodeIfPresent(createdWith, forKey: .createdWith)
        try c.encode(settings, forKey: .settings)
    }

    /// The file an export writes: pretty, keys sorted, so two exports of the
    /// same preset are byte-identical and a diff of two presets is readable.
    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - Coverage

/// Where every key of `settings.json` stands with respect to presets.
///
/// Listed by hand, and checked by `InterfaceSettingsCoverageTests` against
/// `SettingsStore.Persisted.CodingKeys.allCases`: a setting added later fails
/// that test until someone decides whether it is a style or a fact about this
/// machine. The default answer for anything personal is "excluded".
enum InterfaceSettingsCoverage {
    enum Disposition: Equatable {
        case included(InterfaceSection)
        case excluded(why: String)

        var isIncluded: Bool {
            if case .included = self { return true }
            return false
        }
    }

    static let table: [String: Disposition] = [
        // Interface — what a preset carries.
        "attention": .included(.attention),
        // The two legacy keys are projections of `attention`, written beside it.
        "attentionEmphasis": .included(.attention),
        "attentionStyle": .included(.attention),
        "notifications": .included(.notifications),
        "menuBar": .included(.menuBar),
        "sidebarSessionLimit": .included(.sidebar),
        "launcher": .included(.launcher),
        "optionAsMetaKey": .included(.terminal),
        "imagePasteMode": .included(.terminal),
        "terminalLinks": .included(.terminal),
        "providerBehaviors": .included(.terminal),
        "usageWarningsEnabled": .included(.usageDisplay),
        "usageWarningThreshold": .included(.usageDisplay),
        "commandPaletteHotkey": .included(.shortcuts),

        // Never — facts about this machine and this person.
        "accounts": .excluded(why: "Account profiles are this user's logins."),
        "sidebarPinned": .excluded(why: "Which pages this user pinned; not yet part of a preset."),
        "defaultAccountByProvider": .excluded(why: "Refers to this user's accounts."),
        "defaultProvider": .excluded(why: "Which agent this user works with, not a style."),
        "resolvedBinaries": .excluded(why: "Paths on this machine."),
        "agentBinaryLocations": .excluded(why: "Paths on this machine."),
        "extraArguments": .excluded(why: "Command-line arguments are free text and can change what an agent may do."),
        "presets": .excluded(why: "Session presets are roles, not interface settings."),
        "sessionCapabilityDefaults": .excluded(why: "Capability grants are permissions."),
        "uncoilAuto": .excluded(why: "Which agents Uncoil Auto may reach is a permission."),
        "quotaOptimization": .excluded(why: "Account usage policy."),
        "permissionTimeoutMinutes": .excluded(why: "Permission handling."),
        "sessionQuitBehavior": .excluded(why: "Decides whether agents are terminated."),
        "transcriptRetentionPolicy": .excluded(why: "Data retention."),
        "preferredEditor": .excluded(why: "Which apps are installed on this machine."),
        "language": .excluded(why: "The user's language."),
        "onboardingVersion": .excluded(why: "Onboarding progress."),
        "onboardingCompletedSteps": .excluded(why: "Onboarding progress."),
        "providerNoticeDismissals": .excluded(why: "Which notices this user has read."),
        "companion": .excluded(why: "Whether this Mac listens on the network, and what it tells paired devices."),
    ]

    /// Inside included keys, the fields that still stay out.
    static let excludedFields: [String: String] = [
        "notifications.perProject": "Per-project entries are about this user's projects.",
        "terminalLinks.browserBundleID": "The name of an app on this machine, as free text.",
        "providerBehaviors.workingMode": "How much an agent may do without asking.",
    ]

    static func disposition(of key: String) -> Disposition? { table[key] }
}
