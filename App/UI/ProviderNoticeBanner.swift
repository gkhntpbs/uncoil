import SwiftUI

/// The sidebar's one lifecycle banner: shown only to someone who actually has
/// the legacy provider set up, dismissible, and back once if the successor is
/// installed afterwards. Which notice — if any — is `ProviderNotice`'s call.
struct ProviderNoticeBanner: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var migrating: ProviderNotice?

    var body: some View {
        if let notice = settings.providerNotices.first {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ProviderMark(provider: notice.successor ?? notice.provider, size: 11)
                    Text(notice.title)
                        .font(Theme.ui(.small, .semibold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        settings.dismissProviderNotice(notice)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .help(notice.kind == .stillWorks
                        ? String(localized: "Dismiss for good")
                        : String(localized: "Dismiss"))
                    .accessibilityIdentifier("providerNotice.dismiss")
                }
                Text(notice.message)
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if notice.offersMigration {
                    Button(String(localized: "Review migration")) { migrating = notice }
                        .buttonStyle(.link)
                        .font(Theme.ui(.small, .semibold))
                        .accessibilityIdentifier("providerNotice.review")
                }
            }
            .padding(10)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .stroke(Theme.border, lineWidth: 1)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("providerNotice.banner")
            .sheet(item: $migrating) { notice in
                if let successor = notice.successor {
                    ProviderMigrationSheet(from: notice.provider, to: successor)
                }
            }
        }
    }
}

/// The same notice, once, in a legacy session's header when its usage reads
/// "no longer served for this account".
struct ProviderSessionNotice: View {
    let record: SessionRecord
    @EnvironmentObject private var usage: UsageStore
    @State private var migrating = false
    @AppStorage private var dismissed: Bool

    private var provider: AgentProvider { record.provider }

    init(record: SessionRecord) {
        self.record = record
        _dismissed = AppStorage(wrappedValue: false, "providerNotice.session.\(record.id.uuidString)")
    }

    /// Only when the provider is not current and its own usage route says
    /// this account is no longer served.
    private var applies: Bool {
        guard !provider.descriptor.lifecycle.isCurrent else { return false }
        let key = UsageKey(provider: provider, accountID: record.accountID)
        return usage.entry(for: key).snapshot?.unavailable == .accountTierUnsupported
    }

    var body: some View {
        if let successor = provider.descriptor.lifecycle.successor, applies, !dismissed {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warn)
                Text("\(provider.descriptor.fullName) no longer serves this account. \(successor.descriptor.fullName) replaces it.")
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.textDim)
                Button(String(localized: "Review migration")) { migrating = true }
                    .buttonStyle(.link)
                    .font(Theme.ui(.small, .semibold))
                Button {
                    dismissed = true
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .accessibilityIdentifier("providerNotice.session")
            .sheet(isPresented: $migrating) {
                ProviderMigrationSheet(from: provider, to: successor)
            }
        }
    }
}
