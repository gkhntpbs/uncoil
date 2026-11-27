import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

/// Renders the migration preview and the install approval sheet offscreen,
/// for looking at. Set `UNCOIL_MIGRATION_SAMPLE_DIR` to write the PNGs.
@MainActor
final class ProviderMigrationRenderTests: XCTestCase {
    private func write<V: View>(_ view: V, size: NSSize, name: String, to directory: String) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    func testSheetsRender() throws {
        guard let directory = ProcessInfo.processInfo.environment["UNCOIL_MIGRATION_SAMPLE_DIR"] else {
            throw XCTSkip("Set UNCOIL_MIGRATION_SAMPLE_DIR to write migration sheet samples")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(directory: root)
        settings.defaultProvider = .gemini
        settings.extraArguments = ["gemini": "--sandbox"]
        let projects = ProjectStore(directory: root)
        projects.addProject(at: root)
        let closed = projects.createSession(projectID: projects.projects[0].id, provider: .gemini, accountID: nil, title: "gemini: old task")
        projects.markSessionEnded(closed.id, exitCode: 0)
        _ = projects.createSession(projectID: projects.projects[0].id, provider: .gemini, accountID: nil, title: "gemini: still open")
        let sessions = SessionStore()
        let sheet = ProviderMigrationSheet(from: .gemini, to: .antigravity)
            .environmentObject(settings).environmentObject(projects).environmentObject(sessions)
        try write(sheet, size: NSSize(width: 620, height: 640), name: "migration.png", to: directory)
        let install = AgentInstallScriptSheet(script: .antigravity) {}
            .environmentObject(settings)
        try write(install, size: NSSize(width: 560, height: 320), name: "install.png", to: directory)
    }
}
