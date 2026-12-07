import SwiftUI

/// A screen's title bar: the window's own title-bar row, used as the screen's
/// header instead of a card below it.
///
/// Exactly as tall as that row, so everything in it shares a centre line with
/// the traffic lights; edge to edge, with a hairline under it; lit faintly
/// from the leading edge in `tint`, so a glance says whose screen this is
/// before any text is read. Controls inside mark themselves with
/// ``View/titlebarHitTarget()`` — the gaps between them still move the window.
struct TitleBar<Content: View>: View {
    var tint: Color
    var identifier: String
    @ViewBuilder var content: () -> Content

    @Environment(\.titlebarLeadingInset) private var leadingInset

    static var height: CGFloat { SidebarView.titlebarClearance }

    var body: some View {
        HStack(spacing: Theme.Space.tight) {
            content()
        }
        .padding(.leading, leadingInset + Theme.Space.tight)
        .padding(.trailing, Theme.Space.tight)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(
            LinearGradient(
                colors: [tint.opacity(0.07), .clear],
                startPoint: .leading,
                endPoint: UnitPoint(x: 0.45, y: 0.5)
            )
            .background(Theme.bg)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// The widest a screen's name may be in its title bar. A long name is
/// truncated, with the whole of it on hover, rather than squeezing the
/// controls and metadata beside it.
enum TitleBarMetrics {
    static let maxTitleWidth: CGFloat = 200
}

/// A bare glyph button for the title bar: no box, a fill under the pointer.
struct TitleBarIconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 22, height: 22)
                .background(
                    hovering ? Theme.panelHover : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
                )
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .infoHelp(help)
    }
}
