import AppKit
import SwiftUI

/// Starts a never-ending animation only once the window is on screen.
///
/// A `repeatForever` animation — or a `TimelineView(.animation)` — that begins
/// during the app's very first render stops the window from ever being
/// presented: Uncoil launches, draws nothing, and spins. It is reproducible with
/// a session already waiting when the app starts (`-attention-fixture`), and it
/// goes away entirely with `-disable-animations`, which is what pinned the cause
/// down. Waiting a beat before the motion starts costs nothing anyone can see
/// and keeps the window's first presentation clear of it.
@MainActor
enum DeferredMotion {
    /// How often to look for a window, and for how long before giving up and
    /// animating anyway.
    static let pollInterval: Duration = .milliseconds(100)
    static let timeout: Duration = .seconds(5)

    static func start(_ begin: @escaping @MainActor () -> Void) {
        guard !LaunchConfig.shared.disableAnimations else { return }
        Task { @MainActor in
            await waitForVisibleWindow()
            begin()
        }
    }

    /// Waits for a real window to exist on screen. A fixed delay was not enough:
    /// the first presentation can take longer than any number worth guessing,
    /// and if the animation wins that race the window never arrives at all.
    private static func waitForVisibleWindow() async {
        var waited: Duration = .zero
        while waited < timeout {
            if NSApp.windows.contains(where: { $0.isVisible && $0.frame.height > 200 }) {
                return
            }
            try? await Task.sleep(for: pollInterval)
            waited += pollInterval
        }
    }
}

/// Reports a session as on screen to the attention ledger while this view is
/// shown — and, for a pop-out, only while its window is key.
///
/// Each surface (the main window's detail, a split pane, a pop-out window)
/// registers under its own key, so closing one does not make a session that is
/// still shown elsewhere look unseen.
private struct AttentionViewingModifier: ViewModifier {
    let sessionID: UUID
    let kind: String
    let requiresKeyWindow: Bool
    @EnvironmentObject private var sessionStore: SessionStore
    @Environment(\.controlActiveState) private var activeState
    @State private var surface = UUID()

    private var key: String { "\(kind).\(surface.uuidString)" }

    private var isShowing: Bool {
        !requiresKeyWindow || activeState == .key
    }

    private func sync() {
        if isShowing {
            sessionStore.beginViewing(sessionID, surface: key)
        } else {
            sessionStore.endViewing(surface: key)
        }
    }

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onChange(of: sessionID) { _, _ in sync() }
            .onChange(of: activeState) { _, _ in sync() }
            .onDisappear { sessionStore.endViewing(surface: key) }
    }
}

extension View {
    /// See `AttentionViewingModifier`.
    func attentionViewing(_ sessionID: UUID, surface kind: String, requiresKeyWindow: Bool = false) -> some View {
        modifier(AttentionViewingModifier(sessionID: sessionID, kind: kind, requiresKeyWindow: requiresKeyWindow))
    }
}
