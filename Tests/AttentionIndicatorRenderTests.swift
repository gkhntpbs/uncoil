import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

/// The sidebar row, drawn offscreen with every indicator, to prove what the
/// eye would check: the row's height never changes (the outline view caches
/// it per kind), the mark is actually drawn inside the row, the dot and bar
/// stay clear of the content, and Reduce Motion draws the solid frame.
///
/// Set `TEST_RUNNER_UNCOIL_ATTENTION_SAMPLE_DIR` to a folder to write the PNGs.
@MainActor
final class AttentionIndicatorRenderTests: XCTestCase {
    private var root: URL!
    private var projects: ProjectStore!
    private var sessions: SessionStore!
    private var settings: SettingsStore!
    private var record: SessionRecord!
    private let width: CGFloat = 280
    /// A colour nothing else in the row uses, so its pixels are the mark's.
    private let probe: UInt32 = 0xFF00FF

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilAttentionRender-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        projects = ProjectStore(directory: root)
        let folder = root.appendingPathComponent("demo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try XCTUnwrap(projects.addProject(at: folder))
        record = projects.createSession(projectID: project.id, provider: .claude, accountID: nil, title: "claude: render")
        sessions = SessionStore()
        sessions.appIsActive = { false }
        sessions.scheduleAcknowledgementChecks = false
        settings = SettingsStore(directory: root)
    }

    override func tearDownWithError() throws {
        AttentionMotion.shared.settings = .default
        try? FileManager.default.removeItem(at: root)
    }

    private func use(_ kind: AttentionIndicatorKind?, _ change: (inout AttentionSettings) -> Void = { _ in }) {
        var value = AttentionSettings.default
        if let kind { value.indicator.kind = kind }
        value.indicator.dotSize = AttentionIndicatorSettings.dotSizeRange.upperBound
        value.indicator.barWidth = AttentionIndicatorSettings.barWidthRange.upperBound
        value.update(.permission) { $0.color = .custom(probe) }
        change(&value)
        AttentionMotion.shared.settings = value
        sessions.attentionSettings = { value }
    }

    private func row(depth: Int = 1) -> some View {
        SessionRowView(
            sessionID: record.id,
            depth: depth,
            isSelected: false,
            isMultiSelected: false,
            showsSelectionControl: false,
            selectedSessionIDs: .constant([]),
            actions: SidebarRowActions(
                openSessionWindow: { _ in }, customizeProject: { _ in }, applyBlueprint: { _ in },
                importSessions: { _ in }, createGroup: { _ in }, renameGroup: { _ in },
                renameSession: { _ in }, confirmDeleteSession: { _ in }, addProject: {},
                newScratchSession: { _ in }, closeScratch: {}
            )
        )
        .environmentObject(projects)
        .environmentObject(sessions)
        .environmentObject(settings)
        .background(Theme.sidebarSurface)
    }

    private func render<V: View>(
        _ view: V, name: String, height: CGFloat? = nil, width renderWidth: CGFloat? = nil
    ) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        let w = renderWidth ?? width
        let measured = height ?? RowHeight.measure(view, width: w)
        host.frame = NSRect(x: 0, y: 0, width: w, height: measured)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["UNCOIL_ATTENTION_SAMPLE_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    /// Pixels close to the probe colour, as (x, y) in bitmap coordinates.
    private func probePixels(_ rep: NSBitmapImageRep) -> [(x: Int, y: Int)] {
        var hits: [(Int, Int)] = []
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                // Magenta: red and blue together, green absent. No status
                // colour in the palette is anything like it.
                if c.redComponent - c.greenComponent > 0.2, c.blueComponent - c.greenComponent > 0.2,
                   abs(c.redComponent - c.blueComponent) < 0.25 {
                    hits.append((x, y))
                }
            }
        }
        return hits
    }

    func testEveryIndicatorKeepsTheFixedRowHeight() throws {
        use(nil)
        let plain = RowHeight.measure(row(), width: width)
        sessions.setStatus(.waitingForPermission, for: record.id)
        for kind in AttentionIndicatorKind.allCases {
            use(kind) { $0.indicator.borderWidth = 3; $0.indicator.glowRadius = 8 }
            let marked = RowHeight.measure(row(), width: width)
            XCTAssertEqual(marked, plain, accuracy: 0.01, "\(kind) changed the row height")
        }
    }

    func testEveryIndicatorIsDrawnInsideTheRow() throws {
        sessions.setStatus(.waitingForPermission, for: record.id)
        for kind in AttentionIndicatorKind.allCases {
            // At its strongest, so a faint wash is still measurable.
            use(kind) { $0.indicator.washOpacity = AttentionIndicatorSettings.washOpacityRange.upperBound }
            let rep = try render(row(), name: "attention-row-\(kind.rawValue)")
            let hits = probePixels(rep)
            if kind == .none {
                XCTAssertTrue(hits.isEmpty, "none drew something")
            } else {
                XCTAssertFalse(hits.isEmpty, "\(kind) drew nothing")
            }
        }
    }

    /// The bar and the dot sit in the gap before the content, clear of the
    /// provider mark — at every depth, at their largest size.
    func testTheBarAndTheDotStayClearOfTheContent() throws {
        sessions.setStatus(.waitingForPermission, for: record.id)
        let scale = CGFloat(try render(row(), name: "attention-scale").pixelsWide) / width
        for depth in [1, 2, 3] {
            for kind in [AttentionIndicatorKind.leadingBar, .dot] {
                use(kind)
                let rep = try render(row(depth: depth), name: "attention-\(kind.rawValue)-depth\(depth)")
                let hits = probePixels(rep)
                XCTAssertFalse(hits.isEmpty)
                let rightmost = CGFloat(hits.map(\.x).max() ?? 0) / scale
                // The row's box starts at the outer inset; the content at the
                // depth's leading padding inside it.
                let contentStart = SidebarIndent.outer + SidebarIndent.leading(depth: depth)
                XCTAssertLessThan(rightmost, contentStart, "\(kind) at depth \(depth) runs into the content")
            }
        }
    }

    func testReduceMotionRendersTheSolidFrame() throws {
        sessions.setStatus(.waitingForPermission, for: record.id)
        use(.borderAndWash) { $0.animation.curve = .step }
        let appearance = sessions.attentionAppearance(
            for: record.id,
            environment: AttentionEnvironment(reduceMotion: true)
        )
        XCTAssertFalse(appearance.animate, "Reduce Motion holds it still")
        let solid = try render(row(), name: "attention-solid")
        let reduced = try render(row().environment(\.attentionReducesMotion, true), name: "attention-reduced")
        XCTAssertEqual(
            solid.representation(using: .png, properties: [:]),
            reduced.representation(using: .png, properties: [:]),
            "the reduced row is the solid frame"
        )
    }

    func testAStillIndicatorSitsAtItsPeak() throws {
        let rest = AttentionIndicatorLayer(
            kind: .border, color: Color(hex: 0xFF00FF), indicator: .init(), borderLow: 0.2, borderHigh: 0.9,
            phase: 0, cornerRadius: 6, part: .foreground
        )
        let peak = AttentionIndicatorLayer(
            kind: .border, color: Color(hex: 0xFF00FF), indicator: .init(), borderLow: 0.2, borderHigh: 0.9,
            phase: 1, cornerRadius: 6, part: .foreground
        )
        let restPixels = probePixels(try render(rest.frame(width: width, height: 24), name: "attention-rest", height: 24))
        let peakPixels = probePixels(try render(peak.frame(width: width, height: 24), name: "attention-peak", height: 24))
        XCTAssertGreaterThan(peakPixels.count, restPixels.count, "the peak is the stronger frame")
    }

    func testVoiceOverHearsTheStateAndTheUnreadMark() {
        XCTAssertEqual(
            AttentionResolver.accessibilityValue(status: .waitingForPermission, unread: true),
            String(localized: "\(AgentSessionStatus.waitingForPermission.label), unread")
        )
        XCTAssertEqual(AttentionResolver.accessibilityValue(status: .idle, unread: false), AgentSessionStatus.idle.label)
    }

    // MARK: - Settings pane

    /// The pane and its preview, at the narrowest settings window and a roomy
    /// one: rendered so a person can look (with the sample folder set), and
    /// checked for the failure that matters here — the preview row growing or
    /// wrapping when the window is narrow.
    func testTheAttentionPaneRendersAtNarrowAndWideWidths() throws {
        use(nil)
        for paneWidth in [CGFloat(500), 760] {
            let page = AttentionSettingsPage()
                .environmentObject(settings)
                .frame(width: paneWidth, height: 2400)
            let host = NSHostingView(rootView: page)
            host.frame = NSRect(x: 0, y: 0, width: paneWidth, height: 2400)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            if let directory = ProcessInfo.processInfo.environment["UNCOIL_ATTENTION_SAMPLE_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("attention-pane-\(Int(paneWidth)).png"))
            }
        }

        let preview = AttentionPreviewRow(trigger: .permission, settings: .default)
        let narrow = RowHeight.measure(preview, width: 300)
        let wide = RowHeight.measure(preview, width: 700)
        XCTAssertEqual(narrow, wide, accuracy: 0.01, "the preview row wraps when narrow")
        for trigger in AttentionTrigger.allCases {
            let row = AttentionPreviewRow(trigger: trigger, settings: .default)
            XCTAssertEqual(RowHeight.measure(row, width: 300), narrow, accuracy: 0.01, "\(trigger)")
        }
    }

    func testTheTriggerRowAndChannelsFitTheNarrowestPane() throws {
        for trigger in AttentionTrigger.allCases {
            let row = AttentionTriggerRow(trigger: trigger, startsExpanded: true)
                .environmentObject(settings)
            // What the row picks when offered the narrowest pane's width: wider
            // than offered means something in it cannot shrink, and overflows.
            let fitted = NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: 460, height: 10_000))
            XCTAssertLessThanOrEqual(fitted.width, 460.5, "\(trigger) overflows the narrowest pane")
            _ = try render(
                row.background(Theme.panel), name: "attention-trigger-\(trigger.rawValue)",
                height: max(fitted.height, 40), width: 460
            )
        }
    }
}
