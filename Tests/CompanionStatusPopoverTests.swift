import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

// The Watch & iPhone status popover: the hover/pin state machine on a fake
// clock, the wording per state, the seeded fixtures, and the popover drawn
// offscreen in every state.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: - Hover and pin

final class CompanionPopoverPresenterTests: XCTestCase {
    private typealias P = CompanionPopoverPresenter

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testHoverOpensOnlyAfterTheDelay() {
        var p = P()
        p.handle(.anchorHover(true), at: at(0))
        XCTAssertFalse(p.isPresented)
        XCTAssertEqual(p.nextDeadline, at(P.openDelay))
        p.tick(at: at(P.openDelay - 0.01))
        XCTAssertFalse(p.isPresented, "opened before the delay ran out")
        p.tick(at: at(P.openDelay))
        XCTAssertTrue(p.isPresented)
        XCTAssertFalse(p.isPinned)
        XCTAssertNil(p.nextDeadline)
    }

    func testPassingOverTheDotOpensNothing() {
        var p = P()
        p.handle(.anchorHover(true), at: at(0))
        p.handle(.anchorHover(false), at: at(0.2))
        XCTAssertEqual(p.phase, .closed)
        XCTAssertNil(p.nextDeadline)
        p.tick(at: at(5))
        XCTAssertFalse(p.isPresented)
    }

    func testLeavingClosesShortlyAfterwards() {
        var p = hoverOpen()
        p.handle(.anchorHover(false), at: at(1))
        XCTAssertTrue(p.isPresented, "stays up while the pointer crosses the gap")
        XCTAssertEqual(p.nextDeadline, at(1 + P.closeDelay))
        p.tick(at: at(1 + P.closeDelay - 0.01))
        XCTAssertTrue(p.isPresented)
        p.tick(at: at(1 + P.closeDelay))
        XCTAssertFalse(p.isPresented)
    }

    func testMovingFromTheDotIntoThePopoverKeepsItOpen() {
        var p = hoverOpen()
        p.handle(.anchorHover(false), at: at(1))
        p.handle(.popoverHover(true), at: at(1.1))
        XCTAssertEqual(p.phase, .hoverOpen)
        p.tick(at: at(10))
        XCTAssertTrue(p.isPresented, "the pointer is on the popover")
        // And back out of the popover, nowhere near the dot.
        p.handle(.popoverHover(false), at: at(11))
        p.tick(at: at(11 + P.closeDelay))
        XCTAssertFalse(p.isPresented)
    }

    func testComingBackToTheDotCancelsTheClose() {
        var p = hoverOpen()
        p.handle(.anchorHover(false), at: at(1))
        p.handle(.anchorHover(true), at: at(1.1))
        p.tick(at: at(5))
        XCTAssertEqual(p.phase, .hoverOpen)
    }

    func testClickPinsAndThePointerNoLongerMatters() {
        var p = P()
        p.handle(.click, at: at(0))
        XCTAssertTrue(p.isPinned)
        p.handle(.anchorHover(true), at: at(0.1))
        p.handle(.anchorHover(false), at: at(0.2))
        p.handle(.popoverHover(true), at: at(0.3))
        p.handle(.popoverHover(false), at: at(0.4))
        XCTAssertNil(p.nextDeadline)
        p.tick(at: at(60))
        XCTAssertTrue(p.isPinned)
    }

    func testClickPinsAHoverOpenedOrOpeningPopover() {
        var open = hoverOpen()
        open.handle(.click, at: at(1))
        XCTAssertTrue(open.isPinned)

        var opening = P()
        opening.handle(.anchorHover(true), at: at(0))
        opening.handle(.click, at: at(0.1))
        XCTAssertTrue(opening.isPinned)
        opening.handle(.anchorHover(false), at: at(0.2))
        opening.tick(at: at(5))
        XCTAssertTrue(opening.isPinned)
    }

    func testSecondClickUnpinsAndTheRestingPointerDoesNotReopenIt() {
        var p = P()
        p.handle(.anchorHover(true), at: at(0))
        p.handle(.click, at: at(0.1))
        p.handle(.click, at: at(2))
        XCTAssertEqual(p.phase, .closed)
        p.tick(at: at(10))
        XCTAssertFalse(p.isPresented, "the pointer never left the dot, so nothing reopens")
        // Leaving and coming back is a new hover.
        p.handle(.anchorHover(false), at: at(11))
        p.handle(.anchorHover(true), at: at(12))
        p.tick(at: at(12 + P.openDelay))
        XCTAssertTrue(p.isPresented)
    }

    func testEscapeClosesInEveryOpenState() {
        var pinned = P()
        pinned.handle(.click, at: at(0))
        pinned.handle(.escape, at: at(1))
        XCTAssertEqual(pinned.phase, .closed)

        var hovered = hoverOpen()
        hovered.handle(.escape, at: at(1))
        XCTAssertEqual(hovered.phase, .closed)
        hovered.tick(at: at(10))
        XCTAssertFalse(hovered.isPresented)

        var opening = P()
        opening.handle(.anchorHover(true), at: at(0))
        opening.handle(.escape, at: at(0.1))
        opening.tick(at: at(5))
        XCTAssertFalse(opening.isPresented, "Escape cancels a pending open")
    }

    func testOutsideClickClosesAPinnedPopover() {
        var p = P()
        p.handle(.click, at: at(0))
        p.handle(.dismissed, at: at(3))
        XCTAssertEqual(p.phase, .closed)
        // A later click on the dot is a new click.
        p.handle(.click, at: at(10))
        XCTAssertTrue(p.isPinned)
    }

    /// Clicking the dot of a pinned popover reaches the popover as an outside
    /// click first; the click that follows must not reopen it.
    func testTheDismissingClickOnTheDotUnpins() {
        var p = P()
        p.handle(.click, at: at(0))
        p.handle(.dismissed, at: at(5))
        p.handle(.click, at: at(5.05))
        XCTAssertEqual(p.phase, .closed)
    }

    /// The same click on a hover-opened popover pins it, as a click on the dot
    /// always does.
    func testTheDismissingClickOnAHoveredDotPins() {
        var p = hoverOpen()
        p.handle(.dismissed, at: at(2))
        p.handle(.click, at: at(2.05))
        XCTAssertTrue(p.isPinned)
    }

    func testDismissalWhileClosedChangesNothing() {
        var p = P()
        p.handle(.dismissed, at: at(0))
        p.handle(.click, at: at(0.05))
        XCTAssertTrue(p.isPinned, "a stray dismissal must not swallow the next click")
    }

    private func hoverOpen() -> P {
        var p = P()
        p.handle(.anchorHover(true), at: at(0))
        p.tick(at: at(P.openDelay))
        XCTAssertEqual(p.phase, .hoverOpen)
        return p
    }
}

// MARK: - Wording and fixtures

private func device(_ name: String, seen: Date? = nil) -> CompanionDevice {
    CompanionDevice(id: UUID(), name: name, tokenHash: "x", createdAt: t0.addingTimeInterval(-86_400), lastSeenAt: seen)
}

private func report(installed: Bool? = true, reachable: Bool? = false, paired: Bool? = true,
                    app: CompanionAppState = .active) -> CompanionPresenceRecord {
    CompanionPresenceRecord(
        presence: CompanionPresence(watchPaired: paired, watchAppInstalled: installed, watchReachable: reachable, appState: app),
        receivedAt: t0
    )
}

@MainActor
final class CompanionPopoverHeadlineTests: XCTestCase {
    func testEveryReasonHasItsOwnTitle() {
        let a = device("A"), b = device("B")
        func make(_ run: CompanionBridge.RunState, _ devices: [CompanionDevice], _ connected: [UUID] = [],
                  _ presence: [UUID: CompanionPresenceRecord] = [:]) -> CompanionPopoverHeadline {
            CompanionPopoverHeadline(CompanionConnectionSummary.make(
                enabled: true, runState: run, devices: devices, connected: Set(connected), presence: presence, now: t0
            )!)
        }
        XCTAssertEqual(make(.running(port: 7860), [a], [a.id], [a.id: report(reachable: true)]).title, "Connected")
        XCTAssertEqual(make(.running(port: 7860), [a, b], [a.id, b.id]).explanation,
                       "2 iPhones are connected and receive Uncoil's notifications.")
        XCTAssertEqual(make(.running(port: 7860), [a], [a.id], [a.id: report(installed: false)]).title, "Watch app missing")
        XCTAssertEqual(make(.running(port: 7860), [a, b]).title, "Waiting for a device")
        XCTAssertEqual(make(.running(port: 7860), []).title, "Pairing needed")
        XCTAssertEqual(make(.starting, [a]).title, "Starting")
        let asking = CompanionPopoverHeadline(CompanionConnectionSummary.make(
            enabled: true, runState: .running(port: 7860), devices: [a], connected: [a.id],
            presence: [a.id: report(reachable: true)], pendingPairRequests: 1, now: t0
        )!)
        XCTAssertEqual(asking.title, "Pairing request", "a waiting request outranks a healthy connection")
        XCTAssertTrue(asking.explanation.contains("same code"))
        let failed = make(.failed("port taken"), [a])
        XCTAssertEqual(failed.title, "Bridge stopped")
        XCTAssertEqual(failed.explanation, "Could not start: port taken")
    }

    /// `-companion-fixture green|yellow|red` seeds the bridge the popover reads.
    func testFixturesDriveThePopover() throws {
        let expected: [CompanionHealth: String] = [.good: "Connected", .degraded: "Watch app missing", .failed: "Bridge stopped"]
        for health in CompanionHealth.allCases {
            let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
            bridge.clock = { t0 }
            bridge.applyFixture(health, now: t0)
            let summary = try XCTUnwrap(bridge.connectionSummary(enabled: true))
            XCTAssertEqual(summary.health, health)
            XCTAssertEqual(CompanionPopoverHeadline(summary).title, expected[health])
            XCTAssertEqual(summary.devices.map(\.name), ["Demo Apple Watch", "Demo iPhone", "Spare iPhone"])
            XCTAssertEqual(summary.devices.map(\.kind), [.watch, .iphone, .iphone])
            XCTAssertEqual(bridge.port != nil, health != .failed, "the address shows only while listening")
        }
    }
}

// MARK: - Offscreen renders

/// The popover in each state, drawn offscreen at its fixed width. Each render
/// must keep the fixed width, draw the state's colour, and leave its right
/// edge clear — anything touching it is clipped content.
///
/// Set `TEST_RUNNER_UNCOIL_COMPANION_SAMPLE_DIR` to a folder to write the PNGs.
@MainActor
final class CompanionStatusPopoverRenderTests: XCTestCase {
    private let address = CompanionBridgeAddress(host: "Studio Mac", port: 7860)

    private func summary(
        _ run: CompanionBridge.RunState = .running(port: 7860),
        _ devices: [CompanionDevice],
        connected: [UUID] = [],
        presence: [UUID: CompanionPresenceRecord] = [:]
    ) -> CompanionConnectionSummary {
        CompanionConnectionSummary.make(
            enabled: true, runState: run, devices: devices, connected: Set(connected), presence: presence, now: t0
        )!
    }

    private struct Case {
        var name: String
        var summary: CompanionConnectionSummary
        var address: CompanionBridgeAddress?
        var pairing: CompanionPairingDisplay?
        var requests: [CompanionPairRequestDisplay] = []
        var canPair = true
        var canSendTest = true
        var testSent = false
        var pinned = false
    }

    private func cases() -> [Case] {
        let demo = device("Demo iPhone"), spare = device("Spare iPhone", seen: t0.addingTimeInterval(-7200))
        let third = device("Work iPhone 15 Pro", seen: t0.addingTimeInterval(-300))
        let long = device("Gökhan’s iPhone 16 Pro Max (personal, the one with the cracked corner)")
        let many = (1...6).map { device("iPhone \($0)", seen: t0.addingTimeInterval(-Double($0) * 600)) }
        return [
            Case(name: "green-watch-reachable",
                 summary: summary(.running(port: 7860), [demo, spare], connected: [demo.id],
                                  presence: [demo.id: report(reachable: true)]),
                 address: address, pinned: true),
            Case(name: "green-test-sent",
                 summary: summary(.running(port: 7860), [demo], connected: [demo.id],
                                  presence: [demo.id: report(reachable: false, app: .background)]),
                 address: address, testSent: true),
            Case(name: "yellow-no-device-connected",
                 summary: summary(.running(port: 7860), [demo, spare]),
                 address: address),
            Case(name: "yellow-watch-app-missing",
                 summary: summary(.running(port: 7860), [demo, spare], connected: [demo.id],
                                  presence: [demo.id: report(installed: false)]),
                 address: address),
            Case(name: "yellow-pairing-needed",
                 summary: summary(.running(port: 7860), []),
                 address: address, canSendTest: false),
            Case(name: "yellow-pairing-code",
                 summary: summary(.running(port: 7860), []),
                 address: address,
                 pairing: CompanionPairingDisplay(code: "482913", expiresAt: t0.addingTimeInterval(272), attemptsLeft: 5),
                 canSendTest: false),
            Case(name: "yellow-starting",
                 summary: summary(.starting, [demo]),
                 canPair: false, canSendTest: false),
            Case(name: "red-failed",
                 summary: summary(.failed("every port in 7860–7869 is in use"), [demo, spare]),
                 canPair: false, canSendTest: false),
            Case(name: "multiple-devices",
                 summary: summary(.running(port: 7860), [demo, spare, third], connected: [demo.id, third.id],
                                  presence: [demo.id: report(reachable: true), third.id: report(paired: false)]),
                 address: address),
            Case(name: "many-devices-scroll",
                 summary: summary(.running(port: 7860), many, connected: [many[0].id],
                                  presence: [many[0].id: report(reachable: true)]),
                 address: address),
            Case(name: "yellow-pairing-request",
                 summary: CompanionConnectionSummary.make(
                    enabled: true, runState: .running(port: 7860), devices: [], connected: [], presence: [:],
                    pendingPairRequests: 1, now: t0)!,
                 address: address,
                 requests: [CompanionPairRequestDisplay(id: UUID(), deviceName: "Gökhan’s Apple Watch", kind: .watch,
                                                        code: "4829", expiresAt: t0.addingTimeInterval(112))],
                 canSendTest: false),
            Case(name: "yellow-pairing-requests-long-name",
                 summary: CompanionConnectionSummary.make(
                    enabled: true, runState: .running(port: 7860), devices: [demo], connected: [demo.id],
                    presence: [demo.id: report(reachable: true)], pendingPairRequests: 2, now: t0)!,
                 address: address,
                 requests: [
                    CompanionPairRequestDisplay(id: UUID(), deviceName: "Gökhan’s Apple Watch Ultra 2 (titanium, the one at the studio desk)",
                                                kind: .watch, code: "0071", expiresAt: t0.addingTimeInterval(9)),
                    CompanionPairRequestDisplay(id: UUID(), deviceName: "Watch", kind: .watch,
                                                code: "9530", expiresAt: t0.addingTimeInterval(119)),
                 ]),
            Case(name: "long-device-name",
                 summary: summary(.running(port: 7860), [long], connected: [long.id],
                                  presence: [long.id: report(reachable: true)]),
                 address: CompanionBridgeAddress(host: "Gökhan’s MacBook Pro (16-inch, Nov 2023) — studio desk", port: 7869)),
        ]
    }

    private func popover(_ c: Case) -> some View {
        CompanionStatusPopover(
            summary: c.summary, now: t0, address: c.address, pairing: c.pairing, pairRequests: c.requests,
            canPair: c.canPair, canSendTest: c.canSendTest, testSent: c.testSent, isPinned: c.pinned
        )
    }

    private func render<V: View>(_ view: V, name: String) throws -> NSBitmapImageRep {
        let width = CompanionStatusPopover.width
        let height = RowHeight.measure(view, width: width)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["UNCOIL_COMPANION_SAMPLE_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("popover-\(name).png"))
        }
        return rep
    }

    private func close(_ a: NSColor, _ b: NSColor, _ tolerance: CGFloat = 0.06) -> Bool {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < tolerance && abs(a.greenComponent - b.greenComponent) < tolerance
            && abs(a.blueComponent - b.blueComponent) < tolerance
    }

    private func contains(_ colour: Color, in rep: NSBitmapImageRep) -> Bool {
        let target = NSColor(colour)
        for y in stride(from: 0, to: rep.pixelsHigh, by: 1) {
            for x in 0..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y), close(c, target) { return true }
            }
        }
        return false
    }

    /// Rows whose rightmost few points hold anything but the panel colour or a
    /// full-width divider: content running into, or past, the edge.
    private func rowsTouchingTheRightEdge(_ rep: NSBitmapImageRep, scale: CGFloat) -> [Int] {
        let panel = NSColor(Theme.panel)
        let band = Int(4 * scale)
        var rows: [Int] = []
        for y in 0..<rep.pixelsHigh {
            // A divider runs the full width; it is not content.
            if let left = rep.colorAt(x: 0, y: y), !close(left, panel, 0.02) { continue }
            for x in (rep.pixelsWide - band)..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y), !close(c, panel, 0.02) { rows.append(y); break }
            }
        }
        return rows
    }

    func testEveryStateRendersAtItsFixedWidthWithoutClipping() throws {
        for c in cases() {
            let view = popover(c)
            let rep = try render(view, name: c.name)
            let scale = CGFloat(rep.pixelsWide) / CompanionStatusPopover.width
            XCTAssertEqual(CGFloat(rep.pixelsWide) / scale, CompanionStatusPopover.width, accuracy: 0.5, c.name)
            XCTAssertGreaterThan(CGFloat(rep.pixelsHigh) / scale, 150, "\(c.name) collapsed")
            XCTAssertLessThan(CGFloat(rep.pixelsHigh) / scale, 640, "\(c.name) grew past a sensible popover height")
            XCTAssertTrue(contains(c.summary.health.color, in: rep), "\(c.name) does not draw its state colour")
            XCTAssertEqual(rowsTouchingTheRightEdge(rep, scale: scale), [], "\(c.name) draws into its right edge")
        }
    }

    /// A long name truncates on one line; the card does not grow, and the live
    /// pill stays on screen.
    func testALongDeviceNameDoesNotChangeTheLayout() {
        let short = device("iPhone"), long = device(String(repeating: "Very long iPhone name ", count: 6))
        func height(_ d: CompanionDevice) -> CGFloat {
            RowHeight.measure(CompanionStatusPopover(
                summary: summary(.running(port: 7860), [d], connected: [d.id], presence: [d.id: report(reachable: true)]),
                now: t0, address: address, canPair: true, canSendTest: true
            ), width: CompanionStatusPopover.width)
        }
        XCTAssertEqual(height(long), height(short), accuracy: 0.5)
    }

    /// Past four devices the list scrolls, so the popover stops growing.
    func testAManyDeviceListScrollsInsteadOfGrowing() {
        func height(_ count: Int) -> CGFloat {
            let list = (0..<count).map { device("iPhone \($0)", seen: t0) }
            return RowHeight.measure(CompanionStatusPopover(
                summary: summary(.running(port: 7860), list), now: t0, address: address, canPair: true, canSendTest: true
            ), width: CompanionStatusPopover.width)
        }
        XCTAssertGreaterThan(height(4), height(1))
        XCTAssertEqual(height(12), height(6), accuracy: 0.5)
    }
}
