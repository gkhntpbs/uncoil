import Foundation

// MARK: - Report

/// One thing the validator found in a preset file.
struct InterfacePresetIssue: Equatable, Sendable, Identifiable {
    enum Severity: String, Sendable, Comparable {
        /// The value was corrected, dropped or merely worth knowing; the preset
        /// is still accepted.
        case warning
        /// The preset is refused.
        case error

        static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs == .warning && rhs == .error
        }
    }

    /// Stable identifiers: the golden fixtures and, later, the community
    /// server compare on these, not on the English message.
    enum Code: String, Sendable, CaseIterable {
        case tooLarge
        case notJSON
        case notAnObject
        case wrongSchema
        case unsupportedVersion
        case missingField
        case invalidName
        case invalidDescription
        case invalidTags
        case invalidID
        case invalidOrigin
        case unknownKey
        case excludedKey
        case wrongType
        case invalidValue
        case clamped
        case duplicateEntry
        case tooManyEntries
        case unsafeBlinkRate
        case lowContrast
        case emptySettings
    }

    var severity: Severity
    var code: Code
    /// Dotted path into the file, `settings.attention.animation.period`.
    var path: String
    /// What the file said, when it helps to see it.
    var detail: String?

    var id: String { "\(code.rawValue)@\(path)" }

    var message: String {
        switch code {
        case .tooLarge:
            String(localized: "The file is larger than 256 KB.")
        case .notJSON:
            String(localized: "The file is not valid JSON.")
        case .notAnObject:
            String(localized: "The file does not hold a preset object.")
        case .wrongSchema:
            String(localized: "This is not an Uncoil interface preset.")
        case .unsupportedVersion:
            String(localized: "The preset was written by a newer version of Uncoil.")
        case .missingField:
            String(localized: "A required field is missing.")
        case .invalidName:
            String(localized: "The name must be 1–60 characters, on one line.")
        case .invalidDescription:
            String(localized: "The description must be at most 280 characters.")
        case .invalidTags:
            String(localized: "At most 8 tags, each 1–24 characters on one line.")
        case .invalidID:
            String(localized: "The identifier is not valid; a new one was assigned.")
        case .invalidOrigin:
            String(localized: "The “created with” record is not valid and was ignored.")
        case .unknownKey:
            String(localized: "Unknown setting; ignored.")
        case .excludedKey:
            String(localized: "Never part of a preset; ignored.")
        case .wrongType:
            String(localized: "Wrong kind of value; ignored.")
        case .invalidValue:
            String(localized: "Value not allowed; ignored.")
        case .clamped:
            String(localized: "Out of range; moved to the nearest allowed value.")
        case .duplicateEntry:
            String(localized: "Listed twice; the repeat was ignored.")
        case .tooManyEntries:
            String(localized: "Too many entries; the extra ones were ignored.")
        case .unsafeBlinkRate:
            String(localized: "Flashes faster than three times a second. Refused, to protect people with photosensitive epilepsy.")
        case .lowContrast:
            String(localized: "Some text in this palette is hard to read.")
        case .emptySettings:
            String(localized: "The preset contains no settings.")
        }
    }
}

/// What validating a file produced: the preset, when it can be used, and
/// everything that was found on the way.
struct InterfacePresetValidation: Equatable {
    var preset: InterfacePreset?
    var issues: [InterfacePresetIssue]

    var errors: [InterfacePresetIssue] { issues.filter { $0.severity == .error } }
    var warnings: [InterfacePresetIssue] { issues.filter { $0.severity == .warning } }
    var isAccepted: Bool { preset != nil && errors.isEmpty }
}

// MARK: - Schema

/// The shape of a v1 preset's `settings`, as data.
///
/// Declared once, here, and used for three things: dropping what is unknown,
/// clamping what is out of range, and (in tests) proving that everything the
/// app captures is described. `docs/current/presets/SCHEMA.md` is the prose
/// version of this tree.
indirect enum InterfacePresetSchemaNode {
    case bool
    /// Clamped into the range.
    case number(ClosedRange<Double>)
    /// Whole numbers only; clamped into the range.
    case integer(ClosedRange<Int>)
    case choice([String])
    /// `#RRGGBB`.
    case hexColor
    /// `status`, `token:<name>` or `#RRGGBB`.
    case attentionColor
    /// A notification sound from the allow-list.
    case sound
    /// `never`, `cycles:<1…100>` or `seconds:<1…600>`.
    case stopAfter
    /// The animation period: refused below the photosensitivity floor, then
    /// clamped like any other number.
    case animationPeriod(ClosedRange<Double>)
    /// `{keyCode, modifiers}`, which must include ⌘ or ⌃.
    case hotkey
    /// Named fields. `fill` supplies what a missing field means, for the
    /// types whose decoder needs every key.
    case object([String: InterfacePresetSchemaNode], fill: [String: Any]? = nil)
    /// A table keyed by one of `keys`.
    case map(keys: [String], value: InterfacePresetSchemaNode)
    /// A list of unique values.
    case list(InterfacePresetSchemaNode, maxCount: Int)
    /// A key that may appear in a settings file but never in a preset.
    case excluded
}

enum InterfacePresetSchema {
    static let maximumBytes = 256 * 1024
    static let maximumNameLength = 60
    static let maximumDescriptionLength = 280
    static let maximumTags = 8
    static let maximumTagLength = 24
    /// Seconds per cycle below which motion is refused outright: faster than
    /// three flashes a second is the WCAG 2.3.1 photosensitivity threshold.
    static let minimumSafePeriod = 0.34

    static let allowedSounds: [String] = ["default", "none"] + NotificationPrefs.systemSounds

    private static func cases<T: RawRepresentable & CaseIterable>(_: T.Type) -> [String] where T.RawValue == String {
        T.allCases.map(\.rawValue)
    }

    /// Encoded defaults, for `fill`.
    private static func encoded<T: Encodable>(_ value: T) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    static let attention: InterfacePresetSchemaNode = .object([
        "rules": .map(keys: cases(AttentionTrigger.self), value: .object([
            "mark": .bool,
            "orb": .choice(cases(AttentionOrbStyle.self)),
            "animate": .bool,
            "color": .attentionColor,
            "indicator": .choice(cases(AttentionIndicatorKind.self)),
            "priority": .integer(AttentionRule.priorityRange),
        ])),
        "indicator": .object([
            "kind": .choice(cases(AttentionIndicatorKind.self)),
            "borderWidth": .number(AttentionIndicatorSettings.borderWidthRange),
            "followRowCorners": .bool,
            "cornerRadius": .number(AttentionIndicatorSettings.cornerRadiusRange),
            "washOpacity": .number(AttentionIndicatorSettings.washOpacityRange),
            "borderOpacityLow": .number(AttentionIndicatorSettings.borderOpacityRange),
            "borderOpacityHigh": .number(AttentionIndicatorSettings.borderOpacityRange),
            "barWidth": .number(AttentionIndicatorSettings.barWidthRange),
            "dotSize": .number(AttentionIndicatorSettings.dotSizeRange),
            "glowRadius": .number(AttentionIndicatorSettings.glowRadiusRange),
        ]),
        "animation": .object([
            "enabled": .bool,
            "period": .animationPeriod(AttentionAnimationSettings.periodRange),
            "curve": .choice(cases(AttentionCurve.self)),
            "maxSimultaneous": .integer(AttentionAnimationSettings.maxSimultaneousRange),
            "synchronised": .bool,
            "stopAfter": .stopAfter,
            "respectReduceMotion": .bool,
            "animateWorkingOrb": .bool,
            "pulseWaitingOrb": .bool,
        ]),
        "acknowledge": .object([
            "mode": .choice(cases(AttentionAcknowledgeMode.self)),
            "viewDwell": .number(AttentionAcknowledgeSettings.dwellRange),
        ]),
        "scope": .object([
            "sidebarRows": .object(["color": .bool, "motion": .bool]),
            "statusOrb": .object(["color": .bool, "motion": .bool]),
            "attentionRailColor": .bool,
            "menuBarIconColor": .bool,
        ]),
        "markDirectedSessions": .bool,
    ])

    static let notifications: InterfacePresetSchemaNode = .object([
        "enabled": .bool,
        "priority": .choice(cases(NotificationPrefs.Priority.self)),
        "sound": .sound,
        "events": .map(keys: cases(NotificationEvent.self), value: .object([
            "enabled": .bool,
            "priority": .choice(cases(NotificationPrefs.Priority.self)),
            "sound": .sound,
            "remind": .bool,
            "channels": .map(keys: cases(NotificationChannel.self), value: .bool),
        ])),
        "reminders": .object([
            "enabled": .bool,
            "intervalMinutes": .integer(1...240),
            "maxCount": .integer(0...100),
        ], fill: encoded(ReminderPrefs())),
        "quietHours": .object([
            "enabled": .bool,
            "startMinute": .integer(0...1439),
            "endMinute": .integer(0...1439),
            "allowHighPriority": .bool,
        ], fill: encoded(QuietHours())),
        "onlyWhenBackgrounded": .bool,
        "suppressForVisibleSession": .bool,
        "groupByProject": .bool,
        "channels": .object([
            "banner": .bool, "sound": .bool, "dockBadge": .bool, "dockBounce": .bool, "menuBarCount": .bool,
            "companion": .bool,
        ]),
        "perProject": .excluded,
    ])

    static let menuBar: InterfacePresetSchemaNode = .object([
        "enabled": .bool,
        "iconStyle": .choice(cases(MenuBarPrefs.IconStyle.self)),
        "monochrome": .bool,
        "counters": .list(.choice(cases(MenuBarPrefs.Counter.self)), maxCount: MenuBarPrefs.Counter.allCases.count),
        "hideWhenIdle": .bool,
        "clickAction": .choice(cases(MenuBarPrefs.ClickAction.self)),
        "showTasksSection": .bool,
        "showSessionsSection": .bool,
        "showQuickLaunch": .bool,
    ])

    static let theme: InterfacePresetSchemaNode = .object([
        "appearance": .choice(cases(ThemeAppearance.self)),
        "palette": .object([
            "isLight": .bool,
            "colors": .map(keys: ThemePalette.interfaceColorTokens, value: .hexColor),
        ]),
    ])

    static let sidebar: InterfacePresetSchemaNode = .object([
        "sessionLimit": .integer(InterfaceSidebarSection.sessionLimitRange),
        "visible": .bool,
        "width": .number(InterfaceSidebarSection.widthRange),
    ])

    static let launcher: InterfacePresetSchemaNode = .object([
        "order": .list(.choice(cases(AgentProvider.self)), maxCount: AgentProvider.allCases.count),
    ])

    static let terminal: InterfacePresetSchemaNode = .object([
        "optionAsMetaKey": .bool,
        "imagePasteMode": .choice(cases(ImagePasteMode.self)),
        "links": .object([
            "controlClickOpens": .bool,
            "fileTarget": .choice(cases(TerminalFileLinkTarget.self)),
            "advertiseHyperlinks": .bool,
            "browserBundleID": .excluded,
        ]),
        "shiftEnterNewline": .map(keys: AgentProvider.agents.map(\.rawValue), value: .bool),
        "workingMode": .excluded,
    ])

    static let usageDisplay: InterfacePresetSchemaNode = .object([
        "warningsEnabled": .bool,
        "warningThreshold": .number(InterfaceUsageDisplaySection.thresholdRange),
    ])

    static let shortcuts: InterfacePresetSchemaNode = .object([
        "commandPalette": .hotkey,
    ])

    /// The whole `settings` object. Every `settings.json` key a preset leaves
    /// out is listed as `excluded`, so a file that tries to carry one is told
    /// so by name rather than with a generic "unknown".
    static let settings: InterfacePresetSchemaNode = {
        var fields: [String: InterfacePresetSchemaNode] = [
            InterfaceSection.theme.rawValue: theme,
            InterfaceSection.attention.rawValue: attention,
            InterfaceSection.notifications.rawValue: notifications,
            InterfaceSection.menuBar.rawValue: menuBar,
            InterfaceSection.sidebar.rawValue: sidebar,
            InterfaceSection.launcher.rawValue: launcher,
            InterfaceSection.terminal.rawValue: terminal,
            InterfaceSection.usageDisplay.rawValue: usageDisplay,
            InterfaceSection.shortcuts.rawValue: shortcuts,
        ]
        for (key, disposition) in InterfaceSettingsCoverage.table where !disposition.isIncluded {
            fields[key] = .excluded
        }
        return .object(fields)
    }()
}

// MARK: - Validator

/// Turns untrusted bytes into a preset, or into a reason it cannot be one.
///
/// Every preset that did not come from this build's own code goes through
/// here: an import, a file read back from disk, and later a community
/// download. Nothing it accepts can name a path, run anything, or flash.
enum InterfacePresetValidator {
    static func validate(_ data: Data) -> InterfacePresetValidation {
        guard data.count <= InterfacePresetSchema.maximumBytes else {
            return failure(.tooLarge, path: "", detail: "\(data.count) bytes")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return failure(.notJSON, path: "")
        }
        guard let object = root as? [String: Any] else {
            return failure(.notAnObject, path: "")
        }
        return validate(object: object)
    }

    static func validate(preset: InterfacePreset) -> InterfacePresetValidation {
        guard let data = try? JSONEncoder().encode(preset) else {
            return failure(.notJSON, path: "")
        }
        return validate(data)
    }

    // MARK: Envelope

    static func validate(object: [String: Any]) -> InterfacePresetValidation {
        var issues: [InterfacePresetIssue] = []
        func error(_ code: InterfacePresetIssue.Code, _ path: String, _ detail: String? = nil) {
            issues.append(.init(severity: .error, code: code, path: path, detail: detail))
        }
        func warning(_ code: InterfacePresetIssue.Code, _ path: String, _ detail: String? = nil) {
            issues.append(.init(severity: .warning, code: code, path: path, detail: detail))
        }

        guard let schema = object["schema"] as? String else {
            return failure(.missingField, path: "schema")
        }
        guard schema == InterfacePreset.schemaIdentifier else {
            return failure(.wrongSchema, path: "schema", detail: schema)
        }
        guard let version = integer(object["version"]) else {
            return failure(.missingField, path: "version")
        }
        guard version >= 1, version <= InterfacePreset.currentVersion else {
            return failure(.unsupportedVersion, path: "version", detail: "\(version)")
        }

        let known = Set(InterfacePreset.CodingKeys.allCases.map(\.rawValue))
        for key in object.keys.sorted() where !known.contains(key) {
            warning(.unknownKey, key)
        }

        // id: regenerated rather than refused — it only has to be unique here.
        var id = InterfacePreset.newID()
        if let raw = object["id"] {
            if let text = raw as? String, isValidID(text) {
                id = text
            } else {
                warning(.invalidID, "id")
            }
        }

        var name = ""
        if let raw = object["name"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > InterfacePresetSchema.maximumNameLength || hasControlCharacters(trimmed) {
                error(.invalidName, "name")
            } else {
                name = trimmed
            }
        } else {
            error(object["name"] == nil ? .missingField : .invalidName, "name")
        }

        var description = ""
        if let raw = object["description"] {
            if let text = raw as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count > InterfacePresetSchema.maximumDescriptionLength
                    || hasControlCharacters(trimmed, allowingNewlines: true) {
                    error(.invalidDescription, "description")
                } else {
                    description = trimmed
                }
            } else {
                error(.invalidDescription, "description")
            }
        }

        var tags: [String] = []
        if let raw = object["tags"] {
            if let list = raw as? [Any], list.count <= InterfacePresetSchema.maximumTags {
                for (index, element) in list.enumerated() {
                    guard let text = element as? String else {
                        error(.invalidTags, "tags[\(index)]")
                        continue
                    }
                    let tag = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !tag.isEmpty, tag.count <= InterfacePresetSchema.maximumTagLength,
                          !hasControlCharacters(tag) else {
                        error(.invalidTags, "tags[\(index)]")
                        continue
                    }
                    if tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                        warning(.duplicateEntry, "tags[\(index)]")
                    } else {
                        tags.append(tag)
                    }
                }
            } else {
                error(.invalidTags, "tags")
            }
        }

        var origin: InterfacePresetOrigin?
        if let raw = object["createdWith"] {
            origin = validOrigin(raw)
            if origin == nil { warning(.invalidOrigin, "createdWith") }
        }

        guard let rawSettings = object["settings"] else {
            error(.missingField, "settings")
            return InterfacePresetValidation(preset: nil, issues: issues)
        }
        guard rawSettings is [String: Any] else {
            error(.wrongType, "settings")
            return InterfacePresetValidation(preset: nil, issues: issues)
        }

        var walker = Walker()
        let cleaned = walker.clean(rawSettings, as: InterfacePresetSchema.settings, path: "settings")
        issues += walker.issues

        var settings = InterfaceSettings()
        if let cleaned, let data = try? JSONSerialization.data(withJSONObject: cleaned) {
            settings = (try? JSONDecoder().decode(InterfaceSettings.self, from: data)) ?? InterfaceSettings()
        }
        if settings.isEmpty {
            error(.emptySettings, "settings")
        }
        if let palette = settings.theme?.palette, !palette.contrastFailures.isEmpty {
            warning(
                .lowContrast, "settings.theme.palette",
                palette.contrastFailures.prefix(3).map(\.label).joined(separator: ", ")
            )
        }

        guard !issues.contains(where: { $0.severity == .error }) else {
            return InterfacePresetValidation(preset: nil, issues: issues)
        }
        let preset = InterfacePreset(
            id: id, name: name, description: description, tags: tags,
            createdWith: origin, settings: settings
        )
        return InterfacePresetValidation(preset: preset, issues: issues)
    }

    private static func failure(
        _ code: InterfacePresetIssue.Code, path: String, detail: String? = nil
    ) -> InterfacePresetValidation {
        InterfacePresetValidation(
            preset: nil,
            issues: [.init(severity: .error, code: code, path: path, detail: detail)]
        )
    }

    static func isValidID(_ text: String) -> Bool {
        guard (1...64).contains(text.count), let first = text.unicodeScalars.first else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return CharacterSet.alphanumerics.contains(first)
            && text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func hasControlCharacters(_ text: String, allowingNewlines: Bool = false) -> Bool {
        text.unicodeScalars.contains { scalar in
            if allowingNewlines, scalar == "\n" { return false }
            return CharacterSet.controlCharacters.contains(scalar)
                || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
        }
    }

    private static func validOrigin(_ raw: Any) -> InterfacePresetOrigin? {
        guard let object = raw as? [String: Any],
              Set(object.keys).isSubset(of: ["app", "version", "build"]),
              object["app"] as? String == "Uncoil",
              let version = object["version"] as? String,
              version.range(of: #"^[0-9]+(\.[0-9]+){0,3}(-[0-9A-Za-z.]{1,24})?$"#, options: .regularExpression) != nil
        else { return nil }
        var build: Int?
        if let raw = object["build"] {
            guard let value = integer(raw), value >= 0, value < 1_000_000_000 else { return nil }
            build = value
        }
        return InterfacePresetOrigin(version: version, build: build)
    }

    // MARK: Values

    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, !isBool(value), let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    static func integer(_ value: Any?) -> Int? {
        guard let double = number(value), double.rounded() == double,
              abs(double) < 1e12 else { return nil }
        return Int(double)
    }

    /// Walks raw JSON against the schema, collecting issues.
    struct Walker {
        var issues: [InterfacePresetIssue] = []

        private mutating func warn(_ code: InterfacePresetIssue.Code, _ path: String, _ detail: String? = nil) {
            issues.append(.init(severity: .warning, code: code, path: path, detail: detail))
        }

        private mutating func fail(_ code: InterfacePresetIssue.Code, _ path: String, _ detail: String? = nil) {
            issues.append(.init(severity: .error, code: code, path: path, detail: detail))
        }

        private static func describe(_ value: Any) -> String {
            let text = "\(value)"
            return text.count > 40 ? String(text.prefix(40)) + "…" : text
        }

        /// The cleaned value, or nil when nothing usable is left.
        mutating func clean(_ value: Any, as node: InterfacePresetSchemaNode, path: String) -> Any? {
            switch node {
            case .excluded:
                warn(.excludedKey, path)
                return nil

            case .bool:
                guard isBool(value) else { warn(.wrongType, path); return nil }
                return value

            case .number(let range):
                guard let double = number(value) else { warn(.wrongType, path); return nil }
                let clamped = double.clamped(to: range)
                if clamped != double { warn(.clamped, path, Self.describe(value)) }
                return clamped

            case .animationPeriod(let range):
                guard let double = number(value) else { warn(.wrongType, path); return nil }
                if double < InterfacePresetSchema.minimumSafePeriod {
                    fail(.unsafeBlinkRate, path, Self.describe(value))
                    return nil
                }
                let clamped = double.clamped(to: range)
                if clamped != double { warn(.clamped, path, Self.describe(value)) }
                return clamped

            case .integer(let range):
                guard let int = integer(value) else { warn(.wrongType, path); return nil }
                let clamped = int.clamped(to: range)
                if clamped != int { warn(.clamped, path, Self.describe(value)) }
                return clamped

            case .choice(let allowed):
                guard let text = value as? String else { warn(.wrongType, path); return nil }
                guard allowed.contains(text) else { warn(.invalidValue, path, Self.describe(text)); return nil }
                return text

            case .hexColor:
                guard let text = value as? String else { warn(.wrongType, path); return nil }
                guard ThemePalette.parseHexColor(text) != nil else {
                    warn(.invalidValue, path, Self.describe(text)); return nil
                }
                return text.uppercased()

            case .attentionColor:
                guard let text = value as? String else { warn(.wrongType, path); return nil }
                let parsed = AttentionColor(encoded: text)
                // `AttentionColor` falls back to `status` for anything it does
                // not understand; here that fallback has to be reported.
                if parsed == .status, text != "status" {
                    warn(.invalidValue, path, Self.describe(text)); return nil
                }
                if case .custom = parsed, ThemePalette.parseHexColor(text) == nil {
                    warn(.invalidValue, path, Self.describe(text)); return nil
                }
                return parsed.encoded

            case .sound:
                guard let text = value as? String else { warn(.wrongType, path); return nil }
                guard InterfacePresetSchema.allowedSounds.contains(text) else {
                    warn(.invalidValue, path, Self.describe(text)); return nil
                }
                return text

            case .stopAfter:
                guard let text = value as? String else { warn(.wrongType, path); return nil }
                let parsed = AttentionStopAfter(encoded: text)
                if parsed == .never, text != "never" {
                    warn(.invalidValue, path, Self.describe(text)); return nil
                }
                if parsed.encoded != text {
                    let original = AttentionStopAfter.rawNumber(text)
                    let normalised = AttentionStopAfter.rawNumber(parsed.encoded)
                    if original != normalised { warn(.clamped, path, Self.describe(text)) }
                }
                return parsed.encoded

            case .hotkey:
                guard let object = value as? [String: Any] else { warn(.wrongType, path); return nil }
                for key in object.keys.sorted() where key != "keyCode" && key != "modifiers" {
                    warn(.unknownKey, "\(path).\(key)")
                }
                guard let keyCode = integer(object["keyCode"]), (0...127).contains(keyCode),
                      let modifiers = integer(object["modifiers"]), modifiers >= 0
                else { warn(.invalidValue, path); return nil }
                let binding = HotkeyBinding(keyCode: UInt16(keyCode), modifiers: UInt(modifiers))
                guard binding.isTextSafe else { warn(.invalidValue, path); return nil }
                return ["keyCode": Int(binding.keyCode), "modifiers": Int(binding.modifiers)]

            case .object(let fields, let fill):
                guard let object = value as? [String: Any] else { warn(.wrongType, path); return nil }
                var out: [String: Any] = [:]
                for key in object.keys.sorted() {
                    let child = "\(path).\(key)"
                    guard let field = fields[key] else {
                        warn(.unknownKey, child)
                        continue
                    }
                    if let cleaned = clean(object[key]!, as: field, path: child) {
                        out[key] = cleaned
                    }
                }
                if let fill {
                    for (key, value) in fill where out[key] == nil { out[key] = value }
                }
                return out

            case .map(let keys, let valueNode):
                guard let object = value as? [String: Any] else { warn(.wrongType, path); return nil }
                var out: [String: Any] = [:]
                for key in object.keys.sorted() {
                    let child = "\(path).\(key)"
                    guard keys.contains(key) else {
                        warn(.unknownKey, child)
                        continue
                    }
                    if let cleaned = clean(object[key]!, as: valueNode, path: child) {
                        out[key] = cleaned
                    }
                }
                return out

            case .list(let element, let maxCount):
                guard let list = value as? [Any] else { warn(.wrongType, path); return nil }
                var out: [Any] = []
                var seen: [String] = []
                for (index, item) in list.enumerated() {
                    let child = "\(path)[\(index)]"
                    guard out.count < maxCount else {
                        warn(.tooManyEntries, child)
                        break
                    }
                    guard let cleaned = clean(item, as: element, path: child) else { continue }
                    let key = "\(cleaned)"
                    if seen.contains(key) {
                        warn(.duplicateEntry, child)
                        continue
                    }
                    seen.append(key)
                    out.append(cleaned)
                }
                return out
            }
        }
    }
}

private extension AttentionStopAfter {
    /// The number in `cycles:N` / `seconds:N`, for telling a clamp from a
    /// mere reformatting (`seconds:5` → `seconds:5.0`).
    static func rawNumber(_ text: String) -> Double? {
        text.split(separator: ":", maxSplits: 1).last.flatMap { Double($0) }
    }
}
