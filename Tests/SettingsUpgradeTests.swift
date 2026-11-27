import XCTest
@testable import Uncoil

@MainActor
final class SettingsUpgradeTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-upgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testFutureAccountDoesNotResetSettingsOrOnboardingAndSurvivesSave() throws {
        let root = try directory()
        let account = AccountProfile(provider: .codex, name: "Work", directoryName: "work")
        var persisted = SettingsStore.Persisted()
        persisted.accounts = [account]
        persisted.onboardingVersion = OnboardingFlow.currentVersion
        persisted.onboardingCompletedSteps = ["accounts", "project"]
        persisted.preferredEditor = .zed
        persisted.defaultAccountByProvider = ["codex": account.id]
        let encoded = try JSONEncoder().encode(persisted)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var accounts = try XCTUnwrap(object["accounts"] as? [[String: Any]])
        var future = try XCTUnwrap(accounts.first)
        future["provider"] = "future-agent"
        future["id"] = UUID().uuidString
        accounts.append(future)
        object["accounts"] = accounts
        object["futureSetting"] = ["enabled": true]
        let original = try JSONSerialization.data(withJSONObject: object)
        let file = root.appendingPathComponent("settings.json")
        try original.write(to: file)
        let store = SettingsStore(directory: root)
        XCTAssertEqual(store.preferredEditor, .zed)
        XCTAssertFalse(store.shouldPresentOnboarding)
        XCTAssertEqual(store.defaultAccount(for: .codex)?.id, account.id)
        store.preferredEditor = .xcode
        store.save()
        let reloaded = SettingsStore(directory: root)
        XCTAssertEqual(reloaded.preferredEditor, .xcode)
        XCTAssertFalse(reloaded.shouldPresentOnboarding)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((saved["futureSetting"] as? [String: Bool])?["enabled"], true)
        XCTAssertEqual((saved["accounts"] as? [[String: Any]])?.filter { $0["provider"] as? String == "future-agent" }.count, 1)
        let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("settings-before-migration-") }
        XCTAssertFalse(backups.isEmpty)
        XCTAssertTrue(try backups.contains { try Data(contentsOf: $0) == original })
    }

    func testMissingLegacyFieldsAndUnsupportedPreferencePreserveOtherValues() throws {
        let root = try directory()
        let object: [String: Any] = ["preferredEditor": "future-editor", "onboardingVersion": OnboardingFlow.currentVersion, "optionAsMetaKey": true]
        let file = root.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let store = SettingsStore(directory: root)
        XCTAssertTrue(store.optionAsMetaKey)
        XCTAssertFalse(store.shouldPresentOnboarding)
        store.save()
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(saved["preferredEditor"] as? String, "future-editor")
        store.preferredEditor = .zed
        store.save()
        XCTAssertEqual(SettingsStore(directory: root).preferredEditor, .zed)
    }

    func testUnknownNestedPreferencesSurviveUnrelatedAndRelatedEdits() throws {
        let root = try directory()
        var persisted = SettingsStore.Persisted()
        persisted.menuBar = MenuBarPrefs()
        persisted.onboardingVersion = OnboardingFlow.currentVersion
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(persisted)) as? [String: Any])
        var menu = try XCTUnwrap(object["menuBar"] as? [String: Any])
        menu["futureMenuSetting"] = ["enabled": true]
        object["menuBar"] = menu
        let file = root.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let store = SettingsStore(directory: root)
        store.preferredEditor = .zed
        store.save()
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(((saved["menuBar"] as? [String: Any])?["futureMenuSetting"] as? [String: Bool])?["enabled"], true)
        store.menuBar.enabled.toggle()
        store.save()
        saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(((saved["menuBar"] as? [String: Any])?["futureMenuSetting"] as? [String: Bool])?["enabled"], true)
        XCTAssertEqual(SettingsStore(directory: root).menuBar.enabled, store.menuBar.enabled)
        XCTAssertFalse(SettingsStore(directory: root).shouldPresentOnboarding)
    }

    func testCorruptSettingsAreNeverOverwrittenByStartupOrSave() throws {
        let root = try directory()
        let file = root.appendingPathComponent("settings.json")
        let original = Data("{broken settings".utf8)
        try original.write(to: file)
        let store = SettingsStore(directory: root)
        store.save()
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    /// A settings.json written before `attention` existed: the old pair is
    /// read into the new model, and saving keeps writing the old pair beside
    /// it, so the build that wrote the file can still read it back.
    func testPreAttentionSettingsFileUpgradesAndStaysReadableForOlderBuilds() throws {
        let root = try directory()
        let file = root.appendingPathComponent("settings.json")
        let legacy: [String: Any] = [
            "attentionEmphasis": "full",
            "attentionStyle": ["markInput": false, "speed": 1.5, "intensity": 0.8, "inputLooksReady": false],
            "onboardingVersion": OnboardingFlow.currentVersion,
        ]
        try JSONSerialization.data(withJSONObject: legacy).write(to: file)

        let store = SettingsStore(directory: root)
        XCTAssertEqual(store.attentionEmphasis, .full)
        XCTAssertFalse(store.attention.rule(.input).mark)
        XCTAssertEqual(store.attention.animation.period, 1.2, accuracy: 0.0001)
        XCTAssertEqual(store.attentionStyle.speed, 1.5)
        XCTAssertEqual(store.attentionStyle.intensity, 0.8)

        store.updateAttention { $0.acknowledge.viewDwell = 1.5 }
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNotNil(saved["attention"])
        XCTAssertEqual(saved["attentionEmphasis"] as? String, "full", "the old key is still written")
        let style = try XCTUnwrap(saved["attentionStyle"] as? [String: Any])
        XCTAssertEqual(style["markInput"] as? Bool, false)
        XCTAssertEqual(style["speed"] as? Double, 1.5)

        // What an older build does with the file: decode its own keys and
        // ignore `attention` — the pair it finds is still the user's.
        let older = try JSONDecoder().decode(SettingsStore.Persisted.self, from: Data(contentsOf: file))
        XCTAssertEqual(older.attentionEmphasis, .full)
        XCTAssertEqual(older.attentionStyle?.markInput, false)

        let reloaded = SettingsStore(directory: root)
        XCTAssertEqual(reloaded.attention.acknowledge.viewDwell, 1.5)
        XCTAssertEqual(reloaded.attentionEmphasis, .full)
    }
}
