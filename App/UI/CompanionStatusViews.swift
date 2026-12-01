import AppKit
import SwiftUI

// The Watch & iPhone connection state, at a glance: a dot in the sidebar
// footer, a section in the menu-bar menu, and the per-device rows on the
// settings page. All three read `CompanionConnectionSummary`, and all three
// disappear while the bridge is switched off.

extension CompanionHealth {
    /// The dot's colour, from the theme's own meanings.
    @MainActor var color: Color {
        switch self {
        case .good: Theme.ok
        case .degraded: Theme.warn
        case .failed: Theme.danger
        }
    }
}

extension CompanionWatchState {
    /// Tint for the watch half of a device row. Only the state that degrades
    /// the overall dot is drawn as a warning.
    @MainActor var tint: Color {
        switch self {
        case .reachable: Theme.ok
        case .appNotInstalled: Theme.warn
        case .notReachable: Theme.textDim
        case .unknown, .noWatch: Theme.textFaint
        }
    }
}

/// A static status dot. No pulse, so there is nothing for Reduce Motion to stop.
struct CompanionStatusDot: View {
    let health: CompanionHealth
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(health.color)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
            .frame(width: size, height: size)
    }

    /// The same dot as a non-template image, for menu items — a template
    /// image would be drawn in the menu's text colour and lose its meaning.
    @MainActor static func menuImage(_ health: CompanionHealth, diameter: CGFloat = 9) -> NSImage {
        let fill = NSColor(health.color)
        let image = NSImage(size: NSSize(width: diameter + 2, height: diameter + 2), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Opens Settings › Watch & iPhone. One place, so every surface lands on the
/// same pane.
@MainActor
enum CompanionSettingsLink {
    static func open(_ openWindow: OpenWindowAction) {
        Router.shared.go(to: .settings(pane: SettingsView.Pane.companion.id))
        openWindow(.settings)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Sidebar

/// The footer dot itself, for a given summary. Its click is handed to
/// `action`; in the sidebar that pins the status popover open.
struct CompanionStatusDotButton: View {
    let summary: CompanionConnectionSummary
    var now = Date()
    let action: () -> Void
    @State private var hovering = false

    /// Wide enough to hit comfortably, narrow enough to sit beside the rail
    /// buttons without crowding them.
    static let width: CGFloat = 16

    var body: some View {
        Button(action: action) {
            CompanionStatusDot(health: summary.health)
                .frame(width: Self.width, height: 20)
                .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityLabel(summary.accessibilityLabel(now: now))
        .accessibilityHint(String(localized: "Shows the Watch & iPhone status"))
        .accessibilityIdentifier("sidebar.companionStatus")
        .accessibilityValue(summary.health.rawValue)
    }
}

/// What the popover content is told by the dot that owns it.
struct CompanionPopoverContext {
    var isPinned: Bool
    /// Closes the popover, pinned or not.
    var close: () -> Void
}

/// The dot with its status popover: opens on hover after a short rest, pins on
/// click, and closes on Escape, a second click, or a click elsewhere. The
/// timing lives in `CompanionPopoverPresenter`; this view only feeds it events
/// and the clock.
struct CompanionStatusDotAnchor<Popover: View>: View {
    let summary: CompanionConnectionSummary
    var now = Date()
    var clock: () -> Date = Date.init
    @ViewBuilder let popover: (CompanionPopoverContext) -> Popover

    @State private var presenter = CompanionPopoverPresenter()
    @State private var escapeMonitor: Any?

    var body: some View {
        CompanionStatusDotButton(summary: summary, now: now) { send(.click) }
            .onHover { send(.anchorHover($0)) }
            .accessibilityValue(presenter.isPresented ? "\(summary.health.rawValue), open" : summary.health.rawValue)
            .popover(isPresented: Binding(
                get: { presenter.isPresented },
                set: { shown in if !shown { send(.dismissed) } }
            ), arrowEdge: .top) {
                popover(CompanionPopoverContext(isPinned: presenter.isPinned, close: { send(.escape) }))
                    .onHover { send(.popoverHover($0)) }
                    .onExitCommand { send(.escape) }
            }
            // Wakes up for whichever delay is pending, and only then.
            .task(id: presenter.nextDeadline) {
                guard let deadline = presenter.nextDeadline else { return }
                let wait = deadline.timeIntervalSince(clock())
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                // A hover never opens a popover in the middle of a drag.
                if case .opening = presenter.phase, NSEvent.pressedMouseButtons != 0 {
                    send(.anchorHover(false))
                    return
                }
                presenter.tick(at: clock())
            }
            .onReceive(TransientPopups.shared.dismissAll) { _ in send(.dismissed) }
            .onChange(of: presenter.isPresented) { _, shown in
                shown ? installEscapeMonitor() : removeEscapeMonitor()
            }
            .onDisappear {
                removeEscapeMonitor()
                presenter.handle(.escape, at: clock())
            }
    }

    private func send(_ event: CompanionPopoverPresenter.Event) {
        presenter.handle(event, at: clock())
    }

    /// Escape closes the popover even when it is not the key window — a
    /// hover-opened popover leaves the focus where it was. Only while it is
    /// shown, so Escape belongs to the terminal the rest of the time.
    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, presenter.isPresented else { return event }
            send(.escape)
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }
}

/// The live footer dot: follows the bridge, and re-reads the clock every half
/// minute so a presence report that goes stale is noticed without an event.
struct CompanionSidebarStatus: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var bridge = CompanionBridge.shared
    @ObservedObject private var devices = CompanionBridge.shared.devices
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if settings.companion.enabled {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let summary = bridge.connectionSummary(enabled: true, now: context.date) {
                    CompanionStatusDotAnchor(summary: summary, now: context.date) { popover in
                        CompanionStatusPopoverLive(isPinned: popover.isPinned) {
                            popover.close()
                            CompanionSettingsLink.open(openWindow)
                        }
                    }
                }
            }
        }
    }
}

/// The popover's content, live: follows the bridge and the device list, and
/// ticks every second while it is open so the pairing countdown and the "last
/// seen" times move.
struct CompanionStatusPopoverLive: View {
    let isPinned: Bool
    let openSettings: () -> Void
    @ObservedObject private var bridge = CompanionBridge.shared
    @ObservedObject private var devices = CompanionBridge.shared.devices
    @State private var testSent = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let summary = bridge.connectionSummary(enabled: true, now: context.date) {
                CompanionStatusPopover(
                    summary: summary,
                    now: context.date,
                    // The address a watch is pointed at by hand: it cannot browse
                    // Bonjour, so the Mac's name alone would not help it.
                    address: bridge.port.map {
                        CompanionBridgeAddress(host: CompanionIdentityStore.localIPv4Addresses().first ?? bridge.macName, port: $0)
                    },
                    pairing: pairing,
                    pairRequests: bridge.pendingPairRequests(now: context.date).map(CompanionPairRequestDisplay.init),
                    canPair: bridge.isRunning,
                    canSendTest: bridge.isDelivering,
                    testSent: testSent,
                    isPinned: isPinned,
                    actions: CompanionPopoverActions(
                        sendTest: {
                            bridge.publishTest()
                            testSent = true
                        },
                        showPairingCode: { bridge.openPairing() },
                        newPairingCode: { bridge.openPairing() },
                        stopPairing: { bridge.closePairing() },
                        openSettings: openSettings,
                        approveRequest: { bridge.approvePairRequest($0) },
                        denyRequest: { bridge.denyPairRequest($0) }
                    )
                )
            }
        }
    }

    private var pairing: CompanionPairingDisplay? {
        guard let code = bridge.pairing.code, let expiresAt = bridge.pairing.expiresAt else { return nil }
        return CompanionPairingDisplay(code: code, expiresAt: expiresAt, attemptsLeft: bridge.pairing.attemptsLeft)
    }
}

// MARK: - Menu bar

/// What the menu-bar section shows, worked out without a menu.
struct CompanionMenuModel: Equatable {
    struct Row: Equatable {
        var name: String
        var text: String
    }

    var health: CompanionHealth
    var headline: String
    var rows: [Row]

    init(summary: CompanionConnectionSummary, now: Date) {
        health = summary.health
        headline = summary.headline
        rows = summary.devices.map { device in
            Row(name: device.name, text: device.isWatch
                ? "\(device.name) — \(device.phoneLabel(now: now))"
                : "\(device.name) — \(device.phoneLabel(now: now)) · \(device.watchLabel)")
        }
    }
}

/// The "Watch & iPhone" section of the menu-bar menu, for a given model. Menu
/// items only — a title, the coloured status line, one line per device and the
/// way to the settings pane — so it renders as a native menu.
struct CompanionMenuItems: View {
    let model: CompanionMenuModel
    let openSettings: () -> Void

    var body: some View {
        Text("Watch & iPhone")
        Button(action: openSettings) {
            Label {
                Text(model.headline)
            } icon: {
                Image(nsImage: CompanionStatusDot.menuImage(model.health))
            }
        }
        ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
            Text(row.text)
        }
        Button(String(localized: "Watch & iPhone Settings…"), action: openSettings)
        Divider()
    }
}

/// The live menu-bar section: hidden while the bridge is switched off.
struct CompanionMenuSection: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var bridge = CompanionBridge.shared
    @ObservedObject private var devices = CompanionBridge.shared.devices
    let openSettings: () -> Void

    var body: some View {
        let now = Date()
        if let summary = bridge.connectionSummary(enabled: settings.companion.enabled, now: now) {
            CompanionMenuItems(model: CompanionMenuModel(summary: summary, now: now), openSettings: openSettings)
        }
    }
}

// MARK: - Settings

/// One paired device: its name, the iPhone's connection and the watch's
/// state. The settings page lists these; `detail` is its extra caption line.
struct CompanionDeviceStatusRow<Trailing: View>: View {
    let status: CompanionDeviceStatus
    var now = Date()
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: status.isWatch ? "applewatch" : "iphone")
                .foregroundStyle(Theme.textDim)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(status.connected ? Theme.ok : Theme.textFaint)
                            .frame(width: 6, height: 6)
                        Text(status.phoneLabel(now: now))
                    }
                    if !status.isWatch {
                        HStack(spacing: 4) {
                            Image(systemName: "applewatch")
                                .foregroundStyle((status.connected ? status.watch : .unknown).tint)
                            Text(status.watchLabel)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// The overall line at the top of the settings page's device list.
struct CompanionStatusHeadline: View {
    let summary: CompanionConnectionSummary

    var body: some View {
        HStack(spacing: 6) {
            CompanionStatusDot(health: summary.health, size: 7)
            Text(summary.headline)
                .foregroundStyle(Theme.text)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.companion.overall")
    }
}
