import XCTest
@testable import Uncoil

/// 4.2 — a provider raw value this build does not know (a newer build's, or
/// one left behind by a downgrade) must not take its siblings down with it,
/// and must survive the next save.
@MainActor
final class UnknownProviderDecodingTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("unknown-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: sessions.json (ProjectStore)

    func testSessionsFileWithAnUnknownProviderLoadsItsSiblingsAndKeepsTheRecord() throws {
        let root = try directory()
        let projectID = UUID()
        let known = SessionRecord(projectID: projectID, provider: .claude, accountID: nil, title: "claude: kept")
        let knownJSON = try object(JSONEncoder().encode(known))
        var future = knownJSON
        future["id"] = UUID().uuidString
        future["provider"] = "future-agent"
        future["title"] = "future: theirs"
        future["someNewField"] = ["nested": 1]
        let document: [String: Any] = [
            "schemaVersion": SessionRecord.currentMetadataVersion,
            "sessions": [knownJSON, future],
        ]
        let file = root.appendingPathComponent("sessions.json")
        try JSONSerialization.data(withJSONObject: document).write(to: file)

        let store = ProjectStore(directory: root)
        XCTAssertEqual(store.sessions.map(\.id), [known.id], "the sibling loads")
        XCTAssertEqual(store.preservedSessionRecords.count, 1)

        store.updateSession(known.id) { $0.title = "claude: renamed" }
        let saved = try object(Data(contentsOf: file))
        let records = try XCTUnwrap(saved["sessions"] as? [[String: Any]])
        XCTAssertEqual(records.count, 2)
        let kept = try XCTUnwrap(records.first { $0["provider"] as? String == "future-agent" })
        XCTAssertTrue(NSDictionary(dictionary: kept).isEqual(to: future), "the unknown record is unchanged")

        let reloaded = ProjectStore(directory: root)
        XCTAssertEqual(reloaded.sessions.first?.title, "claude: renamed")
        XCTAssertEqual(reloaded.preservedSessionRecords.count, 1)
    }

    func testTheLegacyBareArrayIsLenientToo() throws {
        let root = try directory()
        let known = SessionRecord(projectID: UUID(), provider: .codex, accountID: nil, title: "codex")
        var future = try object(JSONEncoder().encode(known))
        future["id"] = UUID().uuidString
        future["provider"] = "future-agent"
        let array: [Any] = [try object(JSONEncoder().encode(known)), future]
        try JSONSerialization.data(withJSONObject: array).write(to: root.appendingPathComponent("sessions.json"))
        let store = ProjectStore(directory: root)
        XCTAssertEqual(store.sessions.map(\.id), [known.id])
        XCTAssertEqual(store.preservedSessionRecords.count, 1)
    }

    func testAnAntigravitySessionRoundTrips() throws {
        let root = try directory()
        let store = ProjectStore(directory: root)
        store.addProject(at: root)
        let record = store.createSession(
            projectID: store.projects[0].id, provider: .antigravity, accountID: nil, title: "antigravity: new session"
        )
        XCTAssertEqual(ProjectStore(directory: root).sessions.first { $0.id == record.id }?.provider, .antigravity)
    }

    // MARK: settings.json (SettingsStore)

    func testUnknownPresetsLauncherAndDefaultProviderDoNotCostTheRest() throws {
        let root = try directory()
        var persisted = SettingsStore.Persisted()
        persisted.preferredEditor = .zed
        persisted.presets = [SessionPreset(id: "mine", name: "Mine", provider: .codex)]
        let encoded = try JSONEncoder().encode(persisted)
        var object = try object(encoded)
        var presets = try XCTUnwrap(object["presets"] as? [[String: Any]])
        var future = try XCTUnwrap(presets.first)
        future["id"] = "theirs"
        future["provider"] = "future-agent"
        presets.append(future)
        object["presets"] = presets
        object["launcher"] = ["order": ["claude", "future-agent", "codex"]]
        object["defaultProvider"] = "future-agent"
        object["providerBehaviors"] = ["future-agent": ["shiftEnterNewline": true]]
        let file = root.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        let store = SettingsStore(directory: root)
        XCTAssertEqual(store.preferredEditor, .zed)
        XCTAssertEqual(store.configuredPresets?.map(\.id), ["mine"], "the known preset loads")
        XCTAssertEqual(store.launcher.order, [.claude, .codex], "unknown launcher entries are skipped")
        XCTAssertEqual(store.defaultProvider, .claude, "falls back, rather than failing the file")

        store.preferredEditor = .xcode
        store.save()
        let saved = try self.object(Data(contentsOf: file))
        XCTAssertEqual(saved["defaultProvider"] as? String, "future-agent", "kept on save")
        XCTAssertEqual((saved["launcher"] as? [String: Any])?["order"] as? [String], ["claude", "future-agent", "codex"])
        XCTAssertEqual(
            (saved["presets"] as? [[String: Any]])?.compactMap { $0["id"] as? String }.sorted(),
            ["mine", "theirs"]
        )
        XCTAssertNotNil((saved["providerBehaviors"] as? [String: Any])?["future-agent"])

        // Changing the presets keeps the unknown one beside them.
        store.configuredPresets = [SessionPreset(id: "mine", name: "Mine 2", provider: .claude)]
        store.save()
        let again = try self.object(Data(contentsOf: file))
        XCTAssertEqual(
            (again["presets"] as? [[String: Any]])?.compactMap { $0["id"] as? String }.sorted(),
            ["mine", "theirs"]
        )
    }

    // MARK: Backups

    func testABackupOfAFileWithAnUnknownProviderRestoresAndLoads() throws {
        let root = try directory()
        let known = SessionRecord(projectID: UUID(), provider: .claude, accountID: nil, title: "claude")
        var future = try object(JSONEncoder().encode(known))
        future["id"] = UUID().uuidString
        future["provider"] = "future-agent"
        let original = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": SessionRecord.currentMetadataVersion,
            "sessions": [try object(JSONEncoder().encode(known)), future],
        ] as [String: Any])
        let file = root.appendingPathComponent("sessions.json")
        try original.write(to: file)
        let service = BackupService(
            dataDirectory: root,
            extensionLayout: ExtensionStoreLayout(root: root.appendingPathComponent("ext")),
            appVersion: "test"
        )
        let backup = service.build(contents: [.sessions])
        XCTAssertTrue(service.preview(backup).isRestorable)
        try Data("{}".utf8).write(to: file)
        try service.restore(backup)
        XCTAssertEqual(try Data(contentsOf: file), original, "byte for byte")
        let store = ProjectStore(directory: root)
        XCTAssertEqual(store.sessions.map(\.id), [known.id])
        XCTAssertEqual(store.preservedSessionRecords.count, 1)
    }

    func testTheMigrationLedgerIsABackupComponentWithItsOwnSchema() throws {
        let root = try directory()
        XCTAssertEqual(UncoilSchema.providerMigrations.fileName, "provider-migrations.json")
        XCTAssertEqual(UncoilSchema.providerMigrations.currentVersion, 1)
        XCTAssertEqual(BackupContent.providerMigrations.schema, .providerMigrations)
        XCTAssertTrue(BackupContent.defaults.contains(.providerMigrations))
        try ProviderMigrationLedger().save(dataDirectory: root)
        let service = BackupService(
            dataDirectory: root,
            extensionLayout: ExtensionStoreLayout(root: root.appendingPathComponent("ext")),
            appVersion: "test"
        )
        let backup = service.build(contents: [.providerMigrations])
        XCTAssertEqual(backup.entries.map(\.relativePath), ["provider-migrations.json"])
        XCTAssertEqual(backup.entries.first?.schemaVersion, 1)
        var future = backup
        future.entries[0].schemaVersion = 99
        XCTAssertFalse(service.preview(future).isRestorable, "a newer ledger is refused")
    }
}
