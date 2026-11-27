import SwiftUI
import SwiftTerm

/// Runs a provider CLI in a small embedded terminal, scoped to one account's
/// isolated config root. Credentials and answers never touch Uncoil — the
/// provider CLI stores them itself.
///
/// Two modes:
/// - **login** runs the provider's own browser-login flow (`claude /login`,
///   `codex login`).
/// - **trust folder** runs `claude` in Uncoil's usage-probe folder, so the user
///   can answer the CLI's one-time "trust this folder" question there. The CLI
///   then records the answer in its own config; Uncoil never writes it.
struct LoginTerminalSheet: View {
    enum Mode: Equatable {
        case login
        case trustFolder(URL)
        /// A downloaded install script the user approved, run where they can
        /// watch it. Built only from an `AgentInstallApproval`.
        case installScript(command: String)
    }

    let provider: AgentProvider
    let accountName: String
    let profile: AccountProfile?
    /// The isolated config directory to run under; nil is the provider's
    /// default home. Resolved from `profile` in login mode.
    let configDirectory: URL?
    let mode: Mode
    let onFinished: () -> Void
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    init(profile: AccountProfile, onFinished: @escaping () -> Void) {
        self.provider = profile.provider
        self.accountName = profile.name
        self.profile = profile
        self.configDirectory = nil
        self.mode = .login
        self.onFinished = onFinished
    }

    init(
        trustFolder folder: URL,
        provider: AgentProvider,
        accountName: String,
        configDirectory: URL?,
        onFinished: @escaping () -> Void
    ) {
        self.provider = provider
        self.accountName = accountName
        self.profile = nil
        self.configDirectory = configDirectory
        self.mode = .trustFolder(folder)
        self.onFinished = onFinished
    }

    /// Runs an approved install script. Returns nil — no sheet, nothing run —
    /// unless the approval matches the download and the file is unchanged.
    init?(
        installing downloaded: DownloadedInstallScript,
        approval: AgentInstallApproval,
        onFinished: @escaping () -> Void
    ) {
        guard let command = AgentInstallScriptRunner.command(for: downloaded, approval: approval) else {
            return nil
        }
        self.provider = downloaded.script.provider
        self.accountName = String(localized: "Install")
        self.profile = nil
        self.configDirectory = nil
        self.mode = .installScript(command: command)
        self.onFinished = onFinished
    }

    private var instruction: String {
        switch mode {
        case .login: String(localized: "The flow opens your browser; close this window when it is done.")
        case .trustFolder: UsageTrustRepair.instruction
        case .installScript: String(localized: "The installer runs here, where you can watch it. Close this window when it has finished.")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ProviderMark(provider: provider, size: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(provider.displayName) · \(accountName)")
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    Text(instruction)
                        .font(.caption)
                        .foregroundStyle(Theme.textDim)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().overlay(Theme.border)

            LoginTerminalHost(
                provider: provider,
                profile: profile,
                configDirectory: configDirectory,
                mode: mode,
                settings: settings
            )
                .frame(minHeight: 340)

            Divider().overlay(Theme.border)

            HStack {
                Spacer()
                Button("Close") {
                    onFinished()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 640, height: 460)
        .background(Theme.bg)
        .tint(Theme.highlight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("login.sheet")
    }
}

private struct LoginTerminalHost: NSViewRepresentable {
    let provider: AgentProvider
    let profile: AccountProfile?
    let configDirectory: URL?
    let mode: LoginTerminalSheet.Mode
    let settings: SettingsStore

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame: .zero)
        let palette = ThemeStore.shared.palette
        view.nativeBackgroundColor = NSColor(Color(hex: palette.terminalBg))
        view.nativeForegroundColor = NSColor(Color(hex: palette.terminalFg))

        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        env.append("LANG=en_US.UTF-8")
        let processEnv = ProcessInfo.processInfo.environment
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR"] {
            if let value = processEnv[key] {
                env.append("\(key)=\(value)")
            }
        }
        if let profile {
            if let key = profile.isolationEnvironmentKey,
               let dir = profile.configDirectory(profilesRoot: settings.profilesRootURL) {
                env.append("\(key)=\(dir.path)")
            }
        } else if let configDirectory, provider == .claude {
            env.append("CLAUDE_CONFIG_DIR=\(configDirectory.path)")
        }

        let shell = processEnv["SHELL"] ?? "/bin/zsh"
        let binary = settings.binaryPath(for: provider).map { "\"\($0)\"" }
        let command: String
        var directory = FileManager.default.homeDirectoryForCurrentUser.path
        switch mode {
        case .login:
            var login = provider.loginCommand ?? ""
            if let binary, let commandName = provider.launchCommand {
                login = login.replacingOccurrences(of: commandName, with: binary, options: .anchored)
            }
            command = login
        case .trustFolder(let folder):
            try? ClaudeUsageProbe.prepareWorkingDirectory(folder)
            // The CLI itself, with no prompt and no tools, in the folder whose
            // question it asks. Answering it is the user's keypress.
            command = "\(binary ?? provider.launchCommand ?? "claude") --allowed-tools \"\""
            directory = folder.path
        case .installScript(let approved):
            command = approved
        }
        view.startProcess(
            executable: shell,
            args: ["-l", "-i", "-c", "exec \(command)"],
            environment: env,
            execName: nil,
            currentDirectory: directory
        )
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}
}
