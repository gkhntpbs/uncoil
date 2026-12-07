import SwiftUI

/// Each plan's account, and where its work went: the company's work, the
/// user's own projects, or elsewhere. For a plan the company pays, the part
/// spent on personal projects is said outright.
struct EconomicsAccountUsePanel: View {
    @ObservedObject var model: EconomicsModel

    var body: some View {
        let uses = model.accountUses()
        if !uses.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeading(title: String(localized: "Accounts"), count: uses.count)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(uses) { use in
                        row(use)
                    }
                    Text("Split by what each account's work would cost on the API.")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            .panel()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("economics.accounts")
        }
    }

    private func row(_ use: EconomicsModel.AccountUse) -> some View {
        let plan = use.subscription
        let total = NSDecimalNumber(decimal: use.total).doubleValue
        let parts: [(String, Decimal, Color)] = [
            (String(localized: "Work"), use.work, Theme.highlight),
            (String(localized: "Personal"), use.personal, Theme.ok),
            (String(localized: "Other"), use.other, Theme.textDim),
        ]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                if let provider = plan.provider { ProviderMark(provider: provider, size: 12) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(plan.name)
                        .font(Theme.mono(.small, .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(model.account(plan.accountID)?.name ?? String(localized: "any account"))
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(plan.isEmployerPaid ? String(localized: "COMPANY") : String(localized: "YOURS"))
                    .font(Theme.mono(.micro, .bold))
                    .foregroundStyle(plan.isEmployerPaid ? Theme.warn : Theme.textDim)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .overlay(Capsule().strokeBorder(plan.isEmployerPaid ? Theme.warn.opacity(0.6) : Theme.border, lineWidth: 1))
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    if total > 0 {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            let value = NSDecimalNumber(decimal: part.1).doubleValue
                            if value > 0 {
                                Capsule().fill(part.2)
                                    .frame(width: max(3, (proxy.size.width - 4) * value / total))
                            }
                        }
                    } else {
                        Capsule().fill(Theme.panelActive)
                    }
                }
            }
            .frame(height: 6)
            HStack(spacing: 10) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    if part.1 > 0 {
                        HStack(spacing: 4) {
                            Circle().fill(part.2).frame(width: 6, height: 6)
                            Text("\(part.0) \(percent(part.1, of: use.total))")
                        }
                    }
                }
                if total == 0 {
                    Text("No priced work in this range")
                }
            }
            .font(Theme.mono(.micro))
            .foregroundStyle(Theme.textDim)
            if plan.isEmployerPaid && use.personal > 0 {
                Text(String(localized: "\(model.money(use.personal)) of the company's plan went to your own projects."))
                    .font(Theme.mono(.micro, .medium))
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func percent(_ part: Decimal, of total: Decimal) -> String {
        guard total > 0 else { return "0%" }
        return (NSDecimalNumber(decimal: part / total).doubleValue * 100).formatted(.number.precision(.fractionLength(0))) + "%"
    }
}
