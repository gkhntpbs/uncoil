import SwiftUI
import AppKit

/// VS Code–style command palette overlaid on the main window. Keyboard-first:
/// ⌘K toggles, Esc closes, ↑/↓ navigate, Enter runs. Presentation only — the
/// model computes results, MainWindow performs the chosen action.
struct CommandPaletteOverlay: View {
    @ObservedObject var model: PaletteModel
    @FocusState private var searchFocused: Bool
    /// Last pointer position seen by a row's hover. Used to tell a genuine
    /// mouse move (claims selection) from rows scrolling under a stationary
    /// cursor during keyboard navigation (must be ignored, or hover would
    /// fight the arrow keys and pin selection to whatever sits under the mouse).
    @State private var lastHoverLocation: CGPoint?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                // Dimmed backdrop — click to dismiss.
                Color.black.opacity(0.38)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { model.close() }

                panel
                    .frame(width: 560)
                    .padding(.top, max(72, geo.size.height * 0.15))
                    // The panel arrives on its own, slightly ahead of the
                    // backdrop: a surface that only fades in reads as a picture
                    // of a palette rather than one being opened.
                    .transition(
                        .scale(scale: 0.96, anchor: .top).combined(with: .opacity)
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
        .onAppear {
            // Nothing transient stays up behind the palette, and hover help
            // cannot open over it.
            TransientPopups.shared.overlayDidAppear()
            focusSearchField()
        }
        .onDisappear { TransientPopups.shared.overlayDidDisappear() }
    }

    /// Moves keyboard focus into the search field on open. The overlay mounts
    /// fresh each time (conditional in MainWindow's ZStack), but a SwiftTerm
    /// NSView usually holds first responder and SwiftUI's @FocusState does not
    /// reliably take on the same runloop turn the overlay is inserted. Resign
    /// the current responder, then assert focus across a few turns so the field
    /// wins every time — and re-assert if the responder is stolen back.
    private func focusSearchField() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        searchFocused = true
        for delay in [0.02, 0.06, 0.15, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if !searchFocused { searchFocused = true }
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            searchField
            if model.askPrompt != nil { askBanner }
            Divider().overlay(Theme.border)
            results
            Divider().overlay(Theme.border)
            footer
        }
        .background(Theme.bg)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sheet))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sheet)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .elevated(.floating)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette.container")
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            TablerIcon(name: "search", size: 14, color: Theme.textDim)
            TextField(model.askPrompt == nil
                      ? String(localized: "Search commands, find files, jump to a project… (? to ask)")
                      : String(localized: "Ask the project's agents…"),
                      text: $model.query)
                .textFieldStyle(.plain)
                .font(Theme.mono(.large))
                .foregroundStyle(Theme.text)
                .focused($searchFocused)
                .accessibilityIdentifier("palette.searchField")
            if !model.query.isEmpty {
                Text("\(model.flatItems.count)")
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    /// Says who is about to be asked and where, so the list below reads as a
    /// choice of target rather than as search results.
    private var askBanner: some View {
        HStack(spacing: 8) {
            TablerIcon(name: "sparkles", size: 12, color: Theme.highlight)
            Text(model.askProjectName ?? String(localized: "No project"))
                .font(Theme.mono(.small, .semibold))
                .foregroundStyle(Theme.text)
            Text(String(localized: "Pick who answers · ↑↓ then Enter"))
                .font(Theme.mono(.micro))
                .foregroundStyle(Theme.textFaint)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .accessibilityIdentifier("palette.askBanner")
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    Color.clear.frame(height: 0).id(Self.topAnchor)
                    if model.flatItems.isEmpty {
                        Text("No result")
                            .font(Theme.mono(.body))
                            .foregroundStyle(Theme.textFaint)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    }
                    let flat = flatWithIndices()
                    ForEach(model.groups) { group in
                        Text(group.title.uppercased())
                            .font(Theme.mono(.micro, .semibold))
                            .foregroundStyle(Theme.textFaint)
                            .kerning(0.7)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, 3)
                        ForEach(group.items) { item in
                            let index = flat[item.id] ?? 0
                            PaletteRow(item: item, selected: index == model.selectedIndex)
                                // Identify rows by stable content id, never the
                                // positional index: a LazyVStack caches subviews by
                                // identity, so a positional id makes it serve stale
                                // rows when the result set changes under the same
                                // indices (rows would not reflect the new query or
                                // the moved selection). Scrolling targets this id.
                                .id(item.id)
                                .accessibilityIdentifier("palette.result.\(index)")
                                .onTapGesture { model.execute(item) }
                                .onContinuousHover(coordinateSpace: .global) { phase in
                                    guard case .active(let location) = phase else { return }
                                    // Ignore hovers where the pointer did not move:
                                    // those come from the list scrolling under a
                                    // stationary cursor as arrow keys change the
                                    // selection. Only a real mouse move claims a row.
                                    if let last = lastHoverLocation,
                                       abs(location.x - last.x) < 1.5,
                                       abs(location.y - last.y) < 1.5 { return }
                                    lastHoverLocation = location
                                    model.hoverSelect(index)
                                }
                        }
                    }
                }
                .padding(.bottom, 8)
                .uncoilScrollers()
            }
            .frame(maxHeight: 400)
            .onChange(of: model.selectedIndex) { _, newIndex in
                // Only the keyboard scrolls. A hover-driven scroll slides the
                // next row under a resting pointer, which then claims the
                // selection and scrolls again.
                guard model.selectionFromKeyboard,
                      let id = model.selectedItem?.id else { return }
                // The first row brings its group header back into view.
                if newIndex == 0 {
                    proxy.scrollTo(Self.topAnchor, anchor: .top)
                    return
                }
                // Minimal scroll: a visible row stays put, an off-screen one is
                // brought just inside the edge it left from.
                withAnimation(Theme.Motion.quick) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private static let topAnchor = "palette.top"

    /// The palette's grammar, always in view: the prefixes are the fastest way
    /// to the right list and were only discoverable by accident before.
    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", String(localized: "Navigate"))
            hint("↵", String(localized: "Open"))
            hint("esc", String(localized: "Close"))
            Spacer(minLength: 8)
            hint(">", String(localized: "Commands"))
            hint("?", String(localized: "Ask"))
            hint("+", String(localized: "Task"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.panel)
        .accessibilityIdentifier("palette.footer")
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.border, lineWidth: 1))
            Text(label)
                .font(Theme.mono(.micro))
                .foregroundStyle(Theme.textFaint)
        }
    }

    private func flatWithIndices() -> [String: Int] {
        var map: [String: Int] = [:]
        for (index, item) in model.flatItems.enumerated() { map[item.id] = index }
        return map
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 11) {
            Group {
                if let provider = item.provider {
                    ProviderMark(provider: provider, size: 13)
                } else {
                    TablerIcon(name: item.iconName, size: 14,
                               color: selected ? Theme.text : Theme.textDim)
                }
            }
            .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(Theme.mono(.large))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            if let status = item.status {
                StatusOrb(status: status, size: 10)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            selected ? Theme.panelActive : .clear,
            in: RoundedRectangle(cornerRadius: Theme.Radius.chip)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
}

/// Installs (once) a local key monitor so ⌘K works even while a SwiftTerm view
/// holds first responder (terminal views swallow key equivalents). While the
/// palette is open it also owns Esc / ↑ / ↓ / Enter so navigation beats the
/// focused text field.
@MainActor
enum PaletteHotkeyMonitor {
    private static var installed = false
    /// One palette per window.
    ///
    /// There is a single key monitor, and it used to close over the first
    /// window's model — so ⌘K in a second window toggled a palette in the
    /// first, where nobody was looking. The event knows which window it was
    /// delivered to, so the right model is a lookup rather than a guess.
    private static var models: [UUID: PaletteModel] = [:]

    static func register(_ model: PaletteModel, for windowID: UUID) {
        models[windowID] = model
    }

    static func forget(_ windowID: UUID) {
        models[windowID] = nil
    }

    private static func model(for window: NSWindow?) -> PaletteModel? {
        guard let id = WindowRegistry.shared.windowID(for: window) else { return nil }
        return models[id]
    }

    static func install(settings: SettingsStore) {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak settings] event in
            guard let settings, let model = model(for: event.window) else { return event }

            // The configurable palette hotkey toggles — read live so a rebind
            // applies without restart. Suppressed in settings / popout windows.
            let binding = settings.commandPaletteHotkey
            if binding.matches(keyCode: event.keyCode,
                               modifiers: event.modifierFlags.rawValue),
               !isAuxiliaryWindow(event.window) {
                model.toggle()
                return nil
            }

            guard model.isOpen else { return event }
            switch event.keyCode {
            case 53: model.close(); return nil                       // Escape
            case 125: model.move(1); return nil                      // Down
            case 126: model.move(-1); return nil                     // Up
            case 36, 76: model.executeSelected(); return nil         // Return / Enter
            default: return event
            }
        }
    }

    private static func isAuxiliaryWindow(_ window: NSWindow?) -> Bool {
        AppWindow.of(window)?.isAuxiliary ?? false
    }
}
