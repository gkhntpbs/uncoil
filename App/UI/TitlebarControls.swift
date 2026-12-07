import AppKit
import SwiftUI

/// Puts the sidebar/palette controls in the title bar, immediately after the
/// traffic lights.
///
/// A SwiftUI overlay cannot do this honestly: it would have to hard-code where
/// the traffic lights are and how tall the title bar is, and both are AppKit's
/// to decide. `NSTitlebarAccessoryViewController` with a leading layout
/// attribute is the mechanism built for exactly this — the system aligns the
/// accessory with the buttons, so there is nothing left to guess.
///
/// They stay there whether the sidebar is open or not: a control that moved
/// house when the sidebar closed is a control you have to look for.
struct TitlebarControls: NSViewRepresentable {
    let onOpenPalette: () -> Void
    /// The window's page state, for the home button. nil draws no home button.
    var navigation: ShellNavigation? = nil
    /// False in a window with no sidebar to toggle — a popped-out session —
    /// which still wants its title-bar row to drag, zoom and pass clicks to
    /// the controls drawn there.
    var showsAccessory = true
    /// Whether the sidebar's own search field is turned on — then the
    /// title-bar search button is only shown while the sidebar is hidden.
    var settings: SettingsStore? = nil
    /// Reports how far the traffic lights and these controls reach into the
    /// window, so content drawn in the title-bar row can start after them.
    var onLeadingExtent: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onOpenPalette: onOpenPalette,
            onLeadingExtent: onLeadingExtent,
            navigation: navigation,
            settings: settings,
            showsAccessory: showsAccessory
        )
    }

    func makeNSView(context: Context) -> NSView {
        let probe = NSView(frame: .zero)
        context.coordinator.attach(to: probe, retries: 5)
        return probe
    }

    func updateNSView(_ probe: NSView, context: Context) {
        context.coordinator.onOpenPalette = onOpenPalette
        context.coordinator.onLeadingExtent = onLeadingExtent
        context.coordinator.attach(to: probe, retries: 5)
    }

    static func dismantleNSView(_ probe: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor
    final class Coordinator {
        var onOpenPalette: () -> Void
        var onLeadingExtent: (CGFloat) -> Void
        let navigation: ShellNavigation?
        let settings: SettingsStore?
        let showsAccessory: Bool
        private var isInstalled = false
        /// How many of the cluster's buttons are showing. The accessory keeps
        /// the width of all three — AppKit lays an accessory out once, and one
        /// resized afterwards stops receiving clicks — and the title bar beside
        /// it starts after the ones actually there.
        private var buttonCount = 2
        private weak var window: NSWindow?
        private var accessory: NSTitlebarAccessoryViewController?
        private var titlebarInteraction: TitlebarInteractionView?
        private var restoreFrame: NSRect?

        init(
            onOpenPalette: @escaping () -> Void,
            onLeadingExtent: @escaping (CGFloat) -> Void = { _ in },
            navigation: ShellNavigation? = nil,
            settings: SettingsStore? = nil,
            showsAccessory: Bool = true
        ) {
            self.settings = settings
            self.onOpenPalette = onOpenPalette
            self.onLeadingExtent = onLeadingExtent
            self.navigation = navigation
            self.showsAccessory = showsAccessory
        }

        /// The probe is not in a window on the first turn of the run loop, so
        /// installation retries the way the frame restorer does.
        func attach(to probe: NSView, retries: Int) {
            DispatchQueue.main.async { [weak self, weak probe] in
                guard let self else { return }
                guard let host = probe?.window else {
                    if retries > 0, let probe { self.attach(to: probe, retries: retries - 1) }
                    return
                }
                window = host
                install(in: host)
                reportLeadingExtent(in: host)
            }
        }

        private func install(in host: NSWindow) {
            guard !isInstalled else { return }
            isInstalled = true
            if showsAccessory { installAccessory(in: host) }
            installInteraction(in: host)
        }

        private func installAccessory(in host: NSWindow) {
            let controller = NSTitlebarAccessoryViewController()
            controller.layoutAttribute = .leading
            let hosting = PassthroughHostingView(
                rootView: WindowControlsCluster(
                    navigation: navigation,
                    settings: settings,
                    onOpenPalette: { [weak self] in self?.onOpenPalette() },
                    onButtonCount: { [weak self] count in self?.resizeAccessory(buttons: count) }
                )
                // Just enough of a gap that the first control does not read as
                // a fourth traffic light.
                .padding(.leading, 2)
                // Held to the leading edge: the accessory is as wide as all
                // three buttons, and fewer must not drift to its middle.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: Self.accessoryWidth(buttons: 3), height: 28)
            hosting.occupiedWidth = { [weak self] in
                Self.accessoryWidth(buttons: self?.buttonCount ?? 3)
            }
            controller.view = hosting
            host.addTitlebarAccessoryViewController(controller)
            accessory = controller
        }

        /// The gap before the first button, the buttons, and the room after
        /// the last one before whatever the title-bar row draws next.
        static func accessoryWidth(buttons: Int) -> CGFloat {
            CGFloat(8 + 22 * max(1, buttons))
        }

        /// Buttons come and go — Home away from home, search while the sidebar
        /// is hidden — so the title bar beside them moves up to their new edge.
        private func resizeAccessory(buttons: Int) {
            guard buttons != buttonCount else { return }
            buttonCount = buttons
            if let host = window { reportLeadingExtent(in: host) }
        }

        /// The part of the accessory the showing buttons cover, in window
        /// coordinates; the rest of it is title bar like any other.
        private func occupiedAccessoryFrame() -> NSRect? {
            guard let view = accessory?.view, view.window != nil else { return nil }
            var frame = view.convert(view.bounds, to: nil)
            frame.size.width = min(frame.width, Self.accessoryWidth(buttons: buttonCount))
            return frame
        }

        private func installInteraction(in host: NSWindow) {
            if let titlebar = host.standardWindowButton(.closeButton)?.superview {
                let interaction = TitlebarInteractionView(frame: titlebar.bounds)
                interaction.autoresizingMask = [.width, .height]
                interaction.shouldHandle = { [weak self] point in
                    guard let window = self?.window else { return false }
                    // Content drawn in the title-bar row (the session title
                    // bar) marks what it wants clicked; everywhere else still
                    // drags the window.
                    if TitlebarPassthrough.contains(point, in: window) { return false }
                    return !(self?.occupiedAccessoryFrame()?.contains(point) ?? false) && ![NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].contains(where: {
                        guard let button = window.standardWindowButton($0), !button.isHidden else { return false }
                        return button.convert(button.bounds, to: nil).contains(point)
                    })
                }
                interaction.onDoubleClick = { [weak self] window in self?.toggleMaximize(window) }
                interaction.setAccessibilityElement(true)
                interaction.setAccessibilityRole(.group)
                interaction.setAccessibilityLabel(String(localized: "Title bar"))
                interaction.setAccessibilityIdentifier("window.titlebar")
                titlebar.addSubview(interaction, positioned: .above, relativeTo: nil)
                titlebarInteraction = interaction
            }
        }

        /// The accessory is laid out by AppKit, so its edge is only known once
        /// a layout pass has run; asked on the next turn of the run loop.
        private func reportLeadingExtent(in host: NSWindow) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // The accessory when there is one, the traffic lights otherwise.
                if let occupied = self.occupiedAccessoryFrame() {
                    if occupied.maxX > 0 { self.onLeadingExtent(occupied.maxX) }
                    return
                }
                guard let view = host.standardWindowButton(.zoomButton), view.window === host else { return }
                let frame = view.convert(view.bounds, to: nil)
                if frame.maxX > 0 { self.onLeadingExtent(frame.maxX) }
            }
        }

        func toggleMaximize(_ window: NSWindow) {
            guard let screen = window.screen else { return }
            let maximized = screen.visibleFrame
            if let restoreFrame,
               abs(window.frame.minX - maximized.minX) < 1,
               abs(window.frame.minY - maximized.minY) < 1,
               abs(window.frame.width - maximized.width) < 1,
               abs(window.frame.height - maximized.height) < 1 {
                window.setFrame(restoreFrame, display: true)
                self.restoreFrame = nil
            } else {
                restoreFrame = window.frame
                window.setFrame(maximized, display: true)
            }
        }

        func remove() {
            titlebarInteraction?.removeFromSuperview()
            titlebarInteraction = nil
            isInstalled = false
            guard let accessory, let window else { self.accessory = nil; return }
            if let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                window.removeTitlebarAccessoryViewController(at: index)
            }
            self.accessory = nil
        }
    }
}

private final class TitlebarInteractionView: NSView {
    var shouldHandle: (NSPoint) -> Bool = { _ in true }
    var onDoubleClick: ((NSWindow) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        let inWindow = superview?.convert(point, to: nil) ?? point
        // A control drawn in this row: hand the click to the content under
        // it. Returning nil is not enough — the title bar this view sits on
        // would take the click next and drag the window with it, so the
        // control would never see it.
        if let window, TitlebarPassthrough.contains(inWindow, in: window),
           let content = window.contentView {
            let inContent = content.superview?.convert(inWindow, from: nil) ?? inWindow
            return content.hitTest(inContent)
        }
        return shouldHandle(inWindow) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2,
           event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]),
           !window.styleMask.contains(.fullScreen) {
            onDoubleClick?(window)
        } else {
            window.performDrag(with: event)
        }
    }
}


/// Content drawn under the title bar that is meant to be clicked rather than
/// dragged by.
///
/// The title bar's interaction view takes every click in its strip so the
/// window can be moved and double-clicked from anywhere in it. A title bar
/// that holds controls needs the opposite for those controls only: each one
/// marks its own frame with ``View/titlebarHitTarget()``, the interaction view
/// lets clicks inside a marked frame through, and the gaps between controls
/// still move the window.
@MainActor
enum TitlebarPassthrough {
    fileprivate static let probes = NSHashTable<NSView>.weakObjects()

    /// Whether `point`, in window coordinates, falls on a marked control.
    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        probes.allObjects.contains { probe in
            probe.window === window && !probe.isHiddenOrHasHiddenAncestor
                && probe.convert(probe.bounds, to: nil).contains(point)
        }
    }
}

/// An invisible view that occupies the marked control's frame. It never takes
/// a click itself — it only tells the title bar where clicks belong.
private final class TitlebarHitProbe: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            TitlebarPassthrough.probes.add(self)
        } else {
            TitlebarPassthrough.probes.remove(self)
        }
    }
}

private struct TitlebarHitProbeView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitlebarHitProbe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    /// Marks this view as clickable where it sits under the title bar. See
    /// ``TitlebarPassthrough``. Harmless anywhere else.
    func titlebarHitTarget() -> some View {
        background(TitlebarHitProbeView())
    }
}

private struct TitlebarLeadingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// How far content drawn in the title-bar row must stay clear of the
    /// window's leading edge — the traffic lights and their controls, when no
    /// sidebar sits under them. Zero when something else already clears them.
    var titlebarLeadingInset: CGFloat {
        get { self[TitlebarLeadingInsetKey.self] }
        set { self[TitlebarLeadingInsetKey.self] = newValue }
    }
}




/// Hosts the title-bar buttons without claiming the space around them: a click
/// beside the last button falls through to whatever the title-bar row draws
/// there, or to the title bar itself.
private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    /// How much of the view, from its leading edge, the buttons cover.
    var occupiedWidth: () -> CGFloat = { .infinity }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // SwiftUI draws the buttons without views of their own, so the view
        // answers for all of them; only the part past the last one is free.
        let local = convert(point, from: superview)
        guard local.x <= occupiedWidth() else { return nil }
        return super.hitTest(point)
    }
}
