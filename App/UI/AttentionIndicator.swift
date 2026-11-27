import AppKit
import Combine
import SwiftUI

// MARK: - Colour

extension AttentionThemeToken {
    @MainActor var color: Color {
        switch self {
        case .highlight: Theme.highlight
        case .warn: Theme.warn
        case .ok: Theme.ok
        case .info: Theme.info
        case .danger: Theme.danger
        case .accent: Theme.claude
        case .text: Theme.text
        }
    }
}

extension AttentionTrigger {
    /// The colour a `.status` rule draws in: the orb's own, so the row and the
    /// orb never disagree; a moment with no status of its own borrows the
    /// palette's matching accent.
    @MainActor func statusColor(_ status: AgentSessionStatus) -> Color {
        if AttentionTrigger.forStatus(status) == self { return status.color }
        switch self {
        case .permission: return AgentSessionStatus.waitingForPermission.color
        case .input: return AgentSessionStatus.waitingForInput.color
        case .backgroundWait, .subagentWait: return Theme.info
        case .turnDone, .unread: return Theme.highlight
        case .problem: return Theme.danger
        }
    }
}

extension AttentionColor {
    @MainActor func resolved(trigger: AttentionTrigger, status: AgentSessionStatus) -> Color {
        switch self {
        case .status: trigger.statusColor(status)
        case .token(let token): token.color
        case .custom(let hex): Color(hex: hex)
        }
    }
}

// MARK: - Environment

private struct AttentionReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Holds attention motion still as Reduce Motion would, whatever the
    /// system says — for the settings preview and for render tests, which
    /// cannot set the system's own read-only value.
    var attentionReducesMotion: Bool {
        get { self[AttentionReduceMotionKey.self] }
        set { self[AttentionReduceMotionKey.self] = newValue }
    }
}

// MARK: - Clock

/// The one clock every attention animation reads.
///
/// Rows measure their phase from a shared epoch, so a dozen marked rows move
/// together instead of flickering out of step. Nothing ticks while no window
/// can be seen — occluded, the app hidden — and nothing starts until the first
/// window is on screen (`DeferredMotion`).
@MainActor
final class AttentionClock: ObservableObject {
    static let shared = AttentionClock()

    @Published private(set) var isRunning = false
    private var started = false
    private var requestedStart = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AttentionClock.shared.refresh() }
            })
        }
    }

    /// Starts the clock once the first window is visible. Idempotent.
    func startIfNeeded() {
        guard !requestedStart else { return }
        requestedStart = true
        DeferredMotion.start { [weak self] in
            self?.started = true
            self?.refresh()
        }
    }

    func refresh() {
        let running = started && Self.canBeSeen
        if running != isRunning { isRunning = running }
    }

    /// Whether any real window of this app is on screen right now.
    static var canBeSeen: Bool {
        guard let app = NSApp, !app.isHidden else { return false }
        return app.windows.contains {
            $0.isVisible && $0.occlusionState.contains(.visible) && $0.frame.height > 200
        }
    }
}

// MARK: - Drawing

/// The part of an indicator drawn behind the row's content (wash, glow) or in
/// front of it (border, bar, dot).
enum AttentionIndicatorLayerPart { case background, foreground }

/// One frame of an indicator at a given phase. Pure drawing, no state, so a
/// render test can draw any frame.
struct AttentionIndicatorLayer: View {
    let kind: AttentionIndicatorKind
    let color: Color
    let indicator: AttentionIndicatorSettings
    let borderLow: Double
    let borderHigh: Double
    /// 0 = quiet end, 1 = peak. A solid mark is drawn at 1.
    let phase: Double
    let cornerRadius: CGFloat
    let part: AttentionIndicatorLayerPart
    /// Where the row's content starts. The bar and the dot sit in the gap just
    /// before it, clear of the indent rails on the far left.
    var leadingInset: CGFloat = 0

    private func gapOffset(for width: Double) -> CGFloat {
        max(1, leadingInset - 4 - CGFloat(width))
    }

    private var radius: CGFloat {
        indicator.followRowCorners ? cornerRadius : CGFloat(indicator.cornerRadius)
    }

    private var borderOpacity: Double { borderLow + (borderHigh - borderLow) * phase }
    private var washOpacity: Double { indicator.washOpacity * phase }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        switch (kind, part) {
        case (.wash, .background), (.borderAndWash, .background):
            shape.fill(color.opacity(washOpacity))
        case (.border, .foreground), (.borderAndWash, .foreground):
            shape.strokeBorder(color.opacity(borderOpacity), lineWidth: CGFloat(indicator.borderWidth))
        case (.leadingBar, .foreground):
            HStack(spacing: 0) {
                Capsule()
                    .fill(color.opacity(borderOpacity))
                    .frame(width: CGFloat(indicator.barWidth))
                    .padding(.vertical, 3)
                    .padding(.leading, gapOffset(for: indicator.barWidth))
                Spacer(minLength: 0)
            }
        case (.dot, .foreground):
            HStack(spacing: 0) {
                Circle()
                    .fill(color.opacity(max(borderOpacity, 0.35)))
                    .frame(width: CGFloat(indicator.dotSize), height: CGFloat(indicator.dotSize))
                    .padding(.leading, gapOffset(for: indicator.dotSize))
                Spacer(minLength: 0)
            }
        case (.glow, .background):
            // An inner glow: drawn inside the row and clipped to it, because a
            // shadow outside would be cut off by the outline view's row bounds.
            shape
                .strokeBorder(color.opacity(borderOpacity), lineWidth: CGFloat(indicator.glowRadius))
                .blur(radius: CGFloat(indicator.glowRadius) / 2)
                .clipShape(shape)
        default:
            EmptyView()
        }
    }
}

/// Draws a row's attention mark: geometry from the settings, phase from the
/// shared clock, solid when it may not move. Never changes the row's size —
/// the outline view caches row heights.
struct AttentionIndicatorModifier: ViewModifier {
    let appearance: AttentionAppearance
    let color: Color
    let settings: AttentionSettings
    /// The resolver and the list's budget both let this row move.
    let moving: Bool
    /// When the current occurrence began: the epoch of an unsynchronised row
    /// and the start of `stopAfter`.
    let occurredAt: Date
    var cornerRadius: CGFloat = Theme.Radius.chip
    var leadingInset: CGFloat = 0

    @ObservedObject private var clock = AttentionClock.shared
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.attentionReducesMotion) private var forcedReduceMotion
    @State private var expiredOccurrence: Date?

    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    private var animation: AttentionAnimationSettings { settings.animation }

    private var stopDate: Date? {
        animation.stopAfter.limit(period: animation.period).map { occurredAt.addingTimeInterval($0) }
    }

    private var isMoving: Bool {
        guard moving, appearance.isMarked, clock.isRunning else { return false }
        if reduceMotion && animation.respectReduceMotion { return false }
        return expiredOccurrence != occurredAt
    }

    private var epoch: Date {
        animation.synchronised ? AttentionPhase.sharedEpoch : occurredAt
    }

    private func phase(at date: Date) -> Double {
        if let stopDate, date >= stopDate { return 1 }
        return AttentionPhase.value(at: date, epoch: epoch, period: animation.period, curve: animation.curve)
    }

    @ViewBuilder
    private func layer(_ part: AttentionIndicatorLayerPart) -> some View {
        if appearance.isMarked {
            if isMoving {
                if animation.curve == .step {
                    // A blink changes twice a cycle; redrawing it more often
                    // would cost frames for nothing.
                    TimelineView(.periodic(from: epoch, by: AttentionPhase.frameInterval(period: animation.period, curve: .step))) { context in
                        frame(part, phase: phase(at: context.date))
                    }
                } else {
                    TimelineView(.animation(
                        minimumInterval: AttentionPhase.frameInterval(period: animation.period, curve: animation.curve),
                        paused: !clock.isRunning
                    )) { context in
                        frame(part, phase: phase(at: context.date))
                    }
                }
            } else {
                frame(part, phase: 1)
            }
        }
    }

    private func frame(_ part: AttentionIndicatorLayerPart, phase: Double) -> some View {
        AttentionIndicatorLayer(
            kind: appearance.indicator,
            color: color,
            indicator: settings.indicator,
            borderLow: appearance.borderOpacityLow,
            borderHigh: appearance.borderOpacityHigh,
            phase: phase,
            cornerRadius: cornerRadius,
            part: part,
            leadingInset: leadingInset
        )
        .allowsHitTesting(false)
    }

    func body(content: Content) -> some View {
        content
            .background { layer(.background) }
            .overlay { layer(.foreground) }
            .task(id: stopDate.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "never") {
                guard moving, let stopDate else { return }
                let wait = stopDate.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .milliseconds(Int(wait * 1000))) }
                guard !Task.isCancelled else { return }
                expiredOccurrence = occurredAt
            }
            .onAppear { AttentionClock.shared.startIfNeeded() }
    }
}

extension View {
    func attentionIndicator(
        _ appearance: AttentionAppearance,
        color: Color,
        settings: AttentionSettings,
        moving: Bool,
        occurredAt: Date,
        cornerRadius: CGFloat = Theme.Radius.chip,
        leadingInset: CGFloat = 0
    ) -> some View {
        modifier(AttentionIndicatorModifier(
            appearance: appearance,
            color: color,
            settings: settings,
            moving: moving,
            occurredAt: occurredAt,
            cornerRadius: cornerRadius,
            leadingInset: leadingInset
        ))
    }
}
