import SwiftUI

/// Asks before a vendor's remote install script runs — every time.
///
/// Three steps, each one a click the user makes: read what would run and
/// where it comes from; download it and see its size and SHA-256; run that
/// file in a visible terminal. Nothing is downloaded on open, and nothing runs
/// without the last click.
struct AgentInstallScriptSheet: View {
    let script: AgentInstallScript
    let onFinished: () -> Void

    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var downloaded: DownloadedInstallScript?
    @State private var downloading = false
    @State private var failure: String?
    @State private var running: RunningInstall?

    private struct RunningInstall: Identifiable {
        let id = UUID()
        let downloaded: DownloadedInstallScript
        let approval: AgentInstallApproval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderMark(provider: script.provider, size: 18)
                Text("Install \(script.provider.descriptor.fullName)")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
            }

            Text("This runs a script from the internet on your Mac, as you. Uncoil downloads it first so you can see exactly what will run, and only runs it when you click Run.")
                .font(Theme.ui(.body))
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            labelled(String(localized: "The vendor's install command")) {
                Text(verbatim: script.documentedCommand)
                    .font(Theme.mono(11))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("installScript.command")
            }
            labelled(String(localized: "Origin")) {
                Text(verbatim: script.origin)
                    .font(Theme.mono(11))
                    .textSelection(.enabled)
            }

            if let downloaded {
                labelled(String(localized: "Downloaded to")) {
                    Text(verbatim: downloaded.fileURL.path)
                        .font(Theme.mono(10))
                        .textSelection(.enabled)
                }
                labelled(String(localized: "Size")) {
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(downloaded.size), countStyle: .file))
                        .font(Theme.mono(11))
                }
                labelled("SHA-256") {
                    Text(verbatim: downloaded.sha256)
                        .font(Theme.mono(10))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("installScript.sha256")
                }
                HStack(spacing: 10) {
                    Button(String(localized: "Open Script")) {
                        NSWorkspace.shared.activateFileViewerSelecting([downloaded.fileURL])
                    }
                    Spacer()
                }
                labelled(String(localized: "What will run")) {
                    Text(verbatim: "/bin/bash \(downloaded.fileURL.path)")
                        .font(Theme.mono(10))
                        .textSelection(.enabled)
                }
            }

            if let failure {
                SettingsStatusLine(level: .error, text: failure)
            }

            HStack {
                Button(String(localized: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if let downloaded {
                    Button(String(localized: "Run in Terminal")) {
                        running = RunningInstall(
                            downloaded: downloaded,
                            approval: AgentInstallScriptRunner.approve(downloaded)
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("installScript.run")
                } else {
                    Button(downloading ? String(localized: "Downloading…") : String(localized: "Download and Review")) {
                        download()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(downloading)
                    .accessibilityIdentifier("installScript.download")
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(Theme.bg)
        .tint(Theme.highlight)
        .accessibilityIdentifier("installScript.sheet")
        .sheet(item: $running) { run in
            if let sheet = LoginTerminalSheet(
                installing: run.downloaded,
                approval: run.approval,
                onFinished: {
                    onFinished()
                    dismiss()
                }
            ) {
                sheet.environmentObject(settings)
            } else {
                Text("The downloaded script changed after it was shown, so it was not run.")
                    .padding(30)
            }
        }
    }

    @ViewBuilder
    private func labelled(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.ui(.small, .semibold))
                .foregroundStyle(Theme.textFaint)
            content()
                .foregroundStyle(Theme.text)
        }
    }

    private func download() {
        downloading = true
        failure = nil
        Task {
            do {
                downloaded = try await AgentInstallScriptRunner.download(
                    script, into: AgentInstallScriptRunner.downloadDirectory()
                )
            } catch {
                failure = String(localized: "The script could not be downloaded: \(String(describing: error))")
            }
            downloading = false
        }
    }
}
