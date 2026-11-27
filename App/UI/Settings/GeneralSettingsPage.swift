import AppKit
import SwiftUI

/// Settings → Genel: the handful of choices that shape every session, plus the
/// two app-level behaviours (what happens on quit, how the palette opens).
struct GeneralSettingsPage: View {
    @EnvironmentObject private var settings: SettingsStore

    @State private var browsers = TerminalLinkOpener.installedBrowsers()

    private func linkBinding<Value>(_ key: WritableKeyPath<TerminalLinkPrefs, Value>) -> Binding<Value> {
        Binding(
            get: { settings.terminalLinks[keyPath: key] },
            set: { settings.terminalLinks[keyPath: key] = $0; settings.save() }
        )
    }

    var body: some View {
        SettingsPage(title: String(localized: "General")) {
            Section("Defaults") {
                Picker(selection: Binding(
                    get: { settings.defaultProvider },
                    set: { settings.defaultProvider = $0; settings.save() }
                )) {
                    ForEach(settings.offeredAgents(keeping: settings.defaultProvider)) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Default agent"),
                        detail: String(localized: "New sessions open with this provider.")
                    )
                }
                .settingsID("general.defaultProvider")

                Picker(selection: Binding(
                    get: { settings.preferredEditor },
                    set: { settings.preferredEditor = $0; settings.save() }
                )) {
                    ForEach(PreferredEditor.allCases) { editor in
                        Text(editor.isInstalled
                             ? editor.displayName
                             : "\(editor.displayName) (not installed)")
                            .tag(editor)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Editor"),
                        detail: String(localized: "“Open in editor” launches this app.")
                    )
                }
                .settingsID("general.editor")
            }

            Section("Terminal Links") {
                Toggle(isOn: linkBinding(\.controlClickOpens)) {
                    SettingsLabel(
                        title: String(localized: "Open links with ⌃-click"),
                        detail: String(localized: "⌘-click always opens a link. With this on, ⌃-click does too; elsewhere ⌃-click still shows the menu.")
                    )
                }
                .settingsID("general.links.controlClick")

                Picker(selection: linkBinding(\.fileTarget)) {
                    ForEach(TerminalFileLinkTarget.allCases) { target in
                        Text(target == .editor
                             ? "\(target.displayName) (\(settings.preferredEditor.displayName))"
                             : target.displayName)
                            .tag(target)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Open file links in"),
                        detail: String(localized: "Paths an agent prints, like App/Main.swift:42, open at that line when the editor supports it.")
                    )
                }
                .settingsID("general.links.fileTarget")

                Picker(selection: linkBinding(\.browserBundleID)) {
                    Text("System default").tag(String?.none)
                    ForEach(browsers, id: \.bundleID) { browser in
                        Text(browser.name).tag(String?.some(browser.bundleID))
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Open web links in"),
                        detail: String(localized: "The browser http and https links open in.")
                    )
                }
                .settingsID("general.links.browser")

                Toggle(isOn: linkBinding(\.advertiseHyperlinks)) {
                    SettingsLabel(
                        title: String(localized: "Ask agents for clickable links"),
                        detail: String(localized: "Sets FORCE_HYPERLINK=1 in new sessions, so CLIs such as Claude Code mark file paths as links. Applies to sessions started after the change.")
                    )
                }
                .settingsID("general.links.advertise")
            }

            Section("Sidebar") {
                Picker(selection: Binding(
                    get: { settings.sidebarSessionLimit },
                    set: { settings.setSidebarSessionLimit($0) }
                )) {
                    ForEach(SidebarSessionLimit.choices, id: \.self) { limit in
                        Text(limit > 0 ? "\(limit)" : String(localized: "All")).tag(limit)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Sessions shown per project"),
                        detail: String(
                            localized: "A longer list ends in a Load more row that shows the next ones. Groups are counted on their own. The session you have open is always shown."
                        )
                    )
                }
                .settingsID("general.sidebarSessionLimit")
            }

            Section("Language") {
                Picker(selection: Binding(
                    get: { settings.language.interface },
                    set: { settings.language.interface = $0 }
                )) {
                    ForEach(InterfaceLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Interface language"),
                        detail: String(localized: "Applies after Uncoil restarts.")
                    )
                }
                .settingsID("general.interfaceLanguage")

                Picker(selection: Binding(
                    get: { settings.language.agent },
                    set: { settings.language.agent = $0 }
                )) {
                    ForEach(AgentLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Agent language"),
                        detail: String(
                            localized: "The language Uncoil writes in when it hands a task, a repair or a grouping job to an agent. Takes effect on the next prompt."
                        )
                    )
                }
                .settingsID("general.agentLanguage")

                if settings.language.needsRelaunch() {
                    AdaptiveRow {
                        SettingsNote(String(
                            localized: "The interface language changes when Uncoil starts again."
                        ))
                    } control: {
                        Button(String(localized: "Restart Uncoil")) { AppRelaunch.now() }
                            .settingsID("general.language.relaunch")
                    }
                }
            }

            Section("Provider Limits") {
                Toggle(isOn: Binding(
                    get: { settings.usageWarningsEnabled },
                    set: { settings.setUsageWarningsEnabled($0) }
                )) {
                    SettingsLabel(
                        title: String(localized: "Warn before an account runs out"),
                        detail: String(
                            localized: "Raises a row in the Attention Center when a login is close to a provider limit. The figures in each session's header are shown either way."
                        )
                    )
                }
                .settingsID("usage.warningsEnabled")

                if settings.usageWarningsEnabled {
                    Picker(selection: Binding(
                        get: { Int(settings.usageWarningThreshold.rounded()) },
                        set: { settings.setUsageWarningThreshold(Double($0)) }
                    )) {
                        // A short list rather than a slider: the number only has
                        // to be roughly right, and a slider invites fiddling
                        // with a threshold whose exact value nobody can reason
                        // about.
                        ForEach([5, 10, 15, 20, 30], id: \.self) { percent in
                            Text("\(percent)%").tag(percent)
                        }
                    } label: {
                        SettingsLabel(
                            title: String(localized: "Warn at"),
                            detail: String(
                                localized: "How much of the tightest limit has to be left before Uncoil says something."
                            )
                        )
                    }
                    .pickerStyle(.segmented)
                    .settingsID("usage.warningThreshold")

                    SettingsNote(String(
                        localized: "An account the provider refuses outright is always reported, whatever this is set to — some limits arrive with no warning at all."
                    ))
                }
            }

            QuotaSettingsSection()

            Section("Quitting the App") {
                Picker(selection: Binding(
                    get: { settings.sessionQuitBehavior },
                    set: { settings.setSessionQuitBehavior($0) }
                )) {
                    ForEach(SessionQuitBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                } label: {
                    SettingsLabel(title: String(localized: "Sessions on quit"))
                }
                .pickerStyle(.inline)
                .settingsID("agentBehavior.quit")

                SettingsNote(settings.sessionQuitBehavior.detail)
                SettingsNote(String(localized: "Project processes have their own quit setting in each run configuration. Closing a window keeps Uncoil available in the menu bar while processes run."))
            }

            Section("Command Palette") {
                AdaptiveRow {
                    SettingsLabel(
                        title: String(localized: "Shortcut"),
                        detail: String(localized: "Must include ⌘ or ⌃ — ⇧ and ⌥ belong to the keyboard layout. Applies immediately."),
                        symbol: "command"
                    )
                } control: {
                    HStack(spacing: 8) {
                        HotkeyRecorder(
                            binding: settings.commandPaletteHotkey,
                            onCapture: { settings.setCommandPaletteHotkey($0) }
                        )
                        Button("Reset") { settings.resetCommandPaletteHotkey() }
                            .settingsID("hotkey.palette.reset")
                    }
                }
            }
        }
    }
}

/// A pill button that shows the current shortcut and, when clicked, records the
/// next key+modifier chord via a temporary local key monitor. Rejects bare keys
/// (needs ≥1 modifier) and cancels on Escape.
struct HotkeyRecorder: View {
    let binding: HotkeyBinding
    let onCapture: (HotkeyBinding) -> Void

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if recording { stop() } else { start() }
        } label: {
            Text(recording ? "Press a key…" : binding.displayString)
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 64)
        }
        .buttonStyle(.bordered)
        .tint(recording ? Theme.highlight : nil)
        .settingsID("hotkey.palette.recorder")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording without changing the binding.
            if event.keyCode == 53 {
                stop()
                return nil
            }
            let mods = HotkeyBinding.canonicalizeModifiers(event.modifierFlags.rawValue)
            // Require ⌘ or ⌃; ignore anything else so the user keeps pressing
            // until they add one. A bare key, or one held with only ⇧/⌥, is how
            // a keyboard layout types a character — see `isTextSafe`.
            let candidate = HotkeyBinding(keyCode: event.keyCode, modifiers: mods)
            guard candidate.isTextSafe else { return nil }
            onCapture(candidate)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
