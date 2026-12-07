import SwiftUI

/// The fixed top of the sidebar: a field that opens the command palette, and
/// Uncoil's own pages pinned as tiles beneath it.
///
/// It stays put while the project tree scrolls under it, so the places that
/// are not a project — what needs attention, the extensions, settings — are
/// one click away from anywhere. The tiles are a list (`Page`), not a layout:
/// a new page is a new case, and the grid wraps it onto the next row.
struct SidebarPinnedPages: View {
    /// A page that has a tile.
    enum Page: CaseIterable, Identifiable {
        case attention
        case extensions
        case settings

        var id: Self { self }
    }

    let onOpenPalette: () -> Void
    let onOpenAttention: (AttentionItem) -> Void
    let onExtensions: () -> Void
    let onSettings: () -> Void
    let settingsHelp: String
    let settingsBadgeCount: Int
    let settingsBadgeLabel: String

    /// Tiles per row. Three keeps each tile wide enough to read as a surface
    /// rather than a button at the narrowest sidebar.
    private static let columns = 3

    var body: some View {
        VStack(spacing: Theme.Space.tight) {
            SidebarSearchField(action: onOpenPalette)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: Theme.Space.tight),
                    count: Self.columns
                ),
                spacing: Theme.Space.tight
            ) {
                ForEach(Page.allCases) { page in
                    tile(for: page)
                }
            }
        }
        .padding(.horizontal, Theme.Space.snug)
    }

    @ViewBuilder
    private func tile(for page: Page) -> some View {
        switch page {
        case .attention:
            AttentionRailButton(onOpen: onOpenAttention, style: .tile)
        case .extensions:
            PinnedPageTile(iconName: "puzzle", tint: Theme.highlight, help: String(localized: "Extensions"), action: onExtensions)
                .accessibilityIdentifier("sidebar.extensionsButton")
        case .settings:
            PinnedPageTile(iconName: "settings", help: settingsHelp, action: onSettings)
                .countBadge(settingsBadgeCount, label: settingsBadgeLabel)
                .accessibilityIdentifier("sidebar.settingsButton")
        }
    }
}

/// What a pinned tile looks like: a soft surface lifted off the sidebar, one
/// glyph in it. The surface brightens under the pointer and gives under a
/// click, like every other control in the app.
struct PinnedTileSurface<Content: View>: View {
    var hovering: Bool
    @ViewBuilder var content: () -> Content

    static var height: CGFloat { 40 }

    var body: some View {
        content()
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(
                hovering ? Theme.panelHover : Theme.panel,
                in: RoundedRectangle(cornerRadius: Theme.Radius.panel)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
    }
}

/// A pinned page: a glyph that opens it, its name on hover.
struct PinnedPageTile: View {
    let iconName: String
    var tint: Color? = nil
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            PinnedTileSurface(hovering: hovering) {
                TablerIcon(name: iconName, size: 17, color: tint ?? (hovering ? Theme.text : Theme.textDim))
            }
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .infoHelp(help)
    }
}

/// Looks like a search field; opens the command palette, which is where
/// searching happens. A field that only *looked* editable and then did
/// something else would be a trap, so it says where it goes: the shortcut is
/// printed at its end.
struct SidebarSearchField: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.tight) {
                TablerIcon(name: "search", size: 13, color: Theme.textFaint)
                Text("Search or jump to…")
                    .font(Theme.ui(.body))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                Spacer(minLength: Theme.Space.hair)
                Text("⌘K")
                    .font(Theme.mono(.small, .medium))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, Theme.Space.snug - 2)
            .frame(height: 32)
            .background(
                hovering ? Theme.panelHover : Theme.panel,
                in: RoundedRectangle(cornerRadius: Theme.Radius.panel)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .accessibilityLabel(String(localized: "Search or jump to"))
        .accessibilityIdentifier("sidebar.searchField")
        .infoHelp(String(localized: "Open the command palette (⌘K)"))
    }
}
