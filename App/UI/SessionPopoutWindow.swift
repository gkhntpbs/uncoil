import AppKit
import SwiftUI

/// A session's terminal in its own window — just the PTY, minimal chrome.
/// The terminal instance is shared with the main window via TerminalRegistry,
/// so both views drive the same process.
struct SessionPopoutWindow: View {
    let sessionID: UUID
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var titles = SessionTitlePresentation.shared
    @ObservedObject private var windows = WindowRegistry.shared
    @State private var windowID: UUID?
    @State private var titlebarLeadingExtent: CGFloat = 70
    @Environment(\.dismiss) private var dismiss

    private var record: SessionRecord? {
        projectStore.sessions.first { $0.id == sessionID }
    }

    private var project: Project? {
        record.flatMap { rec in projectStore.projects.first { $0.id == rec.projectID } }
    }

    var body: some View {
        Group {
            if let record, let project {
                VStack(spacing: 0) {
                    // The same title bar as in the main window. Its leading
                    // button returns the session there, by closing this one.
                    SessionHeaderBar(
                        record: record,
                        project: project,
                        leadingIcon: "rectangle.portrait.and.arrow.right",
                        leadingHelp: String(localized: "Return to the main window"),
                        onLeading: { dismiss() },
                        onRestart: {
                            SessionActions(projects: projectStore, sessions: sessionStore).restart(record.id)
                        }
                    )
                    .environment(\.titlebarLeadingInset, titlebarLeadingExtent + Theme.Space.tight)
                    .task(id: "\(record.title)|\(record.providerSessionID ?? "")|\(record.accountID?.uuidString ?? "")") {
                        await titles.resolve(record, project: project, settings: settings)
                    }

                    if let holder = otherHolder {
                        SessionElsewhereView(
                            sessionTitle: record.displayTitle,
                            windowTitle: windows.title(of: holder, projectStore: projectStore),
                            reveal: { windows.reveal(holder) },
                            moveHere: {
                                guard let windowID else { return }
                                windows.take(sessionID, by: windowID)
                            }
                        )
                    } else {
                        SessionSurfaceView(
                            record: record,
                            project: project,
                            account: settings.account(id: record.accountID)
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        // A pop-out counts as viewing while it is the key
                        // window, the way the main window's selection does.
                        .attentionViewing(record.id, surface: "popout", requiresKeyWindow: true)
                    }
                }
            } else {
                Text("Session not found")
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.textFaint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .ignoresSafeArea(edges: .top)
        .onAppear {
            guard windowID == nil else { return }
            windowID = windows.registerPopout(sessionID: sessionID)
        }
        .onDisappear {
            if let windowID { windows.unregisterPopout(windowID) }
        }
        .background(PopoutWindowBinder(windowID: windowID))
        // Drag, zoom and click-through for the title bar drawn in its row.
        .background(
            TitlebarControls(
                onOpenPalette: {},
                showsAccessory: false,
                onLeadingExtent: { titlebarLeadingExtent = $0 }
            )
            .frame(width: 0, height: 0)
        )
    }

    /// The window holding this session, when it is not this one.
    private var otherHolder: UUID? {
        guard let windowID,
              case .heldElsewhere(let other) =
                windows.ownership.outcome(claiming: sessionID, by: windowID)
        else { return nil }
        return other
    }
}

/// Gives the registry the popout's `NSWindow`, so "Show That Window" can raise
/// it the same way it raises a main window.
private struct PopoutWindowBinder: NSViewRepresentable {
    var windowID: UUID?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ probe: NSView, context: Context) {
        guard let windowID else { return }
        DispatchQueue.main.async {
            guard let window = probe.window else { return }
            WindowRegistry.shared.bind(window, to: windowID)
        }
    }
}
