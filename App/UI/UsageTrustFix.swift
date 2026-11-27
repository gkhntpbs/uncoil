import AppKit
import SwiftUI

/// One account whose Claude CLI is waiting for the folder trust answer.
struct UsageTrustTarget: Identifiable, Equatable {
    var key: UsageKey
    var account: UsageAccountContext
    var accountName: String

    var id: String { "\(key.provider.rawValue).\(key.accountID?.uuidString ?? "default")" }

    init(key: UsageKey, account: UsageAccountContext, accountName: String) {
        self.key = key
        self.account = account
        self.accountName = accountName
    }

    /// The target for an account profile — or the provider's default home.
    init(provider: AgentProvider, profile: AccountProfile?, profilesRoot: URL) {
        self.key = UsageKey(provider: provider, accountID: profile?.id)
        self.account = UsageAccountContext(
            accountID: profile?.id,
            label: profile?.displayName,
            configDirectory: profile?.configDirectory(profilesRoot: profilesRoot)
        )
        self.accountName = profile?.name ?? provider.displayName
    }
}

extension View {
    /// Presents the terminal in which the user answers the trust question, and
    /// reads usage again when it closes.
    func usageTrustTerminal(
        _ target: Binding<UsageTrustTarget?>, usage: UsageStore, settings: SettingsStore
    ) -> some View {
        sheet(item: target) { item in
            LoginTerminalSheet(
                trustFolder: usage.claudeProbeDirectory,
                provider: item.key.provider,
                accountName: item.accountName,
                configDirectory: item.account.configDirectory
            ) {
                target.wrappedValue = nil
                guard !LaunchConfig.shared.usageFixtureTrust else { return }
                Task { await usage.refresh(key: item.key, account: item.account, userInitiated: true) }
            }
            .environmentObject(settings)
        }
    }
}

/// "Fix" and "Copy command", for a list row: reads again, then opens the
/// terminal if the CLI is still asking.
struct UsageTrustFixControls: View {
    let target: UsageTrustTarget
    @EnvironmentObject private var usage: UsageStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var working = false
    @State private var terminal: UsageTrustTarget?
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    working = true
                    let step = await UsageTrustRepair.reprobe(
                        store: usage, key: target.key, account: target.account
                    )
                    working = false
                    if step == .openTerminal { terminal = target }
                }
            } label: {
                if working {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Fix")
                }
            }
            .disabled(working)
            .help(String(localized: "Read usage again; if Claude Code still asks, open it in a terminal to approve the folder once."))
            .accessibilityIdentifier("usage.trustFix.\(target.id)")

            Button(copied ? String(localized: "Copied") : String(localized: "Copy command")) {
                let command = UsageTrustRepair.command(
                    probeDirectory: usage.claudeProbeDirectory,
                    configDirectory: target.account.configDirectory
                )
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("usage.trustCopy.\(target.id)")
        }
        .usageTrustTerminal($terminal, usage: usage, settings: settings)
    }
}

/// The "Usage troubleshooting" section of General settings: each Claude
/// account's usage reading, with a Fix beside the ones waiting for approval.
struct UsageTroubleshootingSection: View {
    @EnvironmentObject private var usage: UsageStore
    @EnvironmentObject private var settings: SettingsStore

    private var targets: [UsageTrustTarget] {
        let profiles = settings.accounts(for: .claude)
        if profiles.isEmpty {
            return [UsageTrustTarget(provider: .claude, profile: nil, profilesRoot: settings.profilesRootURL)]
        }
        return profiles.map {
            UsageTrustTarget(provider: .claude, profile: $0, profilesRoot: settings.profilesRootURL)
        }
    }

    var body: some View {
        Section("Usage troubleshooting") {
            ForEach(targets) { target in
                let health = usage.probeHealth(for: target.key)
                let entry = usage.entry(for: target.key)
                LabeledContent {
                    if health.needsTrustFix {
                        UsageTrustFixControls(target: target)
                    } else {
                        Text(health.readingLabel(isRefreshing: entry.isRefreshing))
                            .foregroundStyle(health == .ok ? Theme.ok : Theme.textDim)
                    }
                } label: {
                    SettingsLabel(
                        title: "Claude · \(target.accountName)",
                        detail: health.needsTrustFix
                            ? String(localized: "Claude Code asks once whether to trust the folder Uncoil reads usage from.")
                            : nil
                    )
                }
                .settingsID("usage.troubleshooting.\(target.id)")
            }
            SettingsNote(String(localized: "Usage is read by running the Claude CLI in a folder of Uncoil's own, with every tool disabled. Fix opens it there so you can approve that folder once; Uncoil never edits Claude's settings."))
        }
    }
}
