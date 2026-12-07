import SwiftUI

extension Notification.Name {
    static let runtimeCompatibilityError = Notification.Name(
        "com.gokhantopbas.uncoil.runtimeCompatibilityError"
    )
}
import AppKit

@main
struct UncoilApp: App {
    @NSApplicationDelegateAdaptor(UncoilApplicationDelegate.self) private var appDelegate
    @StateObject private var projectStore = ProjectStore()
    @StateObject private var sessionStore = SessionStore()
    @StateObject private var settings = SettingsStore()
    @StateObject private var theme = ThemeStore.shared
    /// Provider usage limits. One store for the app: the figures belong to
    /// accounts, not to windows, and a second copy would refresh the same
    /// account twice and disagree with itself about how fresh it was.
    @StateObject private var usage = UsageStore()
    @ObservedObject private var runs = RunRegistry.shared
    @ObservedObject private var lifecycle = ApplicationLifecycle.shared
    @ObservedObject private var attention = AttentionStore.shared
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage(UncoilAutoAgentsPanel.visibilityKey) private var agentsPanelVisible = true

    init() {
        LaunchConfig.shared.prepareEnvironment()
        TablerIcons.register()
        // Connect (or spawn) the runtime daemon early so reattach info is
        // ready before the first session view appears.
        // UI tests stay deterministic with in-process PTYs unless the run
        // opts in with -runtime (used for manual persistence verification).
        if !LaunchConfig.shared.isUITesting
            || ProcessInfo.processInfo.arguments.contains("-runtime") {
            RuntimeClient.shared.start()
        }
        // An installed hook that still points at an old build makes every
        // Claude tool call log a failure, so re-point it at this bundle.
        if !LaunchConfig.shared.isUITesting {
            do {
                if try HookInstaller.completeOlderInstall() {
                    NSLog("Uncoil added its sub-agent hooks to an existing install")
                }
                let repaired = try HookInstaller.repairStalePaths()
                if repaired > 0 {
                    NSLog("Uncoil repaired \(repaired) stale hook command(s)")
                }
            } catch {
                NSLog("Uncoil could not repair hook commands: \(error)")
            }
        }
        // Window state restoration can come back as "zero windows" once a
        // value-presented WindowGroup exists; sessions are persisted by our
        // own stores, so native window restoration is disabled entirely.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // Fully opt out of AppKit state restoration: with another instance
        // alive (Xcode runs, tests) the shared saved state restores zero
        // windows. Uncoil's own stores restore everything that matters.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        // Stale saved state (written before this default existed) can still
        // restore "zero windows" — clear it; our stores restore real state.
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first,
           let bundleID = Bundle.main.bundleIdentifier {
            let savedState = library
                .appendingPathComponent("Saved Application State", isDirectory: true)
                .appendingPathComponent("\(bundleID).savedState", isDirectory: true)
            try? FileManager.default.removeItem(at: savedState)
        }
    }

    var body: some Scene {
        WindowGroup(id: AppWindow.main.rawValue) {
            ThemedWindow {
                MainWindow()
                    .environmentObject(projectStore)
                    .environmentObject(sessionStore)
                    .environmentObject(settings)
                    .environmentObject(usage)
            }
                .frame(minWidth: 940, minHeight: 600)
        }
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .commands {
            MainWindowCommands()
            ProjectCommands()
            SessionCommands()
            CommandGroup(after: .toolbar) {
                Button(sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    sidebarVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: .command)
                Button(agentsPanelVisible ? "Hide Agents Panel" : "Show Agents Panel") {
                    agentsPanelVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: [.command, .option])
            }
        }

        // Terminal-only popout: a session dragged/sent out of the main
        // window lives here; the PTY is shared via TerminalRegistry.
        WindowGroup("Session", id: AppWindow.session.rawValue, for: UUID.self) { $sessionID in
            if let sessionID {
                ThemedWindow {
                    SessionPopoutWindow(sessionID: sessionID)
                        .environmentObject(projectStore)
                        .environmentObject(sessionStore)
                        .environmentObject(settings)
                        .environmentObject(usage)
                }
                }
        }
        .windowStyle(.hiddenTitleBar)

        Window("Uncoil Settings", id: AppWindow.settings.rawValue) {
            // Not wrapped in ThemedWindow on purpose: Settings owns the colour
            // pickers, and rebuilding it on every value change would tear the
            // picker down mid-drag. It observes the store directly instead.
            SettingsView()
                .environmentObject(settings)
                .environmentObject(usage)
                .environmentObject(projectStore)
                .environmentObject(sessionStore)
                .environmentObject(theme)
                // Settings sits outside ThemedWindow on purpose, so it needs the
                // scroller sweep of its own.
                .sweepScrollers()
                .preferredColorScheme(theme.palette.isLight ? .light : .dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Window("Uncoil Extensions", id: AppWindow.extensions.rawValue) {
            ThemedWindow {
                ExtensionsWindow()
                    .environmentObject(projectStore)
                    .environmentObject(sessionStore)
                    .environmentObject(settings)
                    .environmentObject(usage)
            }
        }
        .defaultSize(width: 920, height: 640)
        .windowStyle(.hiddenTitleBar)
        .commands {
            ExtensionsMenuCommands()
        }


        // Menu-bar monitor: counts at a glance plus quick launch/interrupt,
        // so agents can be watched while Uncoil's window is hidden.
        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarMonitorMenu(summary: menuBarSummary)
                .environmentObject(projectStore)
                .environmentObject(sessionStore)
                .environmentObject(settings)
                .environmentObject(usage)
        } label: {
            MenuBarMonitorLabel(summary: menuBarSummary, prefs: menuBarLabelPrefs)
        }
    }

    /// `MenuBarExtra` wants a binding, but visibility here is *derived* — the
    /// user's switch plus "hide while idle" plus what is happening right now.
    ///
    /// So the setter is deliberately empty. `MenuBarExtra` writes back to this
    /// binding while it reconciles, and against a computed getter that turned
    /// into a publish-inside-a-view-update loop; worse, the first time "hide
    /// while idle" hid the item, that write-back latched `enabled` to false and
    /// the monitor never came back. The switch lives in Settings, which is the
    /// only thing that should be able to move it.
    private var menuBarInserted: Binding<Bool> {
        Binding(
            get: { lifecycle.isInBackground || !runs.activeRuns.isEmpty || settings.menuBar.isVisible(for: menuBarSummary) },
            set: { _ in }
        )
    }

    private var menuBarSummary: MenuBarSummary {
        var summary = MenuBarMonitorEngine.summary(
            statuses: sessionStore.statuses,
            attention: attention.items
        ).filtered(by: settings.notifications)
        summary.backgroundRuns = runs.activeRuns.count
        return summary
    }

    /// The menu bar's own prefs, made single-colour when Attention › Where it
    /// shows keeps the menu-bar icon neutral.
    private var menuBarLabelPrefs: MenuBarPrefs {
        var prefs = settings.menuBar
        if !AttentionResolver.menuBarUsesColor(settings.attention) { prefs.monochrome = true }
        return prefs
    }

    // The Dock icon is `App/AppIcon.icon` and nothing else.
    //
    // Uncoil used to overwrite `applicationIconImage` whenever its own theme
    // flipped, which meant the icon in the Dock depended on the app's palette
    // while it ran and reverted to the bundled one the moment it quit — two
    // different icons for the same app. The Icon Composer icon already answers
    // macOS's light, dark and tinted appearances on its own, so the honest fix
    // is to let it, and never assign the icon at runtime.

}

struct MainWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Settings is a Window rather than SwiftUI's Settings scene — it owns
        // the colour pickers and must not be rebuilt on every value change —
        // and a plain Window gets no menu item of its own. So the app menu had
        // no Settings at all, and ⌘, did nothing: the one shortcut every Mac
        // user tries first.
        // "Check for Updates…" belongs directly under About, where every Mac
        // app that updates itself outside the App Store puts it.
        CommandGroup(after: .appInfo) {
            if UpdaterService.shared.isAvailable {
                Button("Check for Updates…") {
                    UpdaterService.shared.checkForUpdates()
                }
                .disabled(!UpdaterService.shared.canCheckForUpdates)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                openWindow(.settings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Uncoil Window") {
                openWindow(.main)
            }
            .keyboardShortcut("n", modifiers: .command)
        }
    }
}
