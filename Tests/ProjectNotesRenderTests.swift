import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

/// The notes panel draws, empty and full, at the side column's narrowest width.
/// Set `UNCOIL_NOTES_SAMPLE_DIR` to also write PNGs for a look by eye.
@MainActor
final class ProjectNotesRenderTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-render-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func render(_ project: Project, name: String, width: CGFloat = 300) throws -> NSSize {
        let host = NSHostingView(rootView: ProjectNotesPanel(project: project)
            .frame(width: width)
            .padding(10)
            .background(Theme.bg))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        if let sampleDir = ProcessInfo.processInfo.environment["UNCOIL_NOTES_SAMPLE_DIR"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: sampleDir).appendingPathComponent("\(name).png"))
        }
        return size
    }

    func testEmptyPanelRendersWithinTheColumn() throws {
        let project = Project(name: "empty", rootPath: "/tmp/empty")
        ProjectNotesStore.install(ProjectNotesStore(projectID: project.id, dataDirectory: directory))
        defer { ProjectNotesStore.forget(projectID: project.id) }
        let size = try render(project, name: "notes-empty")
        XCTAssertLessThanOrEqual(size.width, 320.5)
        XCTAssertGreaterThan(size.height, 40)
    }

    func testSeededPanelRendersWithinTheColumn() throws {
        let project = Project(name: "demo", rootPath: "/tmp/demo")
        LaunchConfig.seedFixtureNotes(projectID: project.id, dataDirectory: directory)
        ProjectNotesStore.install(ProjectNotesStore(projectID: project.id, dataDirectory: directory))
        defer { ProjectNotesStore.forget(projectID: project.id) }
        XCTAssertEqual(ProjectNotesStore.shared(for: project.id).notes.count, 3)
        XCTAssertEqual(ProjectNotesStore.shared(for: project.id).notes.first?.title, "Staging setup",
                       "the pinned note comes first")
        let size = try render(project, name: "notes-seeded")
        XCTAssertLessThanOrEqual(size.width, 320.5, "long values truncate rather than widen the column")
    }

    func testPickerRenders() throws {
        let project = Project(name: "demo", rootPath: "/tmp/demo")
        LaunchConfig.seedFixtureNotes(projectID: project.id, dataDirectory: directory)
        ProjectNotesStore.install(ProjectNotesStore(projectID: project.id, dataDirectory: directory))
        defer { ProjectNotesStore.forget(projectID: project.id) }
        let vault = VaultStore(projectID: project.id, dataDirectory: directory, backend: InMemoryVaultBackend())
        LaunchConfig.seedFixtureVault(into: vault, allowedSession: nil)
        VaultStore.install(vault)
        defer { VaultStore.forget(projectID: project.id) }
        let record = SessionRecord(projectID: project.id, provider: .claude, accountID: nil, title: "claude")
        let host = NSHostingView(rootView: NotesPickerView(record: record, project: project) {}
            .environmentObject(SettingsStore(directory: directory))
            .environmentObject(SessionStore())
            .environmentObject(ProjectStore(directory: directory)))
        host.frame = NSRect(x: 0, y: 0, width: 440, height: 440)
        host.layoutSubtreeIfNeeded()
        if let sampleDir = ProcessInfo.processInfo.environment["UNCOIL_NOTES_SAMPLE_DIR"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: sampleDir).appendingPathComponent("notes-picker.png"))
        }
    }

    func testVaultPanelRendersWithinTheColumn() throws {
        let project = Project(name: "demo", rootPath: "/tmp/demo")
        let vault = VaultStore(projectID: project.id, dataDirectory: directory, backend: InMemoryVaultBackend())
        LaunchConfig.seedFixtureVault(into: vault, allowedSession: nil)
        VaultStore.install(vault)
        defer { VaultStore.forget(projectID: project.id) }
        XCTAssertEqual(vault.items.count, 4)
        let host = NSHostingView(rootView: ProjectVaultPanel(project: project)
            .frame(width: 300)
            .padding(10)
            .background(Theme.bg))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(size.width, 320.5)
        if let sampleDir = ProcessInfo.processInfo.environment["UNCOIL_NOTES_SAMPLE_DIR"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: sampleDir).appendingPathComponent("vault-panel.png"))
        }
    }

    /// The vault editor once drew wider than its sheet: the four-way access
    /// picker and the secret row pushed the content past the edge and the
    /// sheet clipped it on the left.
    func testVaultEditorFitsItsSheet() throws {
        let project = Project(name: "demo", rootPath: "/tmp/demo")
        let vault = VaultStore(projectID: project.id, dataDirectory: directory, backend: InMemoryVaultBackend())
        VaultStore.install(vault)
        defer { VaultStore.forget(projectID: project.id) }
        for target in [VaultEditTarget.new] {
            let host = NSHostingView(rootView: VaultItemEditorSheet(store: vault, project: project, target: target) {}
                .environmentObject(ProjectStore(directory: directory)))
            let size = host.fittingSize
            XCTAssertLessThanOrEqual(size.width, VaultItemEditorSheet.width + 0.5, "content must not widen the sheet")
            host.frame = NSRect(x: 0, y: 0, width: VaultItemEditorSheet.width, height: 620)
            host.layoutSubtreeIfNeeded()
            if let sampleDir = ProcessInfo.processInfo.environment["UNCOIL_NOTES_SAMPLE_DIR"] {
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: sampleDir).appendingPathComponent("vault-editor.png"))
            }
        }
    }

    func testNoteEditorFitsItsSheet() throws {
        let project = Project(name: "demo", rootPath: "/tmp/demo")
        LaunchConfig.seedFixtureNotes(projectID: project.id, dataDirectory: directory)
        let store = ProjectNotesStore(projectID: project.id, dataDirectory: directory)
        let note = try XCTUnwrap(store.notes.first)
        let host = NSHostingView(rootView: ProjectNoteEditorSheet(store: store, noteID: note.id) {})
        XCTAssertLessThanOrEqual(host.fittingSize.width, ProjectNoteEditorSheet.width + 0.5)
        host.frame = NSRect(x: 0, y: 0, width: ProjectNoteEditorSheet.width, height: 560)
        host.layoutSubtreeIfNeeded()
        if let sampleDir = ProcessInfo.processInfo.environment["UNCOIL_NOTES_SAMPLE_DIR"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: sampleDir).appendingPathComponent("note-editor.png"))
        }
    }

    func testNotesFixtureFlagIsUITestingOnly() {
        XCTAssertTrue(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-vault-fixture"]).vaultFixture)
        XCTAssertFalse(LaunchConfig(arguments: ["Uncoil", "-vault-fixture"]).vaultFixture)
        XCTAssertTrue(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-notes-fixture"]).notesFixture)
        XCTAssertFalse(LaunchConfig(arguments: ["Uncoil", "-notes-fixture"]).notesFixture)
    }

    func testOnlyWebLinksOpen() {
        XCTAssertNotNil(NoteLinks.openableURL(" https://example.com/a "))
        XCTAssertNil(NoteLinks.openableURL("file:///etc/passwd"))
        XCTAssertNil(NoteLinks.openableURL("javascript:alert(1)"))
        XCTAssertNil(NoteLinks.openableURL("not a url"))
    }

    func testTagsParseWithoutDuplicates() {
        XCTAssertEqual(ProjectNoteEditorSheet.parseTags(" env, #qa,ENV,, staging "), ["env", "qa", "staging"])
    }
}
