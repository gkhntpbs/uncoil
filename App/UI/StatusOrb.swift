import SwiftUI

/// Animated status indicator: each state has its own tiny motion signature.
/// - running: three dots orbiting (agent thinking/working)
/// - waitingForPermission / waitingForInput: pulsing glow (needs the human)
/// - completed: calm solid dot with a soft ring
/// - suspended / hibernated: hollow ring (stopped on purpose)
/// - idle / terminated: static dim dot
struct StatusOrb: View {
    let status: AgentSessionStatus
    var size: CGFloat = 12
    @ObservedObject private var motion = AttentionMotion.shared
    @ObservedObject private var clock = AttentionClock.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Colour, motion and style from the same resolver the sidebar row uses.
    private var orb: AttentionResolver.Orb {
        AttentionResolver.orb(
            status: status,
            settings: motion.settings,
            environment: motion.environment(reduceMotion: reduceMotion)
        )
    }

    var body: some View {
        let orb = orb
        let displayed = orb.displayed
        // Attention states lose their colour, not their shape, when the orb's
        // colour is switched off: the dot still says "waiting", just neutrally.
        let color = orb.colorful || !displayed.needsAttention ? displayed.color : Theme.textDim
        Group {
            if orb.hidden {
                Color.clear
            } else {
                switch displayed {
                // With motion off, the orb keeps its colour and loses its
                // motion — the same bargain the sidebar row makes. A still dot
                // still says "running"; a list of them does not flicker.
                case .running, .thinking, .waitingForSubagents, .waitingForBackground:
                    if orb.orbits {
                        OrbitingDots(color: color, size: size, paused: !clock.isRunning)
                    } else {
                        StillOrb(color: color, size: size)
                    }
                case .waitingForPermission, .waitingForInput:
                    if orb.pulses {
                        PulsingOrb(
                            color: color,
                            size: size,
                            animation: motion.settings.animation,
                            paused: !clock.isRunning
                        )
                    } else {
                        StillOrb(color: color, size: size, ring: true)
                    }
                case .completed:
                    ZStack {
                        Circle()
                            .strokeBorder(color.opacity(0.35), lineWidth: 1)
                        Circle()
                            .fill(color)
                            .frame(width: size * 0.45, height: size * 0.45)
                    }
                // A hollow ring, not a dot: asleep is not a level of activity,
                // it is the absence of one, and a dimmer dot reads as "quiet"
                // rather than "stopped on purpose".
                case .suspended, .hibernated:
                    Circle()
                        .strokeBorder(color.opacity(0.8), lineWidth: 1)
                        .frame(width: size * 0.62, height: size * 0.62)
                case .idle, .terminated, .unknown:
                    Circle()
                        .fill(color.opacity(0.7))
                        .frame(width: size * 0.42, height: size * 0.42)
                }
            }
        }
        .frame(width: size, height: size)
        .onAppear { AttentionClock.shared.startIfNeeded() }
    }
}

/// Three dots circling a common center — the "agent at work" signature.
private struct OrbitingDots: View {
    let color: Color
    let size: CGFloat
    var paused = false

    var body: some View {
        TimelineView(.animation(
            minimumInterval: 1.0 / 15.0,
            paused: paused || LaunchConfig.shared.disableAnimations
        )) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let radius = canvasSize.width * 0.32
                for index in 0..<3 {
                    let angle = t * 2.4 + Double(index) * (.pi * 2 / 3)
                    let position = CGPoint(
                        x: center.x + cos(angle) * radius,
                        y: center.y + sin(angle) * radius
                    )
                    let dotSize = canvasSize.width * 0.24
                    let rect = CGRect(
                        x: position.x - dotSize / 2,
                        y: position.y - dotSize / 2,
                        width: dotSize,
                        height: dotSize
                    )
                    canvas.fill(
                        Path(ellipseIn: rect),
                        with: .color(color.opacity(index == 0 ? 1 : 0.55))
                    )
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// The orb with its motion removed: colour, and a ring when it is waiting.
private struct StillOrb: View {
    let color: Color
    let size: CGFloat
    var ring: Bool = false

    var body: some View {
        ZStack {
            if ring {
                Circle()
                    .strokeBorder(color.opacity(0.5), lineWidth: 1)
                    .frame(width: size, height: size)
            }
            Circle()
                .fill(color)
                .frame(width: size * 0.42, height: size * 0.42)
        }
        .frame(width: size, height: size)
    }
}

/// Breathing glow — attention needed, without being a notification banner.
/// On the same clock, period and curve as the sidebar rows, so a marked row
/// and its orb move together.
private struct PulsingOrb: View {
    let color: Color
    let size: CGFloat
    let animation: AttentionAnimationSettings
    var paused = false

    var body: some View {
        TimelineView(.animation(
            minimumInterval: AttentionPhase.frameInterval(period: animation.period, curve: animation.curve),
            paused: paused || LaunchConfig.shared.disableAnimations
        )) { context in
            let phase = AttentionPhase.value(
                at: context.date,
                epoch: AttentionPhase.sharedEpoch,
                period: animation.period,
                curve: animation.curve
            )
            ZStack {
                Circle()
                    .fill(color.opacity(0.18 + phase * 0.25))
                    .frame(width: size, height: size)
                    .scaleEffect(0.8 + phase * 0.5)
                Circle()
                    .fill(color)
                    .frame(width: size * 0.42, height: size * 0.42)
            }
            .frame(width: size, height: size)
        }
    }
}
