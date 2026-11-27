import Foundation

// MARK: - Built-ins

extension InterfacePreset {
    static let defaultID = builtInPrefix + "default"
    static let quietID = builtInPrefix + "quiet"
    static let permissionOnlyID = builtInPrefix + "permission-only"
    static let loudID = builtInPrefix + "loud"
    static let reducedMotionID = builtInPrefix + "reduced-motion"

    /// The presets Uncoil ships. Every one except Default carries only the
    /// attention and notification sections, so trying one never changes a
    /// colour, a shortcut or the sidebar.
    static let builtIns: [InterfacePreset] = [defaultPreset, quiet, permissionOnly, loud, reducedMotion]

    static let defaultPreset = InterfacePreset(
        id: defaultID,
        name: "Default",
        description: "Every interface setting back to how Uncoil ships.",
        tags: ["default"],
        settings: .defaults
    )

    /// For people who keep many sessions open for a long time: nothing moves,
    /// only a permission request or a problem asks for anything, and what has
    /// been seen stops asking.
    static let quiet: InterfacePreset = {
        var attention = AttentionSettings.default
        attention.animation.enabled = false
        attention.animation.animateWorkingOrb = false
        attention.animation.pulseWaitingOrb = false
        attention.scope.sidebarRows.motion = false
        attention.scope.statusOrb.motion = false
        for trigger in [AttentionTrigger.input, .turnDone, .backgroundWait, .subagentWait] {
            attention.update(trigger) { $0.mark = false; $0.animate = false }
        }
        attention.acknowledge.mode = .onView
        attention.acknowledge.viewDwell = 0
        var notifications = NotificationPrefs()
        notifications.sound = "none"
        notifications.channels.sound = false
        notifications.channels.dockBounce = false
        notifications.reminders.enabled = false
        for event in NotificationEvent.allCases where event != .permission && event != .problem {
            notifications.setChannel(.banner, for: event, false)
        }
        return InterfacePreset(
            id: quietID,
            name: "Quiet (long-lived sessions)",
            description: "No motion and no sound. Only permission requests and problems mark a row or show a banner, and a mark clears once you have looked.",
            tags: ["quiet", "calm"],
            settings: InterfaceSettings(attention: attention, notifications: notifications)
        )
    }()

    static let permissionOnly: InterfacePreset = {
        var attention = AttentionSettings.default
        attention.applyPermissionOnly()
        var notifications = NotificationPrefs()
        for event in NotificationEvent.allCases where event != .permission {
            notifications.setChannel(.banner, for: event, false)
        }
        return InterfacePreset(
            id: permissionOnlyID,
            name: "Permission only",
            description: "Only a permission request marks a row or shows a banner. Everything else waits in the Attention Center.",
            tags: ["permission"],
            settings: InterfaceSettings(attention: attention, notifications: notifications)
        )
    }()

    static let loud: InterfacePreset = {
        var attention = AttentionSettings.default
        attention.animation.enabled = true
        attention.animation.period = 1.2
        attention.animation.curve = .easeInOut
        attention.indicator.kind = .borderAndWash
        attention.indicator.borderWidth = 2
        attention.indicator.washOpacity = 0.2
        attention.indicator.borderOpacityHigh = 0.9
        for trigger in AttentionTrigger.allCases where trigger != .subagentWait {
            attention.update(trigger) { $0.mark = true; $0.animate = true }
        }
        var notifications = NotificationPrefs()
        notifications.channels.dockBounce = true
        notifications.update(.permission) { $0.priority = .high }
        notifications.reminders.enabled = true
        return InterfacePreset(
            id: loudID,
            name: "Loud",
            description: "Every waiting session is marked and moves, permission requests break through Focus, and the Dock icon bounces.",
            tags: ["loud"],
            settings: InterfaceSettings(attention: attention, notifications: notifications)
        )
    }()

    static let reducedMotion: InterfacePreset = {
        var attention = AttentionSettings.default
        attention.animation.enabled = false
        attention.animation.animateWorkingOrb = false
        attention.animation.pulseWaitingOrb = false
        attention.scope.sidebarRows.motion = false
        attention.scope.statusOrb.motion = false
        return InterfacePreset(
            id: reducedMotionID,
            name: "Reduced motion",
            description: "Marks stay where they are, but nothing on screen moves.",
            tags: ["accessibility"],
            settings: InterfaceSettings(attention: attention)
        )
    }()

    /// The name shown in the interface. A built-in's is translated; the one in
    /// its file stays English, because that file is the contract.
    var displayName: String {
        switch id {
        case Self.defaultID: String(localized: "Default")
        case Self.quietID: String(localized: "Quiet (long-lived sessions)")
        case Self.permissionOnlyID: String(localized: "Permission only")
        case Self.loudID: String(localized: "Loud")
        case Self.reducedMotionID: String(localized: "Reduced motion")
        default: name
        }
    }

    var displayDescription: String {
        switch id {
        case Self.defaultID: String(localized: "Every interface setting back to how Uncoil ships.")
        case Self.quietID: String(localized: "No motion and no sound. Only permission requests and problems mark a row or show a banner, and a mark clears once you have looked.")
        case Self.permissionOnlyID: String(localized: "Only a permission request marks a row or shows a banner. Everything else waits in the Attention Center.")
        case Self.loudID: String(localized: "Every waiting session is marked and moves, permission requests break through Focus, and the Dock icon bounces.")
        case Self.reducedMotionID: String(localized: "Marks stay where they are, but nothing on screen moves.")
        default: description
        }
    }
}

// MARK: - Change summary

/// What applying a preset would change, section by section.
struct InterfacePresetChange: Equatable, Identifiable {
    var section: InterfaceSection
    /// Dotted paths inside the section whose value differs.
    var paths: [String]

    var id: String { section.rawValue }
}

enum InterfacePresetDiff {
    /// Sections `incoming` carries that differ from `current`, with the
    /// leaf paths that differ.
    static func changes(from current: InterfaceSettings, to incoming: InterfaceSettings) -> [InterfacePresetChange] {
        let now = flatten(current)
        let next = flatten(incoming)
        return incoming.sections.compactMap { section in
            let prefix = section.rawValue + "."
            let keys = Set(now.keys.filter { $0.hasPrefix(prefix) })
                .union(next.keys.filter { $0.hasPrefix(prefix) })
            // A leaf only the current side has is one the preset sets back
            // to its default (an override it does not carry), so it counts.
            let paths = keys.filter { now[$0] != next[$0] }
                .map { String($0.dropFirst(prefix.count)) }
                .sorted()
            return paths.isEmpty ? nil : InterfacePresetChange(section: section, paths: paths)
        }
    }

    /// Every leaf of the encoded value as `path → JSON text`.
    static func flatten(_ settings: InterfaceSettings) -> [String: String] {
        guard let data = try? JSONEncoder().encode(settings),
              let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var out: [String: String] = [:]
        func walk(_ value: Any, _ path: String) {
            if let object = value as? [String: Any] {
                for (key, child) in object { walk(child, path.isEmpty ? key : "\(path).\(key)") }
            } else if let list = value as? [Any] {
                let parts = list.map { item -> String in
                    (try? JSONSerialization.data(withJSONObject: item, options: [.fragmentsAllowed, .sortedKeys]))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? "\(item)"
                }
                // A set (menu-bar counters) has no order worth reporting.
                out[path] = "[" + parts.sorted().joined(separator: ",") + "]"
            } else {
                out[path] = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "\(value)"
            }
        }
        walk(root, "")
        return out
    }
}

// MARK: - Store

/// The user's interface presets, the built-ins, and which one is in effect.
///
/// `interface-presets.json` holds the user's own presets as the same envelopes
/// an export writes, and the record of the last apply. Every preset read back
/// from it goes through the validator again — the file is the user's to edit,
/// and a hand-edit is as untrusted as a download.
@MainActor
final class InterfacePresetStore: ObservableObject {
    static let shared = InterfacePresetStore()

    enum StoreError: Error, Equatable {
        case notFound
        case builtInIsReadOnly
        case invalidName
        case rejected([InterfacePresetIssue])

        var message: String {
            switch self {
            case .notFound: String(localized: "That preset no longer exists.")
            case .builtInIsReadOnly: String(localized: "Built-in presets cannot be changed. Duplicate one to edit it.")
            case .invalidName: String(localized: "The name must be 1–60 characters, on one line.")
            case .rejected(let issues): issues.first?.message ?? String(localized: "The preset was rejected.")
            }
        }
    }

    /// What the last apply wrote, so "modified" and undo have something to
    /// compare against.
    struct Applied: Codable, Equatable {
        var presetID: String
        /// Read back from the stores right after applying — not the preset's
        /// own values, which apply may have adjusted (an agent that is not
        /// installed is skipped, numbers are clamped).
        var settings: InterfaceSettings
    }

    /// The previous state, for one step of undo. In memory only: an undo that
    /// survived a relaunch would restore settings from before changes the user
    /// has made since.
    struct Undo: Equatable {
        var presetName: String
        var settings: InterfaceSettings
        var previous: Applied?
    }

    struct Library: Codable, Equatable {
        var presets: [InterfacePreset] = []
        var applied: Applied?
    }

    @Published private(set) var userPresets: [InterfacePreset] = []
    @Published private(set) var applied: Applied?
    @Published private(set) var undo: Undo?
    @Published private(set) var lastReport = InterfaceApplyReport()

    let fileURL: URL

    init(directory: URL? = nil) {
        let base = directory ?? ProjectStore.defaultDirectory()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(UncoilSchema.interfacePresets.fileName ?? "interface-presets.json")
        load()
    }

    var presets: [InterfacePreset] { InterfacePreset.builtIns + userPresets }

    func preset(id: String) -> InterfacePreset? {
        presets.first { $0.id == id }
    }

    var appliedPreset: InterfacePreset? {
        applied.flatMap { preset(id: $0.presetID) }
    }

    /// Whether settings have moved since the preset was applied — only in the
    /// sections that preset carries.
    func isModified(current: InterfaceSettings) -> Bool {
        guard let applied else { return false }
        return current.restricted(to: applied.settings.sections) != applied.settings
    }

    // MARK: Apply

    @discardableResult
    func apply(id: String, via bridge: InterfaceSettingsApplying) throws -> InterfaceApplyReport {
        guard let preset = preset(id: id) else { throw StoreError.notFound }
        let sections = preset.settings.sections
        let before = bridge.capture().restricted(to: sections)
        let report = bridge.apply(preset.settings)
        let after = bridge.capture().restricted(to: sections)
        undo = Undo(presetName: preset.displayName, settings: before, previous: applied)
        applied = Applied(presetID: preset.id, settings: after)
        lastReport = report
        save()
        return report
    }

    /// Puts back what the last apply replaced. One step: undoing twice does
    /// nothing the second time.
    @discardableResult
    func undoLastApply(via bridge: InterfaceSettingsApplying) -> Bool {
        guard let undo else { return false }
        bridge.apply(undo.settings)
        applied = undo.previous
        self.undo = nil
        lastReport = InterfaceApplyReport()
        save()
        return true
    }

    // MARK: Editing

    /// A new preset from the settings in effect now.
    @discardableResult
    func createFromCurrent(
        name: String,
        description: String = "",
        tags: [String] = [],
        sections: [InterfaceSection] = InterfaceSection.allCases,
        via bridge: InterfaceSettingsApplying
    ) throws -> InterfacePreset {
        let current = bridge.capture().restricted(to: sections)
        let preset = try validated(InterfacePreset(
            name: name, description: description, tags: tags,
            createdWith: .current, settings: current
        ))
        userPresets.append(preset)
        // Saving what is in effect as a preset is applying it, as far as
        // "modified" is concerned.
        applied = Applied(presetID: preset.id, settings: current)
        save()
        return preset
    }

    func rename(id: String, to name: String) throws {
        guard let index = userPresets.firstIndex(where: { $0.id == id }) else {
            throw InterfacePreset.isBuiltInID(id) ? StoreError.builtInIsReadOnly : StoreError.notFound
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= InterfacePresetSchema.maximumNameLength,
              !InterfacePresetValidator.hasControlCharacters(trimmed) else {
            throw StoreError.invalidName
        }
        userPresets[index].name = trimmed
        save()
    }

    func delete(id: String) throws {
        guard let index = userPresets.firstIndex(where: { $0.id == id }) else {
            throw InterfacePreset.isBuiltInID(id) ? StoreError.builtInIsReadOnly : StoreError.notFound
        }
        userPresets.remove(at: index)
        if applied?.presetID == id { applied = nil }
        if undo?.previous?.presetID == id { undo?.previous = nil }
        save()
    }

    @discardableResult
    func duplicate(id: String) throws -> InterfacePreset {
        guard let source = preset(id: id) else { throw StoreError.notFound }
        var copy = source
        copy.id = InterfacePreset.newID()
        copy.name = uniqueName(String(localized: "\(source.displayName) copy"))
        copy.description = source.displayDescription
        copy.createdWith = .current
        let preset = try validated(copy)
        userPresets.append(preset)
        save()
        return preset
    }

    // MARK: Import and export

    func exportData(id: String) throws -> Data {
        guard var preset = preset(id: id) else { throw StoreError.notFound }
        preset.createdWith = preset.createdWith ?? .current
        return try preset.exportData()
    }

    /// Validates a file without keeping anything, so the user can read the
    /// report first.
    func review(_ data: Data) -> InterfacePresetValidation {
        InterfacePresetValidator.validate(data)
    }

    /// Keeps an accepted import. Never replaces anything: a clashing id or
    /// name gets a new one.
    @discardableResult
    func importPreset(_ validation: InterfacePresetValidation) throws -> InterfacePreset {
        guard validation.isAccepted, var preset = validation.preset else {
            throw StoreError.rejected(validation.errors)
        }
        if InterfacePreset.isBuiltInID(preset.id) || presets.contains(where: { $0.id == preset.id }) {
            preset.id = InterfacePreset.newID()
        }
        preset.name = uniqueName(preset.name)
        userPresets.append(preset)
        save()
        return preset
    }

    private func validated(_ preset: InterfacePreset) throws -> InterfacePreset {
        let validation = InterfacePresetValidator.validate(preset: preset)
        guard validation.isAccepted, let accepted = validation.preset else {
            if validation.errors.contains(where: { $0.code == .invalidName }) {
                throw StoreError.invalidName
            }
            throw StoreError.rejected(validation.errors)
        }
        return accepted
    }

    private func uniqueName(_ base: String) -> String {
        let trimmed = String(base.prefix(InterfacePresetSchema.maximumNameLength))
        let taken = Set(presets.map { $0.displayName.lowercased() } + presets.map { $0.name.lowercased() })
        guard taken.contains(trimmed.lowercased()) else { return trimmed }
        for number in 2...999 {
            let suffix = " \(number)"
            let candidate = String(trimmed.prefix(InterfacePresetSchema.maximumNameLength - suffix.count)) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        return trimmed
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let (library, _) = Self.decodeLibrary(data) else {
            // Unreadable: kept aside before anything overwrites it, so a
            // hand-edit gone wrong costs nothing.
            let aside = fileURL.deletingLastPathComponent()
                .appendingPathComponent("interface-presets-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? data.write(to: aside, options: .withoutOverwriting)
            return
        }
        userPresets = library.presets
        applied = library.applied
    }

    /// The library a file holds, every preset re-validated; one that fails is
    /// dropped rather than taking the others with it.
    static func decodeLibrary(_ data: Data) -> (Library, Int)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = root["schemaVersion"] as? Int,
              UncoilSchema.interfacePresets.canRead(version: version),
              let payload = root["payload"] as? [String: Any] else { return nil }
        var library = Library()
        for case let raw as [String: Any] in payload["presets"] as? [Any] ?? [] {
            let validation = InterfacePresetValidator.validate(object: raw)
            guard validation.isAccepted, let preset = validation.preset,
                  !InterfacePreset.isBuiltInID(preset.id),
                  !library.presets.contains(where: { $0.id == preset.id }) else { continue }
            library.presets.append(preset)
        }
        if let applied = payload["applied"],
           let appliedData = try? JSONSerialization.data(withJSONObject: applied) {
            library.applied = try? JSONDecoder().decode(Applied.self, from: appliedData)
        }
        return (library, version)
    }

    private func save() {
        let document = VersionedDocument(
            schemaVersion: UncoilSchema.interfacePresets.currentVersion,
            payload: Library(presets: userPresets, applied: applied)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension InterfacePreset {
    static func isBuiltInID(_ id: String) -> Bool { id.hasPrefix(builtInPrefix) }
}
