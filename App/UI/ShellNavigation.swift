import SwiftUI

/// Which of a main window's pages is showing: home — the projects and the
/// project or session last open — or one of the pinned pages.
///
/// A pinned page replaces the window's content rather than opening a window
/// of its own. The sidebar changes with it: the project tree slides out to the
/// leading edge and the page's own sections come in from the trailing one;
/// home reverses it. One object per window, so two windows can each be on
/// their own page.
@MainActor
final class ShellNavigation: ObservableObject {
    /// nil is home.
    @Published private(set) var page: SidebarPinnedPrefs.Page?

    var isHome: Bool { page == nil }

    func open(_ page: SidebarPinnedPrefs.Page) {
        guard self.page != page else { return }
        withAnimation(Self.motion) { self.page = page }
    }

    func goHome() {
        guard page != nil else { return }
        withAnimation(Self.motion) { page = nil }
    }

    static let motion = Animation.spring(response: 0.38, dampingFraction: 0.9)

    /// The project tree leaves and returns at the leading edge…
    static var homeTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .leading).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    /// …and a page's sections at the trailing one.
    static var pageTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .trailing).combined(with: .opacity)
        )
    }
}

/// Back to the projects: a house in the title bar, beside the sidebar toggle,
/// lit while a page is open. Present on every page so the way back is always
/// in the same place.
struct ShellHomeButton: View {
    @ObservedObject var navigation: ShellNavigation

    var body: some View {
        // Shown only away from home, so it is always "back".
        RailButton(
            iconName: "home",
            help: String(localized: "Back to Projects"),
            isOn: true
        ) {
            navigation.goHome()
        }
        .accessibilityIdentifier("shell.homeButton")
    }
}
