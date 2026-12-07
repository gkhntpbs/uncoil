import SwiftUI

/// The fixed top of the sidebar: Uncoil's own pages pinned as tiles, and — if
/// the user turned it on — a field that opens the command palette.
///
/// It stays put while the project tree scrolls under it. What it holds is the
/// user's (`SidebarPinnedPrefs`): tiles are added, removed and reordered in
/// Settings › Sidebar, by dragging one onto another, or from a tile's
/// right-click menu. With nothing pinned and no search field it draws nothing.
struct SidebarPinnedPages: View {
    /// The page this window shows, lit among the tiles; nil is home.
    var activePage: SidebarPinnedPrefs.Page? = nil
    let onOpenPalette: () -> Void
    let onOpen: (SidebarPinnedPrefs.Page) -> Void
    let onCustomize: () -> Void
    @EnvironmentObject private var settings: SettingsStore
    @State private var dragging: SidebarPinnedPrefs.Page?

    private var prefs: SidebarPinnedPrefs { settings.sidebarPinned }

    /// Tiles per row: as many as there are, up to three. Two pinned pages
    /// share the width rather than leaving a hole where a third would be.
    private var columns: Int { min(3, max(1, prefs.pages.count)) }

    var isEmpty: Bool { !prefs.showsSearch && prefs.pages.isEmpty }

    var body: some View {
        if !isEmpty {
            VStack(spacing: Theme.Space.tight) {
                if prefs.showsSearch {
                    SidebarSearchField(action: onOpenPalette)
                }
                if !prefs.pages.isEmpty {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: Theme.Space.tight),
                            count: columns
                        ),
                        spacing: Theme.Space.tight
                    ) {
                        ForEach(prefs.pages) { page in
                            tile(page)
                        }
                    }
                }
            }
            .padding(.horizontal, SidebarIndent.outer)
            .padding(.top, Theme.Space.hair)
            .padding(.bottom, Theme.Space.tight)
        }
    }

    private func tile(_ page: SidebarPinnedPrefs.Page) -> some View {
        PinnedPageTile(page: page, isActive: activePage == page, isDragged: dragging == page) { onOpen(page) }
            .onDrag {
                dragging = page
                return NSItemProvider(object: page.rawValue as NSString)
            }
            .onDrop(
                of: [.text],
                delegate: PinnedTileDropDelegate(
                    target: page,
                    prefs: prefs,
                    dragging: $dragging,
                    apply: { settings.setSidebarPinned($0) }
                )
            )
            .contextMenu {
                Button("Open \(page.title)") { onOpen(page) }
                Divider()
                Button("Remove from Sidebar") {
                    settings.setSidebarPinned(prefs.removing(page))
                }
                Button("Customize Sidebar…", action: onCustomize)
            }
    }
}

/// A pinned page: a soft surface lifted off the sidebar with the page's glyph
/// in it, its name on hover. The surface brightens under the pointer and gives
/// under a click, like every other control in the app — and has the same
/// corners as the rows below it, so the top and the list read as one sidebar.
struct PinnedPageTile: View {
    let page: SidebarPinnedPrefs.Page
    var isActive = false
    var isDragged = false
    let action: () -> Void
    @State private var hovering = false

    static let height: CGFloat = 40

    var body: some View {
        Button(action: action) {
            TablerIcon(
                name: page.iconName,
                size: 17,
                color: isActive ? Theme.highlight : (hovering ? Theme.text : Theme.textDim)
            )
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .background(
                    isActive ? Theme.highlightMuted : (hovering || isDragged ? Theme.panelHover : Theme.panel),
                    in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SidebarIndent.radius)
                        .strokeBorder(isActive ? Theme.highlightBorder : .clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .infoHelp(page.title)
        .accessibilityLabel(page.title)
        .accessibilityIdentifier("sidebar.pinned.\(page.rawValue)")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

/// Drops one tile onto another's slot.
private struct PinnedTileDropDelegate: DropDelegate {
    let target: SidebarPinnedPrefs.Page
    let prefs: SidebarPinnedPrefs
    @Binding var dragging: SidebarPinnedPrefs.Page?
    let apply: (SidebarPinnedPrefs) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target,
              let index = prefs.pages.firstIndex(of: target) else { return }
        withAnimation(Theme.Motion.quick) { apply(prefs.moving(dragging, to: index)) }
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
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
            .padding(.horizontal, Theme.Space.tight)
            .frame(height: 32)
            .background(
                hovering ? Theme.panelHover : Theme.panel,
                in: RoundedRectangle(cornerRadius: SidebarIndent.radius)
            )
            .contentShape(RoundedRectangle(cornerRadius: SidebarIndent.radius))
        }
        .buttonStyle(.pressable)
        .animation(Theme.Motion.quick, value: hovering)
        .onHover { hovering = $0 }
        .accessibilityLabel(String(localized: "Search or jump to"))
        .accessibilityIdentifier("sidebar.searchField")
        .infoHelp(String(localized: "Open the command palette (⌘K)"))
    }
}
