import SwiftUI

/// What the top of the sidebar holds: the search field, and which pages are
/// pinned there as tiles, in what order.
struct SidebarSettingsPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var dragging: SidebarPinnedPrefs.Page?

    private var prefs: SidebarPinnedPrefs { settings.sidebarPinned }

    var body: some View {
        SettingsPage(title: String(localized: "Sidebar")) {
            Section("Search") {
                Toggle(isOn: Binding(
                    get: { prefs.showsSearch },
                    set: { value in
                        var next = prefs
                        next.showsSearch = value
                        settings.setSidebarPinned(next)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show a search field at the top")
                        Text("It opens the command palette, which ⌘K opens from anywhere as well.")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .accessibilityIdentifier("sidebarSettings.showsSearch")
            }

            Section("Pinned pages") {
                VStack(alignment: .leading, spacing: 4) {
                    if prefs.pages.isEmpty {
                        Text("Nothing is pinned. The sidebar starts straight with your projects.")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                    }
                    ForEach(prefs.pages) { page in
                        pinnedRow(page)
                    }
                    if !prefs.pages.isEmpty {
                        Text("Drag to reorder, here or on the tiles themselves. Right-click a tile to remove it.")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
            }

            if !prefs.unpinned.isEmpty {
                Section("Not pinned") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(prefs.unpinned) { page in
                            addableRow(page)
                        }
                    }
                }
            }

            if prefs != .default {
                Section {
                    Button("Restore Defaults") { settings.setSidebarPinned(.default) }
                        .buttonStyle(GhostButtonStyle())
                        .accessibilityIdentifier("sidebarSettings.restore")
                }
            }
        }
    }

    private func pinnedRow(_ page: SidebarPinnedPrefs.Page) -> some View {
        HStack(spacing: 10) {
            TablerIcon(name: "grip-vertical", size: 12, color: Theme.textFaint)
            TablerIcon(name: page.iconName, size: 13, color: Theme.textDim)
            Text(page.title)
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.text)
            Spacer()
            Button {
                settings.setSidebarPinned(prefs.removing(page))
            } label: {
                TablerIcon(name: "x", size: 11, color: Theme.textFaint)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Unpin"))
            .accessibilityIdentifier("sidebarSettings.remove.\(page.rawValue)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            dragging == page ? Theme.panelActive : Theme.panel,
            in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
        )
        .onDrag {
            dragging = page
            return NSItemProvider(object: page.rawValue as NSString)
        }
        .onDrop(of: [.text], delegate: PinnedRowDropDelegate(
            target: page, prefs: prefs, dragging: $dragging,
            apply: { settings.setSidebarPinned($0) }
        ))
        .accessibilityIdentifier("sidebarSettings.row.\(page.rawValue)")
    }

    private func addableRow(_ page: SidebarPinnedPrefs.Page) -> some View {
        HStack(spacing: 10) {
            TablerIcon(name: page.iconName, size: 13, color: Theme.textFaint)
            Text(page.title)
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textDim)
            Spacer()
            Button("Pin") { settings.setSidebarPinned(prefs.adding(page)) }
                .buttonStyle(GhostButtonStyle())
                .accessibilityIdentifier("sidebarSettings.add.\(page.rawValue)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
    }
}

private struct PinnedRowDropDelegate: DropDelegate {
    let target: SidebarPinnedPrefs.Page
    let prefs: SidebarPinnedPrefs
    @Binding var dragging: SidebarPinnedPrefs.Page?
    let apply: (SidebarPinnedPrefs) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target,
              let index = prefs.pages.firstIndex(of: target) else { return }
        apply(prefs.moving(dragging, to: index))
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
