import XCTest
@testable import Uncoil

/// Stands in for `ThemeStore`, so no test writes the real `theme.json`.
@MainActor
final class FakeInterfaceTheme: InterfaceThemeTarget {
    var palette: ThemePalette = .dark
    var appearance: ThemeAppearance = .system

    func applyInterfaceTheme(_ section: InterfaceThemeSection) {
        appearance = section.appearance
        switch section.appearance {
        case .system: palette = .dark
        case .light, .dark:
            var next = section.palette ?? (section.appearance == .light ? .light : .dark)
            next.isLight = section.appearance == .light
            palette = next
        }
    }
}

/// A scratch data directory, settings store and defaults suite per test.
@MainActor
struct InterfacePresetFixture {
    let directory: URL
    let settings: SettingsStore
    let theme = FakeInterfaceTheme()
    let defaults: UserDefaults
    let suiteName: String

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilPresets-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = SettingsStore(directory: directory)
        suiteName = "UncoilPresetsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    var bridge: InterfaceSettingsBridge {
        InterfaceSettingsBridge(settings: settings, theme: theme, defaults: defaults)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Every included setting moved off its default, through the store's own
    /// setters.
    func customise() {
        settings.updateAttention {
            $0.animation.period = 2.2
            $0.animation.curve = .linear
            $0.indicator.kind = .leadingBar
            $0.update(.input) { $0.mark = false; $0.color = .custom(0x33AAFF) }
            $0.acknowledge.viewDwell = 1.5
        }
        settings.notifications.sound = "Glass"
        settings.notifications.setChannel(.banner, for: .turnCompleted, false)
        settings.notifications.quietHours.enabled = true
        settings.menuBar.iconStyle = .symbol
        settings.menuBar.set(.tasks, enabled: true)
        settings.setSidebarSessionLimit(10)
        defaults.set(false, forKey: InterfaceSettingsBridge.sidebarVisibleKey)
        defaults.set(300.0, forKey: InterfaceSettingsBridge.sidebarWidthKey)
        settings.restoreLauncherOrder([.terminal])
        settings.setOptionAsMetaKey(true)
        settings.setImagePasteMode(.agent)
        settings.terminalLinks.fileTarget = .finder
        settings.setShiftEnterNewline(true, for: .claude)
        settings.setUsageWarningsEnabled(false)
        settings.setUsageWarningThreshold(25)
        settings.setCommandPaletteHotkey(HotkeyBinding(keyCode: 35, modifiers: NSEventModifierCommandShift))
        theme.applyInterfaceTheme(InterfaceThemeSection(appearance: .light, palette: .light))
        settings.save()
    }
}

/// ⇧⌘, without importing AppKit into every test.
let NSEventModifierCommandShift: UInt = (1 << 20) | (1 << 17)

// MARK: - 2.8 Bridge

@MainActor
final class InterfaceSettingsBridgeTests: XCTestCase {
    func testCaptureEncodeDecodeApplyRoundTrips() throws {
        let source = InterfacePresetFixture()
        defer { source.cleanUp() }
        source.customise()
        let captured = source.bridge.capture()

        let data = try JSONEncoder().encode(captured)
        let decoded = try JSONDecoder().decode(InterfaceSettings.self, from: data)
        XCTAssertEqual(decoded, captured)

        let target = InterfacePresetFixture()
        defer { target.cleanUp() }
        XCTAssertNotEqual(target.bridge.capture(), captured)
        let report = target.bridge.apply(decoded)
        XCTAssertTrue(report.isEmpty, "\(report)")
        XCTAssertEqual(target.bridge.capture(), captured)

        // And it is on disk, not only in memory.
        let reloaded = SettingsStore(directory: target.directory)
        let afterReload = InterfaceSettingsBridge(settings: reloaded, theme: target.theme, defaults: target.defaults)
        XCTAssertEqual(afterReload.capture(), captured)
    }

    func testPartialApplyTouchesOnlyTheSectionsPresent() {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        fixture.customise()
        let before = fixture.bridge.capture()

        var quiet = AttentionSettings.default
        quiet.animation.enabled = false
        fixture.bridge.apply(InterfaceSettings(attention: quiet))

        let after = fixture.bridge.capture()
        XCTAssertEqual(after.attention, quiet)
        for section in InterfaceSection.allCases where section != .attention {
            XCTAssertEqual(
                after.restricted(to: [section]), before.restricted(to: [section]),
                "\(section.rawValue) must not change"
            )
        }
    }

    func testCapturedJSONNeverContainsAccountsOrPaths() throws {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        let account = fixture.settings.addAccount(provider: .claude, name: "Secret Work Account")
        fixture.settings.extraArguments = ["claude": "--very-private-flag"]
        fixture.settings.terminalLinks.browserBundleID = "com.example.private-browser"
        fixture.settings.setWorkingMode(.plan, for: .claude)
        let project = UUID()
        fixture.settings.notifications.perProject[project] = .init(enabled: false)
        fixture.settings.save()

        let json = try XCTUnwrap(String(data: JSONEncoder().encode(fixture.bridge.capture()), encoding: .utf8))
        for forbidden in [
            "accounts", account.id.uuidString, "Secret Work Account", "--very-private-flag",
            "extraArguments", "resolvedBinaries", "agentBinaryLocations", "browserBundleID",
            "com.example.private-browser", "workingMode", "perProject", project.uuidString,
            fixture.directory.path, "language", "onboarding",
        ] {
            XCTAssertFalse(json.contains(forbidden), "captured JSON contains \(forbidden)")
        }
    }

    func testApplyKeepsPerProjectEntriesWorkingModeAndBrowser() {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        let project = UUID()
        fixture.settings.notifications.perProject[project] = .init(enabled: false)
        fixture.settings.setWorkingMode(.plan, for: .claude)
        fixture.settings.terminalLinks.browserBundleID = "com.example.browser"

        fixture.bridge.apply(InterfaceSettings.defaults)

        XCTAssertEqual(fixture.settings.notifications.perProject[project]?.enabled, false)
        XCTAssertEqual(fixture.settings.workingMode(for: .claude), .plan)
        XCTAssertEqual(fixture.settings.terminalLinks.browserBundleID, "com.example.browser")
    }

    func testLauncherEntriesForAgentsNotInstalledAreSkipped() {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        XCTAssertFalse(fixture.settings.installedProviders.contains(.claude))

        let report = fixture.bridge.apply(InterfaceSettings(launcher: LauncherPrefs(order: [.claude, .terminal])))
        XCTAssertEqual(fixture.settings.launcher.order, [.terminal])
        XCTAssertEqual(report.skippedLauncherEntries, [.claude])

        // Nothing usable at all: the current strip stays.
        let second = fixture.bridge.apply(InterfaceSettings(launcher: LauncherPrefs(order: [.codex])))
        XCTAssertEqual(fixture.settings.launcher.order, [.terminal])
        XCTAssertEqual(second.skippedLauncherEntries, [.codex])
    }

    func testApplyGoesThroughTheStoresSoMirrorsFollow() {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        var attention = AttentionSettings.default
        attention.animation.period = 5
        fixture.bridge.apply(InterfaceSettings(attention: attention))
        XCTAssertEqual(AttentionMotion.shared.settings.animation.period, 5)
    }

    func testThemeSectionDropsAPaletteForSystemAndKeepsItForLightAndDark() throws {
        let system = InterfaceThemeSection(appearance: .system, palette: .light)
        XCTAssertNil(system.palette)
        var custom = ThemePalette.dark
        custom.highlight = 0x112233
        let dark = InterfaceThemeSection(appearance: .dark, palette: custom)
        let data = try JSONEncoder().encode(dark)
        let decoded = try JSONDecoder().decode(InterfaceThemeSection.self, from: data)
        XCTAssertEqual(decoded.palette?.highlight, 0x112233)
        XCTAssertEqual(decoded.palette, custom)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("#112233"), "colours travel as #RRGGBB: \(text)")
    }

    func testSeveralSettersInABatchWriteTheFileOnce() throws {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        let url = fixture.directory.appendingPathComponent("settings.json")
        fixture.settings.performBatch {
            fixture.settings.setUsageWarningThreshold(30)
            // Inside the batch nothing has reached the file yet.
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("\"usageWarningThreshold\":30"))
            fixture.settings.setSidebarSessionLimit(20)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("usageWarningThreshold"))
        XCTAssertTrue(text.contains("sidebarSessionLimit"))
    }
}

// MARK: - 2.8 Coverage

@MainActor
final class InterfaceSettingsCoverageTests: XCTestCase {
    func testEverySettingsKeyIsClassifiedAsIncludedOrExcluded() {
        let keys = SettingsStore.Persisted.CodingKeys.allCases.map(\.rawValue)
        let unclassified = keys.filter { InterfaceSettingsCoverage.disposition(of: $0) == nil }
        XCTAssertEqual(
            unclassified, [],
            "Decide whether each new settings.json key is an interface setting: add it to InterfaceSettingsCoverage.table"
        )
        let stale = Set(InterfaceSettingsCoverage.table.keys).subtracting(keys)
        XCTAssertEqual(stale, [], "the table names keys settings.json no longer has")
    }

    func testPersonalAndMachineKeysAreNeverIncluded() {
        for key in [
            "accounts", "defaultAccountByProvider", "defaultProvider", "resolvedBinaries",
            "agentBinaryLocations", "extraArguments", "presets", "sessionCapabilityDefaults",
            "uncoilAuto", "quotaOptimization", "permissionTimeoutMinutes", "sessionQuitBehavior",
            "transcriptRetentionPolicy", "preferredEditor", "language", "onboardingVersion",
            "onboardingCompletedSteps",
        ] {
            let disposition = InterfaceSettingsCoverage.disposition(of: key)
            XCTAssertNotNil(disposition, key)
            XCTAssertFalse(disposition?.isIncluded ?? true, "\(key) must be excluded")
        }
        XCTAssertNotNil(InterfaceSettingsCoverage.excludedFields["notifications.perProject"])
        XCTAssertNotNil(InterfaceSettingsCoverage.excludedFields["terminalLinks.browserBundleID"])
        XCTAssertNotNil(InterfaceSettingsCoverage.excludedFields["providerBehaviors.workingMode"])
    }

    func testEveryIncludedKeyLandsInASectionThatExists() {
        let sections = Set(InterfaceSettingsCoverage.table.values.compactMap { disposition -> InterfaceSection? in
            if case .included(let section) = disposition { return section }
            return nil
        })
        // Theme lives in theme.json, not settings.json.
        XCTAssertEqual(sections.union([.theme]), Set(InterfaceSection.allCases))
    }

    /// The validator's schema has to describe everything the app captures, or
    /// an export would lose settings on the way back in.
    func testTheSchemaDescribesEverythingTheAppCaptures() throws {
        let fixture = InterfacePresetFixture()
        defer { fixture.cleanUp() }
        fixture.customise()
        let captured = fixture.bridge.capture()
        let preset = InterfacePreset(name: "Everything", settings: captured)
        let validation = InterfacePresetValidator.validate(preset: preset)
        XCTAssertEqual(validation.issues, [])
        XCTAssertEqual(validation.preset?.settings, captured)

        let defaults = InterfacePresetValidator.validate(preset: InterfacePreset(name: "Defaults", settings: .defaults))
        XCTAssertEqual(defaults.issues, [])
        XCTAssertEqual(defaults.preset?.settings, .defaults)
    }

    func testExcludedSettingsKeysAreReportedByName() throws {
        let object: [String: Any] = [
            "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": "x", "name": "X",
            "settings": ["accounts": [], "language": ["interface": "tr"], "attention": [:]],
        ]
        let validation = InterfacePresetValidator.validate(object: object)
        XCTAssertTrue(validation.isAccepted)
        XCTAssertEqual(
            Set(validation.issues.map { "\($0.code.rawValue)@\($0.path)" }),
            ["excludedKey@settings.accounts", "excludedKey@settings.language"]
        )
    }
}

// MARK: - 2.9 Validator

final class InterfacePresetValidatorTests: XCTestCase {
    static let fixtureDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/presets", isDirectory: true)

    struct Expectation: Codable, Equatable {
        var accepted: Bool
        var issues: [String]
    }

    private func outcome(of data: Data) -> Expectation {
        let validation = InterfacePresetValidator.validate(data)
        return Expectation(
            accepted: validation.isAccepted,
            issues: validation.issues
                .map { "\($0.severity.rawValue):\($0.code.rawValue)@\($0.path)" }
                .sorted()
        )
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtureDirectory.appendingPathComponent(name))
    }

    /// Every fixture against `expected.json`: the client/server contract for
    /// the v1 schema. A new fixture without an expectation fails, so does an
    /// expectation without its fixture.
    func testGoldenFixtures() throws {
        let expectedURL = Self.fixtureDirectory.appendingPathComponent("expected.json")
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtureDirectory.path)
            .filter { $0.hasSuffix(".json") && $0 != "expected.json" }
            .sorted()
        XCTAssertGreaterThanOrEqual(names.count, 10)

        if ProcessInfo.processInfo.environment["UNCOIL_RECORD_PRESET_GOLDENS"] != nil {
            var recorded: [String: Expectation] = [:]
            for name in names { recorded[name] = outcome(of: try fixture(name)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recorded).write(to: expectedURL)
            return
        }

        let expected = try JSONDecoder().decode(
            [String: Expectation].self, from: Data(contentsOf: expectedURL)
        )
        XCTAssertEqual(Set(expected.keys), Set(names), "fixtures and expectations must match one to one")
        for name in names {
            XCTAssertEqual(outcome(of: try fixture(name)), expected[name], name)
        }
    }

    func testAValidFullPresetDecodesEveryValue() throws {
        let validation = InterfacePresetValidator.validate(try fixture("valid-full.json"))
        let preset = try XCTUnwrap(validation.preset)
        XCTAssertEqual(validation.issues, [])
        XCTAssertEqual(preset.id, "night-shift")
        XCTAssertEqual(preset.tags, ["dark", "calm"])
        XCTAssertEqual(preset.createdWith, InterfacePresetOrigin(version: "0.5.1", build: 12))
        XCTAssertEqual(preset.settings.sections, InterfaceSection.allCases)
        let attention = try XCTUnwrap(preset.settings.attention)
        XCTAssertEqual(attention.rule(.permission).color, .token(.warn))
        XCTAssertEqual(attention.rule(.input).color, .custom(0x33AAFF))
        XCTAssertEqual(attention.animation.stopAfter, .cycles(5))
        XCTAssertEqual(preset.settings.notifications?.isChannelOn(.banner, for: .turnCompleted), false)
        XCTAssertEqual(preset.settings.menuBar?.counters, ["waiting", "problems"])
        XCTAssertEqual(preset.settings.shortcuts?.commandPalette.keyCode, 40)
        XCTAssertEqual(preset.settings.theme?.palette?.highlight, 0xA78BFA)
        XCTAssertEqual(preset.settings.terminal?.shiftEnterNewline, ["claude": true])
    }

    func testAFileOverTheSizeCapIsRefusedBeforeParsing() {
        let padding = String(repeating: " ", count: InterfacePresetSchema.maximumBytes)
        let data = Data(#"{"schema":"uncoil.interface-preset",\#(padding)"version":1}"#.utf8)
        let validation = InterfacePresetValidator.validate(data)
        XCTAssertFalse(validation.isAccepted)
        XCTAssertEqual(validation.issues.map(\.code), [.tooLarge])
    }

    func testANewerVersionIsRefused() throws {
        let validation = InterfacePresetValidator.validate(try fixture("newer-version.json"))
        XCTAssertNil(validation.preset)
        XCTAssertEqual(validation.errors.map(\.code), [.unsupportedVersion])
    }

    func testTheBlinkFloorIsThreeFlashesASecond() {
        func validate(period: Double) -> InterfacePresetValidation {
            InterfacePresetValidator.validate(object: [
                "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": "p", "name": "P",
                "settings": ["attention": ["animation": ["period": period, "curve": "step"]]],
            ])
        }
        XCTAssertEqual(validate(period: 0.33).errors.map(\.code), [.unsafeBlinkRate])
        XCTAssertEqual(validate(period: 0.1).errors.map(\.code), [.unsafeBlinkRate])
        let floor = validate(period: 0.34)
        XCTAssertTrue(floor.isAccepted, "\(floor.issues)")
        // Still inside the app's own range, which starts a little higher.
        XCTAssertEqual(floor.preset?.settings.attention?.animation.period, AttentionAnimationSettings.periodRange.lowerBound)
        XCTAssertEqual(floor.warnings.map(\.code), [.clamped])
    }

    func testNameDescriptionAndTagLimits() {
        func validate(_ fields: [String: Any]) -> InterfacePresetValidation {
            var object: [String: Any] = [
                "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": "p", "name": "P",
                "settings": ["attention": ["markDirectedSessions": false]],
            ]
            for (key, value) in fields { object[key] = value }
            return InterfacePresetValidator.validate(object: object)
        }
        XCTAssertTrue(validate(["name": String(repeating: "a", count: 60)]).isAccepted)
        XCTAssertEqual(validate(["name": String(repeating: "a", count: 61)]).errors.map(\.code), [.invalidName])
        XCTAssertEqual(validate(["name": "   "]).errors.map(\.code), [.invalidName])
        XCTAssertEqual(validate(["name": "Two\nlines"]).errors.map(\.code), [.invalidName])
        XCTAssertEqual(validate(["name": "Hidden\u{202E}mark"]).errors.map(\.code), [.invalidName])
        XCTAssertTrue(validate(["description": String(repeating: "d", count: 280)]).isAccepted)
        XCTAssertEqual(validate(["description": String(repeating: "d", count: 281)]).errors.map(\.code), [.invalidDescription])
        XCTAssertTrue(validate(["tags": (0..<8).map { "t\($0)" }]).isAccepted)
        XCTAssertEqual(validate(["tags": (0..<9).map { "t\($0)" }]).errors.map(\.code), [.invalidTags])
        XCTAssertEqual(validate(["tags": [String(repeating: "t", count: 25)]]).errors.map(\.code), [.invalidTags])
        XCTAssertTrue(validate(["tags": [String(repeating: "t", count: 24)]]).isAccepted)
        XCTAssertEqual(validate(["tags": ["Calm", "calm"]]).preset?.tags, ["Calm"])
    }

    func testOnlyAllowListedSoundsAreKept() throws {
        let validation = InterfacePresetValidator.validate(try fixture("bad-values.json"))
        let notifications = try XCTUnwrap(validation.preset?.settings.notifications)
        XCTAssertEqual(notifications.sound, "default", "a path is not a sound")
        XCTAssertNil(notifications.prefs(for: .permission).sound)
        for sound in InterfacePresetSchema.allowedSounds {
            let ok = InterfacePresetValidator.validate(object: [
                "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": "s", "name": "S",
                "settings": ["notifications": ["sound": sound]],
            ])
            XCTAssertEqual(ok.issues, [], sound)
        }
    }

    func testColoursAreRangeChecked() throws {
        let validation = InterfacePresetValidator.validate(try fixture("bad-values.json"))
        let preset = try XCTUnwrap(validation.preset)
        XCTAssertEqual(preset.settings.theme?.palette?.bg, ThemePalette.dark.bg, "an invalid colour keeps the preset's base")
        XCTAssertEqual(preset.settings.attention?.rule(.input).color, .status)
        XCTAssertNil(ThemePalette.parseHexColor("#1234567"))
        XCTAssertNil(ThemePalette.parseHexColor("123456"))
        XCTAssertNil(ThemePalette.parseHexColor("#-12345"))
        XCTAssertEqual(ThemePalette.parseHexColor("#ffAA00"), 0xFFAA00)
    }

    func testUnknownKeysAreDroppedAndReported() throws {
        let validation = InterfacePresetValidator.validate(try fixture("unknown-keys.json"))
        XCTAssertTrue(validation.isAccepted)
        let preset = try XCTUnwrap(validation.preset)
        XCTAssertEqual(preset.settings.sections, [.attention])
        let reencoded = try XCTUnwrap(String(data: preset.exportData(), encoding: .utf8))
        for dropped in ["author", "futureSection", "sparkle", "telepathy", "glitter"] {
            XCTAssertFalse(reencoded.contains(dropped), dropped)
        }
    }

    func testNumbersAreClampedNotRefused() throws {
        let validation = InterfacePresetValidator.validate(try fixture("clamped-numbers.json"))
        let settings = try XCTUnwrap(validation.preset?.settings)
        XCTAssertEqual(settings.attention?.rule(.permission).priority, 100)
        XCTAssertEqual(settings.attention?.indicator.borderWidth, 3)
        XCTAssertEqual(settings.attention?.indicator.washOpacity, 0)
        XCTAssertEqual(settings.attention?.animation.maxSimultaneous, 200)
        XCTAssertEqual(settings.attention?.animation.stopAfter, .seconds(600))
        XCTAssertEqual(settings.attention?.acknowledge.viewDwell, 5)
        XCTAssertEqual(settings.sidebar?.width, 120)
        XCTAssertEqual(settings.sidebar?.sessionLimit, 0)
        XCTAssertEqual(settings.usageDisplay?.warningThreshold, 1)
        XCTAssertEqual(settings.notifications?.reminders.intervalMinutes, 1)
    }

    func testLowContrastIsAWarningNotARefusal() throws {
        let validation = InterfacePresetValidator.validate(try fixture("low-contrast.json"))
        XCTAssertTrue(validation.isAccepted)
        XCTAssertEqual(validation.warnings.map(\.code), [.lowContrast])
        XCTAssertTrue(ThemePalette.dark.contrastFailures.isEmpty, "the shipped palette must not warn")
    }

    func testTamperedFilesAreRejected() throws {
        XCTAssertEqual(InterfacePresetValidator.validate(try fixture("not-json.json")).errors.map(\.code), [.notJSON])
        XCTAssertEqual(InterfacePresetValidator.validate(Data("[1,2]".utf8)).errors.map(\.code), [.notAnObject])
        XCTAssertEqual(InterfacePresetValidator.validate(try fixture("wrong-schema.json")).errors.map(\.code), [.wrongSchema])
        XCTAssertEqual(InterfacePresetValidator.validate(try fixture("empty-settings.json")).errors.map(\.code), [.emptySettings])
    }

    func testEveryBuiltInIsItselfAValidPreset() throws {
        for preset in InterfacePreset.builtIns {
            let validation = InterfacePresetValidator.validate(preset: preset)
            XCTAssertEqual(validation.issues, [], preset.id)
            XCTAssertEqual(validation.preset, preset, preset.id)
            XCTAssertLessThanOrEqual(preset.name.count, InterfacePresetSchema.maximumNameLength)
            XCTAssertLessThanOrEqual(preset.description.count, InterfacePresetSchema.maximumDescriptionLength)
            let period = preset.settings.attention?.animation.period ?? 1
            XCTAssertGreaterThanOrEqual(period, InterfacePresetSchema.minimumSafePeriod, preset.id)
        }
    }

    func testThePayloadHasNoFreeTextField() throws {
        // Walk the schema: outside the envelope's name, description and tags,
        // nothing accepts an arbitrary string.
        func check(_ node: InterfacePresetSchemaNode, _ path: String) {
            switch node {
            case .object(let fields, _):
                for (key, child) in fields { check(child, "\(path).\(key)") }
            case .map(_, let value): check(value, "\(path).*")
            case .list(let element, _): check(element, "\(path)[]")
            case .bool, .number, .integer, .choice, .hexColor, .attentionColor, .sound,
                 .stopAfter, .animationPeriod, .hotkey, .excluded:
                break
            }
        }
        check(InterfacePresetSchema.settings, "settings")
        // `choice`, `sound` and colours are closed sets or fixed formats; the
        // check above would fail to compile if a free `.string` case existed.
    }
}

// MARK: - 2.10 Store

@MainActor
final class InterfacePresetStoreTests: XCTestCase {
    private var fixture: InterfacePresetFixture!
    private var store: InterfacePresetStore!

    override func setUp() async throws {
        try await super.setUp()
        fixture = InterfacePresetFixture()
        store = InterfacePresetStore(directory: fixture.directory)
    }

    override func tearDown() async throws {
        fixture.cleanUp()
        try await super.tearDown()
    }

    func testTheBuiltInsAreThere() {
        XCTAssertEqual(store.presets.map(\.id), [
            InterfacePreset.defaultID, InterfacePreset.quietID, InterfacePreset.permissionOnlyID,
            InterfacePreset.loudID, InterfacePreset.reducedMotionID,
        ])
        XCTAssertEqual(InterfacePreset.quiet.name, "Quiet (long-lived sessions)")
        XCTAssertTrue(store.presets.allSatisfy(\.isBuiltIn))
        XCTAssertEqual(InterfacePreset.defaultPreset.settings, .defaults)
        XCTAssertEqual(InterfacePreset.quiet.settings.sections, [.attention, .notifications])
    }

    /// The one that matters for people who keep many sessions open.
    func testQuietIsQuiet() throws {
        let settings = InterfacePreset.quiet.settings
        let attention = try XCTUnwrap(settings.attention)
        let notifications = try XCTUnwrap(settings.notifications)
        XCTAssertFalse(attention.animation.enabled, "no motion")
        XCTAssertFalse(attention.animation.animateWorkingOrb)
        XCTAssertFalse(attention.animation.pulseWaitingOrb)
        XCTAssertFalse(attention.rule(.input).mark, "input is not marked")
        XCTAssertFalse(attention.rule(.turnDone).mark, "turn done is not marked")
        XCTAssertTrue(attention.rule(.permission).mark)
        XCTAssertTrue(attention.rule(.problem).mark)
        XCTAssertEqual(attention.acknowledge.mode, .onView, "clear when viewed")
        for event in NotificationEvent.allCases {
            XCTAssertEqual(
                notifications.isChannelOn(.banner, for: event),
                event == .permission || event == .problem,
                "banner for \(event.rawValue)"
            )
            XCTAssertFalse(notifications.isChannelOn(.sound, for: event), "no sound for \(event.rawValue)")
        }
        XCTAssertEqual(notifications.sound, "none")
    }

    func testPermissionOnlyAndReducedMotion() throws {
        XCTAssertTrue(try XCTUnwrap(InterfacePreset.permissionOnly.settings.attention).isPermissionOnly)
        let calm = try XCTUnwrap(InterfacePreset.reducedMotion.settings.attention)
        XCTAssertFalse(calm.animation.enabled)
        XCTAssertFalse(calm.scope.sidebarRows.motion)
        XCTAssertGreaterThan(try XCTUnwrap(InterfacePreset.loud.settings.attention).indicator.borderWidth, 1)
    }

    func testApplyThenUndoRestoresWhatWasThere() throws {
        fixture.customise()
        let before = fixture.bridge.capture()

        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)
        XCTAssertEqual(fixture.settings.attention, InterfacePreset.quiet.settings.attention)
        XCTAssertEqual(store.applied?.presetID, InterfacePreset.quietID)
        XCTAssertFalse(store.isModified(current: fixture.bridge.capture()))
        XCTAssertNotNil(store.undo)

        XCTAssertTrue(store.undoLastApply(via: fixture.bridge))
        XCTAssertEqual(fixture.bridge.capture(), before)
        XCTAssertNil(store.applied)
        XCTAssertFalse(store.undoLastApply(via: fixture.bridge), "one step only")
    }

    func testUndoReturnsToThePreviouslyAppliedPreset() throws {
        try store.apply(id: InterfacePreset.loudID, via: fixture.bridge)
        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)
        store.undoLastApply(via: fixture.bridge)
        XCTAssertEqual(store.applied?.presetID, InterfacePreset.loudID)
        XCTAssertEqual(fixture.settings.attention, InterfacePreset.loud.settings.attention)
        XCTAssertFalse(store.isModified(current: fixture.bridge.capture()))
    }

    func testModifiedTracksOnlyTheSectionsThePresetCovers() throws {
        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)
        // A section Quiet does not carry: not a modification of Quiet.
        fixture.settings.setSidebarSessionLimit(20)
        XCTAssertFalse(store.isModified(current: fixture.bridge.capture()))
        // One it does.
        fixture.settings.updateAttention { $0.animation.enabled = true }
        XCTAssertTrue(store.isModified(current: fixture.bridge.capture()))
        // Re-applying clears it.
        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)
        XCTAssertFalse(store.isModified(current: fixture.bridge.capture()))
    }

    func testCreateRenameDuplicateDelete() throws {
        fixture.customise()
        let mine = try store.createFromCurrent(name: "  Mine  ", tags: ["work"], via: fixture.bridge)
        XCTAssertEqual(mine.name, "Mine")
        XCTAssertFalse(mine.isBuiltIn)
        XCTAssertEqual(mine.settings, fixture.bridge.capture())
        XCTAssertEqual(store.applied?.presetID, mine.id)
        XCTAssertFalse(store.isModified(current: fixture.bridge.capture()))

        try store.rename(id: mine.id, to: "Renamed")
        XCTAssertEqual(store.preset(id: mine.id)?.name, "Renamed")
        XCTAssertThrowsError(try store.rename(id: mine.id, to: String(repeating: "x", count: 61)))
        XCTAssertThrowsError(try store.rename(id: InterfacePreset.quietID, to: "Mine")) {
            XCTAssertEqual($0 as? InterfacePresetStore.StoreError, .builtInIsReadOnly)
        }

        let copy = try store.duplicate(id: InterfacePreset.quietID)
        XCTAssertFalse(copy.isBuiltIn)
        XCTAssertEqual(copy.settings, InterfacePreset.quiet.settings)
        XCTAssertNotEqual(copy.name, InterfacePreset.quiet.name)
        let second = try store.duplicate(id: InterfacePreset.quietID)
        XCTAssertNotEqual(second.name, copy.name, "names stay unique")

        XCTAssertThrowsError(try store.delete(id: InterfacePreset.defaultID))
        try store.delete(id: mine.id)
        XCTAssertNil(store.preset(id: mine.id))
        XCTAssertNil(store.applied, "the applied preset is gone with it")
        XCTAssertEqual(store.userPresets.count, 2)
    }

    func testOnlySelectedSectionsAreSaved() throws {
        let partial = try store.createFromCurrent(name: "Just attention", sections: [.attention], via: fixture.bridge)
        XCTAssertEqual(partial.settings.sections, [.attention])
    }

    func testPresetsAndTheAppliedRecordSurviveARelaunch() throws {
        let mine = try store.createFromCurrent(name: "Kept", via: fixture.bridge)
        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)

        let reopened = InterfacePresetStore(directory: fixture.directory)
        XCTAssertEqual(reopened.userPresets, [mine])
        XCTAssertEqual(reopened.applied?.presetID, InterfacePreset.quietID)
        XCTAssertFalse(reopened.isModified(current: fixture.bridge.capture()))
        XCTAssertNil(reopened.undo, "undo does not outlive the process")

        let text = try String(contentsOf: reopened.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"schemaVersion\" : 1"), text)
        XCTAssertEqual(reopened.fileURL.lastPathComponent, "interface-presets.json")
    }

    func testExportThenImportRoundTrips() throws {
        let mine = try store.createFromCurrent(name: "Travels", description: "Across Macs.", via: fixture.bridge)
        let data = try store.exportData(id: mine.id)
        XCTAssertEqual(try store.exportData(id: mine.id), data, "exports are byte-stable")

        let other = InterfacePresetFixture()
        defer { other.cleanUp() }
        let elsewhere = InterfacePresetStore(directory: other.directory)
        let review = elsewhere.review(data)
        XCTAssertTrue(review.isAccepted, "\(review.issues)")
        let imported = try elsewhere.importPreset(review)
        XCTAssertEqual(imported.settings, mine.settings)
        XCTAssertEqual(imported.name, "Travels")
        try elsewhere.apply(id: imported.id, via: other.bridge)
        XCTAssertEqual(other.bridge.capture(), mine.settings)
    }

    func testImportNeverReplacesAnything() throws {
        let data = try store.exportData(id: InterfacePreset.quietID)
        let first = try store.importPreset(store.review(data))
        XCTAssertFalse(first.isBuiltIn, "a built-in id is not taken over")
        XCTAssertNotEqual(first.name, InterfacePreset.quiet.name)
        let second = try store.importPreset(store.review(try store.exportData(id: first.id)))
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertNotEqual(second.name, first.name)
        XCTAssertEqual(store.userPresets.count, 2)
    }

    func testARejectedFileCannotBeImported() throws {
        let tampered = try Data(contentsOf: InterfacePresetValidatorTests.fixtureDirectory
            .appendingPathComponent("unsafe-blink.json"))
        let review = store.review(tampered)
        XCTAssertFalse(review.isAccepted)
        XCTAssertThrowsError(try store.importPreset(review))
        XCTAssertTrue(store.userPresets.isEmpty)
    }

    func testAHandEditedLibraryIsRevalidatedOnLoad() throws {
        _ = try store.createFromCurrent(name: "Good", via: fixture.bridge)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        var payload = try XCTUnwrap(root["payload"] as? [String: Any])
        var presets = try XCTUnwrap(payload["presets"] as? [[String: Any]])
        presets.append([
            "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": "strobe", "name": "Strobe",
            "settings": ["attention": ["animation": ["period": 0.1]]],
        ])
        presets.append([
            "schema": InterfacePreset.schemaIdentifier, "version": 1, "id": InterfacePreset.quietID,
            "name": "Fake quiet", "settings": ["attention": [:]],
        ])
        payload["presets"] = presets
        root["payload"] = payload
        try JSONSerialization.data(withJSONObject: root).write(to: store.fileURL)

        let reopened = InterfacePresetStore(directory: fixture.directory)
        XCTAssertEqual(reopened.userPresets.map(\.name), ["Good"])
        XCTAssertEqual(reopened.preset(id: InterfacePreset.quietID), InterfacePreset.quiet)
    }

    func testAnUnreadableLibraryIsKeptAside() throws {
        try Data("{ not json".utf8).write(to: store.fileURL)
        let reopened = InterfacePresetStore(directory: fixture.directory)
        XCTAssertTrue(reopened.userPresets.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("interface-presets-unreadable-") }, "\(names)")
    }

    func testAFutureLibraryIsNotHalfRead() throws {
        try Data(#"{"schemaVersion":2,"payload":{"presets":[]}}"#.utf8).write(to: store.fileURL)
        let reopened = InterfacePresetStore(directory: fixture.directory)
        XCTAssertTrue(reopened.userPresets.isEmpty)
    }

    func testTheChangeSummaryNamesWhatMoves() throws {
        let changes = InterfacePresetDiff.changes(from: .defaults, to: InterfacePreset.quiet.settings)
        XCTAssertEqual(changes.map(\.section), [.attention, .notifications])
        let attention = try XCTUnwrap(changes.first { $0.section == .attention })
        XCTAssertTrue(attention.paths.contains("animation.enabled"), "\(attention.paths)")
        XCTAssertTrue(attention.paths.contains("rules.input.mark"), "\(attention.paths)")
        XCTAssertEqual(InterfacePresetDiff.changes(from: .defaults, to: InterfacePreset.defaultPreset.settings), [])
        // Taking an override away is a change too.
        let back = InterfacePresetDiff.changes(from: InterfacePreset.quiet.settings, to: .defaults)
        XCTAssertTrue(back.contains { $0.section == .notifications && $0.paths.contains { $0.hasPrefix("events.input") } })
    }

    func testInterfacePresetsHaveTheirOwnSchemaEntry() {
        XCTAssertEqual(UncoilSchema.interfacePresets.fileName, "interface-presets.json")
        XCTAssertEqual(UncoilSchema.interfacePresets.currentVersion, 1)
        XCTAssertNotEqual(UncoilSchema.interfacePresets.fileName, UncoilSchema.presets.fileName)
    }
}
