import SwiftUI

private struct InfoHelp: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var showing = false
    @State private var popupHovered = false
    @State private var id = UUID()
    @State private var pressMonitor: Any?
    @ObservedObject private var popups = TransientPopups.shared

    /// Short help is laid out at its natural height — no scroll view, so no
    /// scroll bar from a measurement a pixel short. Only text that would not
    /// fit scrolls.
    private var needsScroll: Bool { helpHeight >= Self.maxHeight }
    private static let maxHeight: CGFloat = 320

    private var helpHeight: CGFloat {
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: 336, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: Theme.TypeScale.small.rawValue)]
        )
        return min(Self.maxHeight, max(40, ceil(bounds.height) + 28))
    }

    func body(content: Content) -> some View {
        content
            .accessibilityHint(text)
            .onHover { hovering = $0 }
            .task(id: hovering) {
                guard hovering else {
                    try? await Task.sleep(for: .milliseconds(200))
                    if !Task.isCancelled, !popupHovered { showing = false }
                    return
                }
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled, hovering, NSEvent.pressedMouseButtons == 0,
                   popups.claimHelp(id) {
                    showing = true
                }
            }
            // An AppKit popover that never takes a click: SwiftUI's own closes
            // on an outside click by spending it, so the button this bubble
            // explains ignored the press that dismissed it.
            .background(
                HelpPopoverAnchor(
                    isPresented: showing,
                    content: AnyView(bubble),
                    onHover: { inside in
                        popupHovered = inside
                        if !inside, !hovering { showing = false }
                    }
                )
            )
            .onChange(of: text) { _, _ in showing = false }
            // Another bubble claimed the slot, or a menu/sheet/palette opened.
            .onChange(of: popups.activeHelp) { _, active in
                if active != id, showing { showing = false }
            }
            .onChange(of: showing) { _, now in
                if now { watchPresses() } else { popups.releaseHelp(id); stopWatchingPresses() }
            }
            .dismissWithTransientPopups($showing)
            .onDisappear { showing = false; popups.releaseHelp(id); stopWatchingPresses() }
    }

    /// A help bubble is a popover, and a popover that closes on an outside
    /// click spends that click on closing: the button the bubble was
    /// explaining — the very thing under the pointer — never heard it. So the
    /// bubble gets out of the way first, and the click goes on to the button.
    private func watchPresses() {
        guard pressMonitor == nil else { return }
        pressMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            // A press inside the bubble itself (scrolling long help) keeps it.
            if let window = event.window, window.className.contains("Popover") { return event }
            // Closed now, not on SwiftUI's next pass: the press that follows
            // belongs to whatever is under the pointer.
            showing = false
            return event
        }
    }

    private func stopWatchingPresses() {
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        pressMonitor = nil
    }

    private var bubble: some View {
        Group {
            if needsScroll {
                ScrollView { helpText }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: 360, height: Self.maxHeight)
                    .sweepScrollers()
            } else {
                helpText.frame(width: 360)
            }
        }
        .environment(\.lineLimit, nil)
    }

    private var helpText: some View {
        Text(text)
            .font(Theme.ui(.small))
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
    }
}

extension View {
    func infoHelp(_ text: String) -> some View {
        modifier(InfoHelp(text: text))
    }
}

/// Shows the help bubble below the view it is attached to, as a popover that
/// AppKit never closes on its own — it is opened and closed from `InfoHelp`,
/// and clicks around it go where they were aimed.
private struct HelpPopoverAnchor: NSViewRepresentable {
    let isPresented: Bool
    let content: AnyView
    let onHover: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ anchor: NSView, context: Context) {
        let popover = context.coordinator.popover
        let root = AnyView(content.onHover(perform: onHover))
        if let hosting = popover.contentViewController as? NSHostingController<AnyView> {
            hosting.rootView = root
        } else {
            popover.contentViewController = NSHostingController(rootView: root)
        }
        if isPresented, !popover.isShown, anchor.window != nil {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if !isPresented, popover.isShown {
            popover.performClose(nil)
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: Coordinator) {
        coordinator.popover.close()
    }

    final class Coordinator {
        let popover: NSPopover = {
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = true
            return popover
        }()
    }
}
