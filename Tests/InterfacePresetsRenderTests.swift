import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

/// The Interface Presets page and its sheets, drawn offscreen at the widths the
/// settings window actually gives them, to prove nothing runs past its edge.
///
/// Overflow is measured, not eyeballed: each piece reports the size SwiftUI
/// laid it out at, and a view wider than the space it was offered is a view
/// that draws outside it. Set `TEST_RUNNER_UNCOIL_PRESETS_SAMPLE_DIR` to a
/// folder to write the PNGs as well.
@MainActor
final class InterfacePresetsRenderTests: XCTestCase {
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

    /// Lays `view` out in `width` and returns the size it took, plus the
    /// rendered bitmap.
    private func layout<V: View>(
        _ view: V, width: CGFloat, height: CGFloat? = nil, name: String
    ) throws -> (size: CGSize, rep: NSBitmapImageRep) {
        let box = SizeBox()
        let measured = view
            .background(GeometryReader { proxy in
                Color.clear.preference(key: MeasuredSizeKey.self, value: proxy.size)
            })
            .onPreferenceChange(MeasuredSizeKey.self) { box.size = $0 }
        let framed = measured
            .frame(width: width, height: height, alignment: .topLeading)
            .background(Theme.bg)
        let host = NSHostingView(rootView: framed)
        let fitting = host.fittingSize
        host.frame = NSRect(x: 0, y: 0, width: width, height: height ?? max(fitting.height, 40))
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["UNCOIL_PRESETS_SAMPLE_DIR"] {
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return (box.size, rep)
    }

    private var longPreset: InterfacePreset {
        InterfacePreset(
            name: String(repeating: "Wide ", count: 12).trimmingCharacters(in: .whitespaces),
            description: String(repeating: "A description that keeps going. ", count: 8),
            settings: .defaults
        )
    }

    func testCardsStayInsideTheirRowAtEveryWidth() throws {
        for width: CGFloat in [300, 420, 560] {
            for (index, preset) in (InterfacePreset.builtIns + [longPreset]).enumerated() {
                let card = InterfacePresetCard(preset: preset, isApplied: true, isModified: true)
                let (size, _) = try layout(card, width: width, name: "card-\(Int(width))-\(index)")
                XCTAssertGreaterThan(size.height, 20, "\(preset.id) at \(width)")
                XCTAssertLessThanOrEqual(size.width, width + 0.5, "\(preset.id) overflows at \(width)")
            }
        }
    }

    func testTheImportReportFitsItsSheet() throws {
        let fixtures = InterfacePresetValidatorTests.fixtureDirectory
        for name in ["bad-values.json", "unsafe-blink.json", "valid-full.json", "excluded-keys.json"] {
            let validation = InterfacePresetValidator.validate(try Data(contentsOf: fixtures.appendingPathComponent(name)))
            let changes = validation.preset.map {
                InterfacePresetDiff.changes(from: .defaults, to: $0.settings)
            } ?? []
            let sheet = InterfacePresetImportSheet(
                fileName: "a-very-long-file-name-that-should-truncate-in-the-middle-\(name)",
                validation: validation, changes: changes, accept: { _ in }, cancel: {}
            )
            let (size, _) = try layout(sheet, width: 520, name: "import-\(name)")
            XCTAssertLessThanOrEqual(size.width, 520.5, name)
            XCTAssertLessThanOrEqual(size.height, 560, "\(name): the report scrolls instead of growing")
        }
    }

    func testTheSaveAndRenameSheetsFit() throws {
        let save = InterfacePresetSaveSheet(existingNames: [], save: { _, _, _, _ in }, cancel: {})
        let (saveSize, _) = try layout(save, width: 460, name: "save-sheet")
        XCTAssertLessThanOrEqual(saveSize.width, 460.5)
        let rename = InterfacePresetRenameSheet(name: longPreset.name, rename: { _ in }, cancel: {})
        let (renameSize, _) = try layout(rename, width: 380, name: "rename-sheet")
        XCTAssertLessThanOrEqual(renameSize.width, 380.5)
    }

    func testThePageRendersAtTheNarrowestAndAWideWindow() throws {
        _ = try store.createFromCurrent(name: longPreset.name, via: fixture.bridge)
        try store.apply(id: InterfacePreset.quietID, via: fixture.bridge)
        fixture.settings.updateAttention { $0.animation.enabled = true }
        for width: CGFloat in [490, 640] {
            let page = InterfacePresetsSettingsPage(store: store)
                .environmentObject(fixture.settings)
                .environmentObject(ThemeStore.shared)
            let (_, rep) = try layout(page, width: width, height: 1100, name: "page-\(Int(width))")
            // Something was drawn: more than one colour across the page.
            var colours = Set<Int>()
            for y in stride(from: 0, to: rep.pixelsHigh, by: 37) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 23) {
                    guard let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    colours.insert(Int(colour.redComponent * 255) << 16 | Int(colour.greenComponent * 255) << 8 | Int(colour.blueComponent * 255))
                }
            }
            XCTAssertGreaterThan(colours.count, 3, "page at \(width) drew nothing")
        }
    }
}

private final class SizeBox {
    var size: CGSize = .zero
}

private struct MeasuredSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value = CGSize(width: max(value.width, next.width), height: max(value.height, next.height))
    }
}
