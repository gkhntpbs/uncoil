import SwiftUI

/// Uncoil's palette on the wrist.
///
/// Transcribed by hand from the Mac app's dark preset (`ThemePalette.dark` in
/// `App/Theme/ThemeStore.swift`); the watch cannot link the Mac's theme, so a
/// palette change there has to be carried over here too. The watch is always
/// dark, so only the dark values are used.
enum WatchTheme {
    // Brand
    static let brand = Color(hex: 0x8B5CF6)
    static let highlight = Color(hex: 0xA78BFA)
    static let highlightMuted = Color(hex: 0x2A203B)

    // Surfaces and text
    static let background = Color(hex: 0x0F0F11)
    static let panel = Color(hex: 0x1A1A1E)
    static let border = Color(hex: 0x2A2A30)
    static let text = Color(hex: 0xE9E9EC)
    static let textDim = Color(hex: 0x86868F)

    // Meanings
    static let ok = Color(hex: 0x4ADE80)
    static let warn = Color(hex: 0xFBBF24)
    static let danger = Color(hex: 0xFB7185)
    static let info = Color(hex: 0x60A5FA)

    // Agent marks
    static let claude = Color(hex: 0xD97757)
    static let codex = Color(hex: 0x3B82F6)
    static let gemini = Color(hex: 0x3186FF)
    static let antigravity = Color(hex: 0x6E9BFF)

    /// The page background: a violet glow at the top fading into the app's
    /// own near-black — Uncoil's identity without costing contrast.
    static func pageBackground(dimmed: Bool) -> LinearGradient {
        LinearGradient(
            colors: dimmed ? [.black, .black] : [highlightMuted, background.opacity(0.0)],
            startPoint: .top,
            endPoint: .center
        )
    }

    /// The brand mark's fill.
    static let markGradient = LinearGradient(colors: [highlight, brand], startPoint: .topTrailing, endPoint: .bottomLeading)

    static func color(for kind: CompanionEventKind) -> Color {
        switch kind {
        case .permission: warn
        case .input: info
        case .turnDone: ok
        case .backgroundWait: highlight
        case .problem: danger
        case .test, .unknown: textDim
        }
    }

    /// The event kinds in a word or two, for a row on a 40 mm screen.
    static func shortHeadline(_ kind: CompanionEventKind) -> String {
        switch kind {
        case .permission: "Permission"
        case .input: "Needs input"
        case .turnDone: "Turn done"
        case .backgroundWait: "Background"
        case .problem: "Problem"
        case .test: "Test"
        case .unknown: "Uncoil"
        }
    }

    static func color(provider: String) -> Color {
        switch provider {
        case "claude": claude
        case "codex": codex
        case "gemini": gemini
        case "antigravity": antigravity
        default: highlight
        }
    }

    /// The same three bands the Mac's usage chip uses (`UsageDisplay.Severity`):
    /// 15% or less left is critical, 40% or less is low.
    static func color(remaining: Double?) -> Color {
        guard let remaining else { return textDim }
        if remaining <= 15 { return danger }
        if remaining <= 40 { return warn }
        return ok
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// The spiral from the app icon, as a template image in the brand colours.
struct UncoilMark: View {
    var size: CGFloat = 18
    var dimmed = false

    var body: some View {
        Image("UncoilMark")
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(dimmed ? AnyShapeStyle(WatchTheme.textDim) : AnyShapeStyle(WatchTheme.markGradient))
            .accessibilityHidden(true)
    }
}

/// Words for times, the way the Mac's usage card says them
/// (`UsageDisplay.duration`): coarse on purpose, so nothing redraws every
/// second and a reset days away does not count minutes.
enum WatchTime {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 3600 { return "\(max(1, total / 60))m" }
        if total < 86_400 {
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        }
        return "\(total / 86_400)d"
    }

    /// "in 2h 14m", or "now" for a reset that is due.
    static func until(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        return seconds > 30 ? "in \(duration(seconds))" : "now"
    }

    /// "2m ago", "just now".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds > 45 ? "\(duration(seconds)) ago" : "just now"
    }

    /// The reset part of a window: "2h 14m" or the provider's own words.
    static func reset(_ window: CompanionUsageWindow, now: Date) -> String? {
        if let date = window.resetsAt { return until(date, now: now) }
        return window.resetNote
    }
}
