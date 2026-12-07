import AppKit
import SwiftUI

// The Watch & iPhone status popover: what the sidebar dot opens on hover and
// pins on click. The overall state with the reason for it, one card per paired
// iPhone, and the three things worth doing from here. It reads the same
// `CompanionConnectionSummary` as the dot, so the two can never disagree.

/// Where the bridge listens, when it does: the Mac's name and the port.
struct CompanionBridgeAddress: Equatable {
    var host: String
    var port: UInt16
}

/// An open pairing code, as the popover shows it.
struct CompanionPairingDisplay: Equatable {
    var code: String
    var expiresAt: Date
    var attemptsLeft: Int
}

/// A pairing request waiting for Allow or Deny, as the popover and Settings
/// show it. Never the device's request id — that is its secret.
struct CompanionPairRequestDisplay: Equatable, Identifiable {
    var id: UUID
    var deviceName: String
    var kind: CompanionDeviceKind
    var code: String
    var expiresAt: Date

    init(id: UUID, deviceName: String, kind: CompanionDeviceKind, code: String, expiresAt: Date) {
        self.id = id
        self.deviceName = deviceName
        self.kind = kind
        self.code = code
        self.expiresAt = expiresAt
    }

    init(_ request: CompanionPendingPair) {
        self.init(id: request.handle, deviceName: request.deviceName, kind: request.kind,
                  code: request.confirmationCode, expiresAt: request.expiresAt)
    }
}

/// The words for the overall state: a short title, and one line saying what
/// it means. Kept apart from the view so the wording is tested per reason.
struct CompanionPopoverHeadline: Equatable {
    var title: String
    var explanation: String

    init(_ summary: CompanionConnectionSummary) {
        switch summary.reason {
        case .connected:
            title = String(localized: "Connected")
            if summary.connectedWatchCount > 0 {
                explanation = String(localized: "The watch is connected to this Mac directly and receives Uncoil's notifications while its app is open.")
            } else if summary.connectedCount == 1 {
                explanation = String(localized: "Uncoil's notifications reach the connected iPhone, and a paired watch through it.")
            } else {
                explanation = String(localized: "\(summary.connectedCount) iPhones are connected and receive Uncoil's notifications.")
            }
        case .pairingRequest(let count):
            title = String(localized: "Pairing request")
            explanation = count == 1
                ? String(localized: "A device asks to pair with this Mac. Allow it only if it shows the same code.")
                : String(localized: "\(String(count)) devices ask to pair with this Mac. Allow each only if it shows the same code.")
        case .watchAppMissing:
            title = String(localized: "Watch app missing")
            explanation = String(localized: "The iPhone is connected, but the Uncoil app is not installed on its watch.")
        case .noDeviceConnected:
            title = String(localized: "Waiting for a device")
            explanation = String(localized: "No paired device is connected. The watch reconnects when Uncoil is open on it.")
        case .pairingNeeded:
            title = String(localized: "Pairing needed")
            explanation = String(localized: "The bridge is running, but no watch or iPhone is paired yet.")
        case .bridgeStarting:
            title = String(localized: "Starting")
            explanation = String(localized: "The bridge is switched on but not listening yet.")
        case .bridgeFailed(let message):
            title = String(localized: "Bridge stopped")
            explanation = String(localized: "Could not start: \(message)")
        }
    }
}

/// What the popover's buttons do. Closures, so the offscreen renders and the
/// live popover share one view.
struct CompanionPopoverActions {
    var sendTest: () -> Void = {}
    var showPairingCode: () -> Void = {}
    var newPairingCode: () -> Void = {}
    var stopPairing: () -> Void = {}
    var openSettings: () -> Void = {}
    var approveRequest: (UUID) -> Void = { _ in }
    var denyRequest: (UUID) -> Void = { _ in }
}

/// The popover, for given values. Fixed width; the height follows the content,
/// and a long device list scrolls rather than growing past the screen.
struct CompanionStatusPopover: View {
    static let width: CGFloat = 320
    /// Beyond this many devices the list scrolls.
    static let visibleDevices = 4

    let summary: CompanionConnectionSummary
    var now = Date()
    var address: CompanionBridgeAddress?
    var pairing: CompanionPairingDisplay?
    /// Devices asking to pair, waiting for Allow or Deny.
    var pairRequests: [CompanionPairRequestDisplay] = []
    /// The bridge runs, so a pairing code can be shown.
    var canPair = false
    /// The bridge runs and something is paired, so a test can go out.
    var canSendTest = false
    var testSent = false
    var isPinned = false
    var actions = CompanionPopoverActions()

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var theme = ThemeStore.shared

    private var highContrast: Bool { contrast == .increased }
    /// Secondary text: one step brighter under Increase Contrast.
    private var secondary: Color { highContrast ? Theme.text : Theme.textDim }
    private var tertiary: Color { highContrast ? Theme.textDim : Theme.textFaint }
    private var hairline: Color { highContrast ? Theme.textFaint : Theme.border }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            divider
            if !pairRequests.isEmpty {
                requestsSection
                divider
            }
            devices
            if let pairing {
                divider
                pairingPanel(pairing)
            }
            divider
            actionList
        }
        .frame(width: Self.width, alignment: .leading)
        .background(Theme.panel)
        .animation(reduceMotion ? nil : Theme.Motion.standard, value: pairing?.code)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.popover")
    }

    private var divider: some View {
        Rectangle().fill(hairline).frame(height: 1)
    }

    // MARK: - Header

    private var header: some View {
        let headline = CompanionPopoverHeadline(summary)
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.surface(for: summary.health.color))
                Circle()
                    .strokeBorder(summary.health.color.opacity(highContrast ? 0.9 : 0.35), lineWidth: 1)
                CompanionStatusDot(health: summary.health, size: 12)
            }
            .frame(width: 30, height: 30)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(localized: "Watch & iPhone"))
                        .font(Theme.mono(.micro, .medium))
                        .foregroundStyle(tertiary)
                        .textCase(.uppercase)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isPinned {
                        TablerIcon(name: "pinned", size: 11, color: tertiary)
                            .accessibilityLabel(String(localized: "Pinned"))
                            .accessibilityIdentifier("companion.popover.pinned")
                    }
                }
                Text(headline.title)
                    .font(Theme.ui(.large, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("companion.popover.title")
                Text(headline.explanation)
                    .font(Theme.ui(.small))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(4)
                if let address {
                    HStack(spacing: 4) {
                        TablerIcon(name: "plug-connected", size: 10, color: tertiary)
                        Text(String(localized: "\(address.host) · port \(String(address.port))"))
                            .font(Theme.mono(.small))
                            .foregroundStyle(tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.top, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("companion.popover.address")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("companion.popover.header")
    }

    // MARK: - Devices

    @ViewBuilder
    private var devices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(String(localized: "Paired devices"))
                    .font(Theme.mono(.micro, .medium))
                    .foregroundStyle(tertiary)
                    .textCase(.uppercase)
                if !summary.devices.isEmpty {
                    Text(String(summary.devices.count))
                        .font(Theme.mono(.micro, .medium))
                        .foregroundStyle(tertiary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if summary.devices.isEmpty {
                emptyDevices
            } else if summary.devices.count > Self.visibleDevices {
                ScrollView {
                    deviceCards
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(Self.visibleDevices) * 66 + 18)
                // The card cut by the bottom edge says there is more; the
                // fade keeps the cut from reading as a clipping mistake.
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [Theme.panel.opacity(0), Theme.panel], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .sweepScrollers()
            } else {
                deviceCards
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    private var deviceCards: some View {
        VStack(spacing: 6) {
            ForEach(summary.devices) { device in
                CompanionDeviceCard(device: device, now: now, secondary: secondary, tertiary: tertiary, hairline: hairline)
            }
        }
    }

    private var emptyDevices: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "applewatch")
                .font(.system(size: 15))
                .foregroundStyle(tertiary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "No device paired yet"))
                    .font(Theme.ui(.body, .medium))
                    .foregroundStyle(secondary)
                Text(canPair
                     ? String(localized: "Open Uncoil on the watch and tap Find Mac, then allow it here.")
                     : String(localized: "Pairing becomes available once the bridge is running."))
                    .font(Theme.ui(.small))
                    .foregroundStyle(tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel)
                .strokeBorder(hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("companion.popover.noDevices")
    }

    // MARK: - Pairing requests

    private var requestsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Pairing requests"))
                .font(Theme.mono(.micro, .medium))
                .foregroundStyle(tertiary)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            ForEach(pairRequests) { request in
                CompanionPairRequestCard(
                    request: request, now: now, secondary: secondary, tertiary: tertiary,
                    highContrast: highContrast, reduceMotion: reduceMotion,
                    approve: { actions.approveRequest(request.id) },
                    deny: { actions.denyRequest(request.id) }
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.popover.requests")
    }

    // MARK: - Pairing

    private func pairingPanel(_ pairing: CompanionPairingDisplay) -> some View {
        let remaining = max(0, Int(pairing.expiresAt.timeIntervalSince(now).rounded(.up)))
        return VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Pairing code"))
                .font(Theme.mono(.micro, .medium))
                .foregroundStyle(tertiary)
                .textCase(.uppercase)
            HStack(alignment: .center, spacing: 10) {
                Text(CompanionSettingsPage.grouped(pairing.code))
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .foregroundStyle(remaining > 0 ? Theme.text : tertiary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("companion.popover.code")
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    smallButton(String(localized: "New code"), id: "companion.popover.newCode", action: actions.newPairingCode)
                    smallButton(String(localized: "Stop pairing"), id: "companion.popover.stopPairing", action: actions.stopPairing)
                }
            }
            Text(remaining > 0
                 ? String(localized: "Expires in \(CompanionSettingsPage.clock(remaining)) · \(String(pairing.attemptsLeft)) tries left")
                 : String(localized: "This code expired."))
                .font(Theme.mono(.small))
                .foregroundStyle(secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.popover.pairing")
    }

    private func smallButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.ui(.small, .medium))
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(CompanionPopoverPillStyle(highContrast: highContrast, reduceMotion: reduceMotion))
        .accessibilityIdentifier(id)
    }

    // MARK: - Actions

    private var actionList: some View {
        VStack(spacing: 2) {
            CompanionPopoverActionRow(
                icon: "send",
                title: String(localized: "Send Test Notification"),
                detail: testSent
                    ? String(localized: "Sent. It appears on every connected device.")
                    : (canSendTest ? nil : String(localized: "Needs a running bridge and a paired device.")),
                detailTint: testSent ? Theme.ok : tertiary,
                enabled: canSendTest,
                identifier: "companion.popover.test",
                highContrast: highContrast,
                reduceMotion: reduceMotion,
                action: actions.sendTest
            )
            if pairing == nil {
                CompanionPopoverActionRow(
                    icon: "password",
                    title: String(localized: "Show Pairing Code"),
                    detail: canPair ? nil : String(localized: "Available once the bridge is running."),
                    detailTint: tertiary,
                    enabled: canPair,
                    identifier: "companion.popover.pair",
                    highContrast: highContrast,
                    reduceMotion: reduceMotion,
                    action: actions.showPairingCode
                )
            }
            CompanionPopoverActionRow(
                icon: "settings",
                title: String(localized: "Open Settings"),
                detail: nil,
                detailTint: tertiary,
                enabled: true,
                trailingChevron: true,
                identifier: "companion.popover.settings",
                highContrast: highContrast,
                reduceMotion: reduceMotion,
                action: actions.openSettings
            )
            .accessibilityHint(String(localized: "Opens the Watch & iPhone settings"))
        }
        .padding(Self.actionListInset)
    }

    /// Between the popover's edge and the action rows. The last row sits in
    /// the popover's bottom corners, so its fill derives its radius from it.
    fileprivate static let actionListInset: CGFloat = 6
}

// MARK: - Device card

/// One paired device: its name, whether it is live, and its state. An iPhone
/// has two halves — the phone's connection and its watch — each with its own
/// glyph; a watch connected to the Mac itself has one line.
private struct CompanionDeviceCard: View {
    let device: CompanionDeviceStatus
    let now: Date
    let secondary: Color
    let tertiary: Color
    let hairline: Color

    private var watch: CompanionWatchState { device.connected ? device.watch : .unknown }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(device.name)
                    .font(Theme.ui(.body, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(device.name)
                Spacer(minLength: 6)
                Text(device.connected ? String(localized: "Live") : String(localized: "Offline"))
                    .font(Theme.mono(.micro, .semibold))
                    .foregroundStyle(device.connected ? Theme.ok : secondary)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(device.connected ? Theme.successSurface : Theme.statusSurface, in: Capsule())
            }
            if device.isWatch {
                line(symbol: "applewatch", tint: device.connected ? Theme.ok : tertiary, text: device.phoneLabel(now: now))
            } else {
                line(symbol: "iphone", tint: device.connected ? Theme.ok : tertiary, text: device.phoneLabel(now: now))
                line(symbol: "applewatch", tint: watch.tint, text: device.watchLabel)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("companion.popover.device.\(device.id.uuidString)")
    }

    private func line(symbol: String, tint: Color, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.ui(.small))
                .foregroundStyle(secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Pairing request card

/// One device asking to pair: who, the code to compare, the time left, and
/// Allow / Deny.
private struct CompanionPairRequestCard: View {
    let request: CompanionPairRequestDisplay
    let now: Date
    let secondary: Color
    let tertiary: Color
    let highContrast: Bool
    let reduceMotion: Bool
    let approve: () -> Void
    let deny: () -> Void

    var body: some View {
        let remaining = max(0, Int(request.expiresAt.timeIntervalSince(now).rounded(.up)))
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: request.kind == .watch ? "applewatch" : "iphone")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.warn)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(request.deviceName)
                    .font(Theme.ui(.body, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(request.deviceName)
                Spacer(minLength: 6)
                Text(CompanionSettingsPage.clock(remaining))
                    .font(Theme.mono(.small))
                    .foregroundStyle(tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(String(localized: "Expires in \(CompanionSettingsPage.clock(remaining))"))
            }
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "Code"))
                        .font(Theme.mono(.micro, .medium))
                        .foregroundStyle(tertiary)
                        .textCase(.uppercase)
                    Text(CompanionApprovalCode.grouped(request.code))
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("companion.popover.request.code")
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                Button(action: deny) {
                    Text(String(localized: "Deny"))
                        .font(Theme.ui(.small, .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(CompanionPopoverPillStyle(highContrast: highContrast, reduceMotion: reduceMotion))
                .accessibilityIdentifier("companion.popover.request.deny")
                Button(action: approve) {
                    Text(String(localized: "Allow"))
                        .font(Theme.ui(.small, .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(CompanionPopoverPrimaryStyle(reduceMotion: reduceMotion))
                .accessibilityIdentifier("companion.popover.request.allow")
            }
            Text(String(localized: "Allow only if the watch shows the same code."))
                .font(Theme.ui(.small))
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warnSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel)
            .strokeBorder(Theme.warn.opacity(highContrast ? 0.9 : 0.4), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.popover.request.\(request.id.uuidString)")
    }
}

/// The filled button for Allow.
private struct CompanionPopoverPrimaryStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        Rendered(configuration: configuration, reduceMotion: reduceMotion)
    }

    private struct Rendered: View {
        let configuration: Configuration
        let reduceMotion: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(Theme.textOnHighlight)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(
                    configuration.isPressed ? Theme.highlightActive : (hovering ? Theme.highlightHover : Theme.highlight),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                )
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Theme.Motion.quick, value: hovering)
        }
    }
}

// MARK: - Controls

/// A full-width action: glyph, title, an optional line under it. Fills under
/// the pointer like a menu item; no animation under Reduce Motion.
private struct CompanionPopoverActionRow: View {
    let icon: String
    let title: String
    let detail: String?
    let detailTint: Color
    let enabled: Bool
    var trailingChevron = false
    let identifier: String
    let highContrast: Bool
    let reduceMotion: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: detail == nil ? .center : .top, spacing: 9) {
                TablerIcon(name: icon, size: 13, color: enabled ? Theme.highlight : Theme.textFaint)
                    .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.ui(.body, .medium))
                        .foregroundStyle(enabled ? Theme.text : (highContrast ? Theme.textDim : Theme.textFaint))
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(Theme.ui(.small))
                            .foregroundStyle(detailTint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if trailingChevron {
                    TablerIcon(name: "chevron-right", size: 11, color: Theme.textFaint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovering && enabled ? Theme.panelHover : .clear,
                in: RoundedRectangle(cornerRadius: Theme.Radius.concentric(
                    Theme.Radius.sheet, inset: CompanionStatusPopover.actionListInset
                ))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Theme.Motion.quick, value: hovering)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityIdentifier(identifier)
    }
}

/// The small bordered buttons beside the pairing code.
private struct CompanionPopoverPillStyle: ButtonStyle {
    let highContrast: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        Rendered(configuration: configuration, highContrast: highContrast, reduceMotion: reduceMotion)
    }

    private struct Rendered: View {
        let configuration: Configuration
        let highContrast: Bool
        let reduceMotion: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    configuration.isPressed ? Theme.panelActive : (hovering ? Theme.panelHover : Theme.panel),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.chip)
                        .strokeBorder(hovering || highContrast ? Theme.highlightBorder : Theme.border, lineWidth: 1)
                )
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Theme.Motion.quick, value: hovering)
        }
    }
}
