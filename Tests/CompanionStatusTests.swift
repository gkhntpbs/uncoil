import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

// The Watch & iPhone connection status: the state table, the presence route,
// staleness, the menu and sidebar models, and the footer drawn offscreen.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func device(_ name: String = "Phone", seen: Date? = nil) -> CompanionDevice {
    CompanionDevice(id: UUID(), name: name, tokenHash: "x", createdAt: t0.addingTimeInterval(-86_400), lastSeenAt: seen)
}

private func report(
    paired: Bool? = true, installed: Bool? = true, reachable: Bool? = false,
    app: CompanionAppState = .active, at date: Date = t0
) -> CompanionPresenceRecord {
    CompanionPresenceRecord(
        presence: CompanionPresence(watchPaired: paired, watchAppInstalled: installed, watchReachable: reachable, appState: app),
        receivedAt: date
    )
}

// MARK: - State table

final class CompanionConnectionStateTests: XCTestCase {
    private func summary(
        enabled: Bool = true,
        run: CompanionBridge.RunState = .running(port: 7860),
        devices: [CompanionDevice],
        connected: [UUID] = [],
        presence: [UUID: CompanionPresenceRecord] = [:],
        now: Date = t0
    ) -> CompanionConnectionSummary? {
        CompanionConnectionSummary.make(
            enabled: enabled, runState: run, devices: devices,
            connected: Set(connected), presence: presence, now: now
        )
    }

    func testSwitchedOffIsHiddenWhateverElseIsTrue() {
        let phone = device()
        for run in [CompanionBridge.RunState.off, .starting, .running(port: 7860), .failed("x")] {
            XCTAssertNil(summary(enabled: false, run: run, devices: [phone], connected: [phone.id]))
        }
    }

    /// Every row of the table in `CompanionConnectionSummary`'s doc comment.
    func testTheFullStateTable() {
        let a = device("A"), b = device("B")
        struct Row {
            var line: Int
            var run: CompanionBridge.RunState
            var devices: [CompanionDevice]
            var connected: [UUID]
            var presence: [UUID: CompanionPresenceRecord]
            var health: CompanionHealth
            var reason: CompanionStatusReason
        }
        let rows: [Row] = [
            // Failures: red, whatever the devices.
            Row(line: #line, run: .failed("ports"), devices: [], connected: [], presence: [:],
                health: .failed, reason: .bridgeFailed("ports")),
            Row(line: #line, run: .failed("ports"), devices: [a], connected: [], presence: [:],
                health: .failed, reason: .bridgeFailed("ports")),
            // Not listening yet.
            Row(line: #line, run: .off, devices: [a], connected: [], presence: [:],
                health: .degraded, reason: .bridgeStarting),
            Row(line: #line, run: .starting, devices: [], connected: [], presence: [:],
                health: .degraded, reason: .bridgeStarting),
            // Running.
            Row(line: #line, run: .running(port: 7860), devices: [], connected: [], presence: [:],
                health: .degraded, reason: .pairingNeeded),
            Row(line: #line, run: .running(port: 7860), devices: [a, b], connected: [], presence: [:],
                health: .degraded, reason: .noDeviceConnected),
            // Connected, watch per report.
            Row(line: #line, run: .running(port: 7860), devices: [a], connected: [a.id], presence: [:],
                health: .good, reason: .connected),   // older phone: unknown is not a problem
            Row(line: #line, run: .running(port: 7860), devices: [a], connected: [a.id],
                presence: [a.id: report(reachable: true)], health: .good, reason: .connected),
            Row(line: #line, run: .running(port: 7860), devices: [a], connected: [a.id],
                presence: [a.id: report(reachable: false)], health: .good, reason: .connected),
            Row(line: #line, run: .running(port: 7860), devices: [a], connected: [a.id],
                presence: [a.id: report(paired: false, installed: nil, reachable: nil)], health: .good, reason: .connected),
            Row(line: #line, run: .running(port: 7860), devices: [a], connected: [a.id],
                presence: [a.id: report(installed: false)], health: .degraded, reason: .watchAppMissing),
            // Two phones: one healthy connected phone is enough.
            Row(line: #line, run: .running(port: 7860), devices: [a, b], connected: [a.id, b.id],
                presence: [a.id: report(installed: false), b.id: report(reachable: true)],
                health: .good, reason: .connected),
            Row(line: #line, run: .running(port: 7860), devices: [a, b], connected: [a.id, b.id],
                presence: [a.id: report(installed: false), b.id: report(installed: false)],
                health: .degraded, reason: .watchAppMissing),
            // A disconnected phone's report does not count either way.
            Row(line: #line, run: .running(port: 7860), devices: [a, b], connected: [a.id],
                presence: [a.id: report(installed: false), b.id: report(reachable: true)],
                health: .degraded, reason: .watchAppMissing),
        ]
        for row in rows {
            let result = summary(run: row.run, devices: row.devices, connected: row.connected, presence: row.presence)
            XCTAssertEqual(result?.health, row.health, "row at line \(row.line)")
            XCTAssertEqual(result?.reason, row.reason, "row at line \(row.line)")
        }
    }

    func testDeviceUnseenForALongTimeIsYellowNotRed() {
        let old = device(seen: t0.addingTimeInterval(-90 * 86_400))
        let result = summary(devices: [old], now: t0)
        XCTAssertEqual(result?.health, .degraded)
        XCTAssertEqual(result?.reason, .noDeviceConnected)
    }

    func testWatchStateFromAReport() {
        XCTAssertEqual(CompanionWatchState(nil), .unknown)
        XCTAssertEqual(CompanionWatchState(report(paired: nil).presence), .unknown)
        XCTAssertEqual(CompanionWatchState(report(paired: false).presence), .noWatch)
        XCTAssertEqual(CompanionWatchState(report(installed: nil).presence), .unknown)
        XCTAssertEqual(CompanionWatchState(report(installed: false).presence), .appNotInstalled)
        XCTAssertEqual(CompanionWatchState(report(reachable: false).presence), .notReachable)
        XCTAssertEqual(CompanionWatchState(report(reachable: nil).presence), .notReachable)
        XCTAssertEqual(CompanionWatchState(report(reachable: true).presence), .reachable)
        XCTAssertEqual(CompanionWatchState.allCases.filter { !$0.isHealthy }, [.appNotInstalled])
    }

    func testAReportGoesStaleAfterThreeMissedIntervals() {
        let a = device()
        let stale = CompanionConnectionSummary.staleAfter
        XCTAssertEqual(stale, CompanionWire.presenceInterval * 3)
        let missing = [a.id: report(installed: false, at: t0)]
        let fresh = summary(devices: [a], connected: [a.id], presence: missing, now: t0.addingTimeInterval(stale))
        XCTAssertEqual(fresh?.devices.first?.watch, .appNotInstalled)
        XCTAssertEqual(fresh?.health, .degraded)
        let old = summary(devices: [a], connected: [a.id], presence: missing, now: t0.addingTimeInterval(stale + 1))
        XCTAssertEqual(old?.devices.first?.watch, .unknown, "a stale report is no report")
        XCTAssertEqual(old?.health, .good)
        XCTAssertNil(old?.devices.first?.appState)
    }

    func testRowsCarryConnectionLastSeenAndPhoneLabels() throws {
        let seen = device("Seen", seen: t0.addingTimeInterval(-300))
        let never = device("Never")
        let live = device("Live")
        let result = try XCTUnwrap(summary(
            devices: [seen, never, live], connected: [live.id],
            presence: [live.id: report(reachable: true, app: .background, at: t0.addingTimeInterval(-10))]
        ))
        XCTAssertEqual(result.devices.map(\.name), ["Seen", "Never", "Live"], "the paired order is kept")
        XCTAssertEqual(result.devices.map(\.connected), [false, false, true])
        XCTAssertEqual(result.devices[2].lastSeenAt, t0.addingTimeInterval(-10), "a report counts as being seen")
        XCTAssertTrue(result.devices[0].phoneLabel(now: t0).hasPrefix("iPhone last seen"))
        XCTAssertTrue(result.devices[0].phoneLabel(now: t0).hasSuffix("ago"),
                      "relative to the given moment: \(result.devices[0].phoneLabel(now: t0))")
        XCTAssertEqual(result.devices[1].phoneLabel(now: t0), "iPhone never connected")
        XCTAssertEqual(result.devices[2].phoneLabel(now: t0), "iPhone connected (in background)")
        XCTAssertEqual(result.devices[2].watchLabel, "Watch reachable")
        XCTAssertEqual(result.devices[0].watchLabel, "Watch status unknown")
    }

    func testHeadlineAndAccessibilityLabel() throws {
        let a = device("A")
        let green = try XCTUnwrap(summary(devices: [a], connected: [a.id]))
        XCTAssertEqual(green.headline, "Watch & iPhone connected")
        XCTAssertTrue(green.accessibilityLabel(now: t0).hasPrefix("Green. Watch & iPhone connected. A: iPhone connected"))
        let red = try XCTUnwrap(summary(run: .failed("no port"), devices: []))
        XCTAssertEqual(red.headline, "Watch & iPhone bridge failed: no port")
        XCTAssertTrue(red.accessibilityLabel(now: t0).hasPrefix("Red."))
        XCTAssertEqual(summary(devices: [])?.headline, "Watch & iPhone: no device paired yet")
    }

    func testMenuModelHasOneLinePerDevice() throws {
        let a = device("Desk iPhone"), b = device("Spare")
        let model = CompanionMenuModel(
            summary: try XCTUnwrap(summary(
                devices: [a, b], connected: [a.id], presence: [a.id: report(installed: false)]
            )),
            now: t0
        )
        XCTAssertEqual(model.health, .degraded)
        XCTAssertEqual(model.headline, "iPhone connected, but the watch app is not installed")
        XCTAssertEqual(model.rows.map(\.text), [
            "Desk iPhone — iPhone connected · Watch app not installed",
            "Spare — iPhone never connected · Watch status unknown",
        ])
    }
}

// MARK: - Presence route

@MainActor
final class CompanionPresenceRouteTests: XCTestCase {
    private var now = t0

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { [unowned self] in self.now }
        return bridge
    }

    private func request(_ method: String, token: String?, body: Data) -> CompanionHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return CompanionHTTPRequest(method: method, path: CompanionWire.presencePath, headers: headers, body: body)
    }

    private func status(_ route: CompanionBridge.Route) -> Int? {
        if case .respond(let response) = route { return response.status }
        return nil
    }

    private func body(_ presence: CompanionPresence) throws -> Data {
        try CompanionWire.makeEncoder().encode(presence)
    }

    private let watchOnWrist = CompanionPresence(watchPaired: true, watchAppInstalled: true, watchReachable: true, appState: .active)

    func testPresenceNeedsAValidToken() throws {
        let bridge = makeBridge()
        _ = try XCTUnwrap(bridge.devices.register(name: "Phone", now: t0))
        XCTAssertEqual(status(bridge.route(request("POST", token: nil, body: try body(watchOnWrist)), remote: "a")), 401)
        XCTAssertEqual(status(bridge.route(request("POST", token: "guess", body: try body(watchOnWrist)), remote: "a")), 401)
        XCTAssertTrue(bridge.presence.isEmpty, "nothing is stored for an unauthenticated report")
    }

    func testPresenceIsStoredPerDeviceWithItsTime() throws {
        let bridge = makeBridge()
        let (phone, token) = try XCTUnwrap(bridge.devices.register(name: "Phone", now: t0))
        let (other, _) = try XCTUnwrap(bridge.devices.register(name: "Other", now: t0))
        now = t0.addingTimeInterval(120)
        XCTAssertEqual(status(bridge.route(request("POST", token: token, body: try body(watchOnWrist)), remote: "a")), 204)
        XCTAssertEqual(bridge.presence[phone.id], CompanionPresenceRecord(presence: watchOnWrist, receivedAt: now))
        XCTAssertNil(bridge.presence[other.id], "a token speaks for its own device only")
        XCTAssertEqual(bridge.devices.devices.first { $0.id == phone.id }?.lastSeenAt, now, "a report counts as seen")

        let response = CompanionHTTPResponse(status: 204).serialized()
        XCTAssertTrue(String(decoding: response, as: UTF8.self).hasPrefix("HTTP/1.1 204 No Content\r\n"))
    }

    func testBadBodyAndWrongMethod() throws {
        let bridge = makeBridge()
        let (_, token) = try XCTUnwrap(bridge.devices.register(name: "Phone", now: t0))
        XCTAssertEqual(status(bridge.route(request("POST", token: token, body: Data("not json".utf8)), remote: "a")), 400)
        XCTAssertEqual(status(bridge.route(request("POST", token: token, body: Data()), remote: "a")), 400)
        XCTAssertEqual(status(bridge.route(request("GET", token: token, body: Data()), remote: "a")), 405)
        XCTAssertTrue(bridge.presence.isEmpty)
    }

    func testDecodingIsLenient() throws {
        let decoder = CompanionWire.makeDecoder()
        let empty = try decoder.decode(CompanionPresence.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .unknown))
        let odd = try decoder.decode(CompanionPresence.self, from: Data(
            #"{"watchPaired": "yes", "watchAppInstalled": true, "appState": "dreaming", "extra": 1}"#.utf8
        ))
        XCTAssertNil(odd.watchPaired)
        XCTAssertEqual(odd.watchAppInstalled, true)
        XCTAssertEqual(odd.appState, .unknown)
        let round = try decoder.decode(CompanionPresence.self, from: try body(watchOnWrist))
        XCTAssertEqual(round, watchOnWrist)
    }

    func testSummaryReadsTheBridgeAndRevokeForgetsTheReport() throws {
        let bridge = makeBridge()
        let (phone, token) = try XCTUnwrap(bridge.devices.register(name: "Phone", now: t0))
        let report = CompanionPresence(watchPaired: true, watchAppInstalled: false, watchReachable: false, appState: .active)
        _ = bridge.route(request("POST", token: token, body: try body(report)), remote: "a")
        XCTAssertNil(bridge.connectionSummary(enabled: false), "hidden while switched off")
        XCTAssertEqual(bridge.connectionSummary(enabled: true)?.devices.first?.watch, .appNotInstalled)

        now = t0.addingTimeInterval(CompanionConnectionSummary.staleAfter + 1)
        XCTAssertEqual(bridge.connectionSummary(enabled: true)?.devices.first?.watch, .unknown, "stale")

        bridge.revoke(phone.id)
        XCTAssertNil(bridge.presence[phone.id])
    }

    func testFixturesProduceTheirColour() throws {
        for health in CompanionHealth.allCases {
            let bridge = makeBridge()
            bridge.applyFixture(health, now: t0)
            now = t0.addingTimeInterval(3600)
            let summary = try XCTUnwrap(bridge.connectionSummary(enabled: true))
            XCTAssertEqual(summary.health, health, "fixture \(health) still reads the same an hour later")
            XCTAssertEqual(summary.devices.count, 3)
        }
    }

    func testFixtureFlagIsReadOnlyUnderUITesting() {
        XCTAssertEqual(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-companion-fixture", "yellow"]).companionFixture, .degraded)
        XCTAssertEqual(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-companion-fixture", "green"]).companionFixture, .good)
        XCTAssertEqual(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-companion-fixture", "RED"]).companionFixture, .failed)
        XCTAssertNil(LaunchConfig(arguments: ["Uncoil", "-ui-testing", "-companion-fixture", "blue"]).companionFixture)
        XCTAssertNil(LaunchConfig(arguments: ["Uncoil", "-companion-fixture", "green"]).companionFixture)
    }
}

// MARK: - Offscreen renders

/// The footer drawn offscreen, with and without the dot, at narrow and wide
/// sidebar widths: every pixel the dot changes must lie inside the slot left
/// of the trailing buttons, and where the spacer is too narrow it must change
/// nothing at all. The menu section and a settings row are drawn too.
///
/// Set `TEST_RUNNER_UNCOIL_COMPANION_SAMPLE_DIR` to a folder to write the PNGs.
@MainActor
final class CompanionStatusRenderTests: XCTestCase {
    private var root: URL!
    private var projects: ProjectStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilCompanionRender-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        projects = ProjectStore(directory: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func summary(_ health: CompanionHealth) -> CompanionConnectionSummary {
        let a = device("Demo iPhone"), b = device("Spare iPhone", seen: t0.addingTimeInterval(-7200))
        switch health {
        case .good:
            return CompanionConnectionSummary.make(
                enabled: true, runState: .running(port: 7860), devices: [a, b], connected: [a.id],
                presence: [a.id: report(reachable: true)], now: t0
            )!
        case .degraded:
            return CompanionConnectionSummary.make(
                enabled: true, runState: .running(port: 7860), devices: [a, b], connected: [a.id],
                presence: [a.id: report(installed: false)], now: t0
            )!
        case .failed:
            return CompanionConnectionSummary.make(
                enabled: true, runState: .failed("every port in 7860–7869 is in use"), devices: [a, b],
                connected: [], presence: [:], now: t0
            )!
        }
    }

    private func footer(_ summary: CompanionConnectionSummary?) -> some View {
        SidebarFooterBar(
            settingsHelp: "Settings", settingsBadgeCount: 0, settingsBadgeLabel: "",
            isMultiSelecting: false,
            onSettings: {}, onAddProject: {}, onNewFolder: {}, onOpenAttention: { _ in }, onToggleMultiSelect: {}
        ) {
            if let summary {
                CompanionStatusDotButton(summary: summary, now: t0) {}
            }
        }
        .environmentObject(projects)
        .background(Theme.sidebarSurface)
    }

    private func render<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat? = nil) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        let measured = height ?? RowHeight.measure(view, width: width)
        host.frame = NSRect(x: 0, y: 0, width: width, height: measured)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["UNCOIL_COMPANION_SAMPLE_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    /// Bitmap x ranges (in points) where the two renders differ.
    private func differingColumns(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, scale: CGFloat) -> ClosedRange<CGFloat>? {
        XCTAssertEqual(a.pixelsWide, b.pixelsWide)
        XCTAssertEqual(a.pixelsHigh, b.pixelsHigh)
        var minX = Int.max, maxX = Int.min
        for y in 0..<min(a.pixelsHigh, b.pixelsHigh) {
            for x in 0..<min(a.pixelsWide, b.pixelsWide) {
                guard let ca = a.colorAt(x: x, y: y), let cb = b.colorAt(x: x, y: y) else { continue }
                if abs(ca.redComponent - cb.redComponent) > 0.02 || abs(ca.greenComponent - cb.greenComponent) > 0.02
                    || abs(ca.blueComponent - cb.blueComponent) > 0.02 {
                    minX = min(minX, x); maxX = max(maxX, x)
                }
            }
        }
        guard minX <= maxX else { return nil }
        return CGFloat(minX) / scale...CGFloat(maxX + 1) / scale
    }

    /// Whether any pixel close to the colour is present.
    private func contains(_ colour: Color, in rep: NSBitmapImageRep) -> Bool {
        guard let target = NSColor(colour).usingColorSpace(.sRGB) else { return false }
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(c.redComponent - target.redComponent) < 0.06, abs(c.greenComponent - target.greenComponent) < 0.06,
                   abs(c.blueComponent - target.blueComponent) < 0.06 {
                    return true
                }
            }
        }
        return false
    }

    func testFooterDotSitsLeftOfTheTrailingButtonsWithoutMovingAnything() throws {
        // 120 is the narrowest sidebar before it hides; 252 the default.
        let widths: [CGFloat] = [120, 160, 190, 252, 360]
        for width in widths {
            let plain = try render(footer(nil), name: "footer-\(Int(width))-hidden", width: width)
            let scale = CGFloat(plain.pixelsWide) / width
            XCTAssertEqual(
                RowHeight.measure(footer(summary(.good)), width: width),
                RowHeight.measure(footer(nil), width: width), accuracy: 0.01,
                "the dot changed the footer's height at \(width)"
            )
            for health in CompanionHealth.allCases {
                let shown = try render(footer(summary(health)), name: "footer-\(Int(width))-\(health.rawValue)", width: width)
                // Trailing edge of the spacer: padding 10, collapse 20, gap 2,
                // multi-select 20, gap 2.
                let slotEnd = width - 54
                let slot = (slotEnd - CompanionStatusDotButton.width - 1)...(slotEnd + 1)
                // Leading cluster: padding 10 + four 20-pt buttons + three gaps.
                let leadingEnd: CGFloat = 10 + 4 * 20 + 3 * 2
                let roomy = slotEnd - CompanionStatusDotButton.width >= leadingEnd + 8
                if let changed = differingColumns(plain, shown, scale: scale) {
                    XCTAssertTrue(roomy, "at \(width) the dot should give way, but drew at \(changed)")
                    XCTAssertGreaterThanOrEqual(changed.lowerBound, slot.lowerBound, "\(health) at \(width) drew left of its slot")
                    XCTAssertLessThanOrEqual(changed.upperBound, slot.upperBound, "\(health) at \(width) drew over a trailing button")
                    XCTAssertGreaterThan(changed.lowerBound, leadingEnd, "\(health) at \(width) overlaps the leading buttons")
                    XCTAssertTrue(contains(health.color, in: shown), "\(health) at \(width) is not drawn in its colour")
                } else {
                    XCTAssertFalse(roomy, "\(health) at \(width) had room but drew nothing")
                }
            }
        }
    }

    func testMenuSectionAndSettingsRowsRender() throws {
        for health in CompanionHealth.allCases {
            let model = CompanionMenuModel(summary: summary(health), now: t0)
            let menu = VStack(alignment: .leading, spacing: 4) {
                CompanionMenuItems(model: model, openSettings: {})
            }
            .padding(8)
            .frame(width: 420, alignment: .leading)
            .background(Theme.panel)
            let rep = try render(menu, name: "menu-\(health.rawValue)", width: 420)
            XCTAssertGreaterThan(rep.pixelsHigh, 60)
            XCTAssertTrue(contains(health.color, in: rep), "menu dot for \(health) is not drawn in its colour")

            let rows = VStack(alignment: .leading, spacing: 10) {
                CompanionStatusHeadline(summary: summary(health))
                ForEach(summary(health).devices) { row in
                    CompanionDeviceStatusRow(status: row, now: t0, detail: "Paired yesterday") {
                        Button("Revoke", role: .destructive) {}
                    }
                }
            }
            .padding(12)
            .frame(width: 460, alignment: .leading)
            .background(Theme.panel)
            _ = try render(rows, name: "settings-\(health.rawValue)", width: 460)
            // The row must fit its caption on one line at a settings width.
            let row = CompanionDeviceStatusRow(status: summary(health).devices[0], now: t0, detail: "Paired yesterday") {
                Button("Revoke", role: .destructive) {}
            }
            .frame(width: 460)
            XCTAssertLessThan(RowHeight.measure(row, width: 460), 70, "the \(health) row wrapped")
        }
    }
}
