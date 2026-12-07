import SwiftUI

// MARK: - Client

/// What the work cost, what was billed for it, what came in, and what is
/// still owed. Payments and invoices are entered here.
struct EconomicsClientPanel: View {
    @ObservedObject var model: EconomicsModel
    let ids: Set<UUID>?
    /// Where new records go; nil on the overview, which only sums.
    let scopeID: UUID?
    let summary: ActivitySummary
    let scope: EconomicsLedger.Scope

    @State private var editing: UUID?
    @State private var adding: BillingRecord.Kind?
    @State private var amount = ""
    @State private var currency = "TRY"
    @State private var date = Date()
    @State private var note = ""

    var body: some View {
        let inRange = model.billingSummary(ids, range: model.interval)
        let allTime = model.billingSummary(ids, range: nil)
        let unbilled = max(0, scope.workValue - inRange.invoiced)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                PanelHeading(title: String(localized: "Client"), count: nil)
                Spacer()
                if scopeID != nil && model.canEdit {
                    addButton(String(localized: "Invoice"), .invoice)
                    addButton(String(localized: "Payment"), .payment)
                        .padding(.trailing, 14)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                line(String(localized: "Time on it"), scope.workTime > 0 ? EconomicsFormat.duration(scope.workTime) : "—",
                     detail: String(localized: "you \(EconomicsFormat.duration(summary.human)), agents alone the rest"))
                line(String(localized: "Work value"), money(scope.workValue), detail: String(localized: "that time at your rate"))
                line(String(localized: "Spent"), money(scope.spent), detail: String(localized: "plans and expenses"))
                line(String(localized: "Billed"), money(inRange.invoiced), detail: nil)
                line(String(localized: "Received"), money(inRange.received), detail: nil, color: inRange.received > 0 ? Theme.ok : nil)
                Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 2)
                line(String(localized: "Still to come"), money(allTime.outstanding),
                     detail: String(localized: "billed, not paid, all time"), color: allTime.outstanding > 0 ? Theme.warn : nil, bold: true)
                if unbilled > 0 {
                    line(String(localized: "Not billed yet"), money(unbilled), detail: String(localized: "work value above what was billed"), bold: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            if let adding {
                editor(kind: adding)
            }
            let records = model.billingRecords(ids)
            if !records.isEmpty {
                VStack(spacing: 0) {
                    ForEach(records.prefix(12)) { record in
                        if editing == record.id {
                            editor(kind: record.kind)
                        } else {
                            row(record)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.client")
    }

    private func addButton(_ title: String, _ kind: BillingRecord.Kind) -> some View {
        Button {
            begin(nil, kind: kind)
        } label: {
            HStack(spacing: 3) {
                TablerIcon(name: "plus", size: 10, color: Theme.highlight)
                Text(title)
                    .font(Theme.mono(.small, .medium))
                    .foregroundStyle(Theme.highlight)
            }
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("economics.client.add.\(kind.rawValue)")
    }

    private func line(_ title: String, _ value: String, detail: String?, color: Color? = nil, bold: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(Theme.mono(.small, bold ? .semibold : .regular))
                .foregroundStyle(Theme.textDim)
            if let detail {
                Text(detail)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(value)
                .font(Theme.mono(bold ? .body : .small, .semibold))
                .foregroundStyle(value == "—" ? Theme.textFaint : (color ?? Theme.text))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func row(_ record: BillingRecord) -> some View {
        HStack(spacing: 8) {
            TablerIcon(name: record.kind == .payment ? "arrow-down-left" : "file-invoice", size: 12,
                       color: record.kind == .payment ? Theme.ok : Theme.textDim)
            VStack(alignment: .leading, spacing: 0) {
                Text(record.note?.isEmpty == false ? record.note! : (record.kind == .payment ? String(localized: "Payment") : String(localized: "Invoice")))
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(record.date.formatted(date: .abbreviated, time: .omitted))
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer(minLength: 6)
            Text((record.kind == .payment ? "+" : "") + EconomicsFormat.money(record.amount.amount, currency: record.amount.currency))
                .font(Theme.mono(.small, .medium))
                .foregroundStyle(record.kind == .payment ? Theme.ok : Theme.textDim)
                .monospacedDigit()
            if model.canEdit {
                Menu {
                    Button(String(localized: "Edit")) { begin(record, kind: record.kind) }
                    Button(String(localized: "Delete"), role: .destructive) { model.deleteBilling(record) }
                } label: {
                    TablerIcon(name: "dots", size: 12, color: Theme.textFaint)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 20)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func editor(kind: BillingRecord.Kind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind == .payment ? "PAYMENT RECEIVED" : "INVOICE SENT")
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
            HStack(spacing: 6) {
                TextField(String(localized: "Amount"), text: $amount)
                    .frame(width: 90)
                    .accessibilityIdentifier("economics.client.amount")
                EconomicsCurrencyPicker(currency: $currency)
                DatePicker("", selection: $date, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
            }
            TextField(String(localized: "Note, e.g. invoice number"), text: $note)
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { cancel() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save")) { save(kind) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(EconomicsSettingsPage.parse(amount) == nil)
                    .accessibilityIdentifier("economics.client.save")
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func begin(_ record: BillingRecord?, kind: BillingRecord.Kind) {
        editing = record?.id
        adding = record == nil ? kind : nil
        amount = record?.amount.amountString ?? ""
        currency = record?.amount.currency ?? model.currency
        date = record?.date ?? .now
        note = record?.note ?? ""
    }

    private func save(_ kind: BillingRecord.Kind) {
        guard let value = EconomicsSettingsPage.parse(amount) else { return }
        let trimmed = note.trimmingCharacters(in: .whitespaces)
        if let id = editing, let old = model.billing.first(where: { $0.id == id }) {
            var next = old
            next.amount = Money(value, currency)
            next.date = date
            next.note = trimmed.isEmpty ? nil : trimmed
            model.editBilling(old, to: next)
        } else if let scopeID {
            model.addBilling(BillingRecord(scopeID: scopeID, kind: kind, amount: Money(value, currency), date: date,
                                           note: trimmed.isEmpty ? nil : trimmed))
        }
        cancel()
    }

    private func cancel() {
        editing = nil
        adding = nil
    }

    private func money(_ value: Decimal) -> String { value > 0 ? model.money(value) : "—" }
}

// MARK: - Limits

/// This week's subscription limits, and the part of them these projects used.
struct EconomicsLimitsPanel: View {
    @ObservedObject var model: EconomicsModel
    let ids: Set<UUID>?
    let showsShare: Bool

    var body: some View {
        let current = model.currentLimits
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Subscription limits"), count: nil)
            VStack(alignment: .leading, spacing: 10) {
                if current.isEmpty {
                    Text("Weekly limits are recorded from now on, each time Uncoil reads your usage.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(current) { period in
                    let share = LimitMath.share(of: period, usage: model.longActivity.usage.isEmpty ? model.activity.usage : model.longActivity.usage, projects: ids)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            ProviderMark(provider: period.provider, size: 12)
                            Text("\(period.provider.displayName) · \(period.title)")
                                .font(Theme.mono(.small, .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(percent(period.usedPercent))
                                .font(Theme.mono(.small, .semibold))
                                .foregroundStyle(period.usedPercent >= 80 ? Theme.warn : Theme.text)
                                .monospacedDigit()
                        }
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.panelActive)
                                Capsule().fill(Theme.textDim.opacity(0.5))
                                    .frame(width: proxy.size.width * min(1, period.usedPercent / 100))
                                if showsShare, let share {
                                    Capsule().fill(Theme.highlight)
                                        .frame(width: proxy.size.width * min(1, share / 100))
                                }
                            }
                        }
                        .frame(height: 5)
                        HStack {
                            if showsShare {
                                Text(share.map { String(localized: "this work \(percent($0))") } ?? String(localized: "no priced work here"))
                                    .foregroundStyle(Theme.highlight)
                            }
                            Spacer()
                            Text(String(localized: "resets \(period.end.formatted(.relative(presentation: .named)))"))
                                .foregroundStyle(Theme.textFaint)
                        }
                        .font(Theme.mono(.micro))
                    }
                }
                if !current.isEmpty && showsShare {
                    Text("The share is the week's use split by each project's part of that agent's API value.")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.limits")
    }

    private func percent(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) + "%" }
}
