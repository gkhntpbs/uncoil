import SwiftUI

/// Everything Economics prices with, in one column of short rows. Every
/// record here can be changed or removed. A change voids the old record and
/// writes a corrected one, so the history stays explainable.
struct EconomicsSettingsPage: View {
    @ObservedObject var model: EconomicsModel

    static func parse(_ text: String) -> Decimal? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")), value >= 0 else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !model.canEdit {
                HStack(spacing: 7) {
                    TablerIcon(name: "lock", size: 12, color: Theme.textFaint)
                    Text("Read-only in this launch: sample data is shown and nothing is saved.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            Group {
                EconomicsGeneralSection(model: model)
                SettingsSection(
                    title: String(localized: "Projects and groups"), identifier: "economics.settings.projects",
                    caption: String(localized: "Only ticked projects appear in Economics. A group's projects are counted together, and each can still be opened on its own. A group is personal or work as a whole.")
                ) {
                    EconomicsProjectChooser(model: model, showsTitle: false, scrolls: false)
                }
                EconomicsRatesSection(model: model)
                EconomicsPlansSection(model: model)
                EconomicsExpensesSection(model: model)
                EconomicsPricesSection(model: model)
                EconomicsHistorySection(model: model)
            }
            .disabled(!model.canEdit)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.settings")
    }
}

// MARK: - Building blocks

/// A titled card of rows, with an optional action beside the title.
private struct SettingsSection<Content: View>: View {
    let title: String
    let identifier: String
    var caption: String?
    var action: (title: String, run: () -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(Theme.mono(.small, .semibold))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                if let action {
                    Button(action: action.run) {
                        HStack(spacing: 4) {
                            TablerIcon(name: "plus", size: 11, color: Theme.highlight)
                            Text(action.title)
                                .font(Theme.mono(.small, .medium))
                                .foregroundStyle(Theme.highlight)
                        }
                    }
                    .buttonStyle(.pressable)
                    .accessibilityIdentifier("\(identifier).add")
                }
            }
            .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel()
            if let caption {
                Text(caption)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// A label on the left, its value or control on the right.
private struct SettingsRow<Value: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textDim)
                .frame(width: 150, alignment: .leading)
            value()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
    }
}

/// One record in a list: what it is, and buttons to change or remove it.
private struct RecordRow<Leading: View>: View {
    let title: String
    let detail: String
    let amount: String
    var badge: String?
    let identifier: String
    @ViewBuilder let leading: () -> Leading
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            leading()
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !detail.isEmpty {
                    Text(detail)
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let badge {
                Text(badge)
                    .font(Theme.mono(.micro, .medium))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .background(Theme.panelActive, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            }
            if !amount.isEmpty {
                Text(amount)
                    .font(Theme.mono(.body, .medium))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            HStack(spacing: 2) {
                if let onEdit {
                    IconButton(icon: "pencil", help: String(localized: "Edit"), identifier: "\(identifier).edit", action: onEdit)
                }
                if let onDelete {
                    IconButton(icon: "trash", help: String(localized: "Delete"), identifier: "\(identifier).delete", action: onDelete)
                }
            }
            .frame(width: 48, alignment: .trailing)
            .opacity(hovering ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

private struct IconButton: View {
    let icon: String
    let help: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TablerIcon(name: icon, size: 12, color: Theme.textDim)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(identifier)
    }
}

/// The fields of a record being added or changed, with Save and Cancel.
private struct EditorRow<Fields: View>: View {
    let canSave: Bool
    let identifier: String
    let save: () -> Void
    let cancel: () -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        HStack(spacing: 8) {
            fields()
            Spacer(minLength: 4)
            Button(String(localized: "Cancel"), action: cancel)
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Save"), action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("\(identifier).save")
        }
        .textFieldStyle(.roundedBorder)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 14)
    }
}

private func day(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .omitted)
}

private func percent(_ value: Decimal) -> String {
    NSDecimalNumber(decimal: value).doubleValue.formatted(.number.precision(.fractionLength(1))) + "%"
}

// MARK: - General

private struct EconomicsGeneralSection: View {
    @ObservedObject var model: EconomicsModel

    var body: some View {
        SettingsSection(title: String(localized: "General"), identifier: "economics.settings.general", caption: caption) {
            SettingsRow(label: String(localized: "Country")) {
                Picker("", selection: $model.countryCode) {
                    ForEach(EconomicsCountry.all) { country in
                        Text("\(country.name) · \(country.currency)").tag(country.code)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
                .accessibilityIdentifier("economics.countryPicker")
            }
            RowDivider()
            SettingsRow(label: String(localized: "Exchange rate")) {
                Text(exchangeLine)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
                    .lineLimit(1)
                if model.referenceStatus.isFetching {
                    ProgressView().controlSize(.mini)
                } else {
                    IconButton(icon: "refresh", help: String(localized: "Fetch again"), identifier: "economics.refreshRates") {
                        model.refreshReferenceData(force: true)
                    }
                }
            }
            RowDivider()
            SettingsRow(label: String(localized: "Inflation")) {
                Text(model.inflation.last.map { "\(percent($0.percent)) · \(String($0.year))" } ?? "—")
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
                Text("or")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                TextField(String(localized: "your figure"), text: $model.inflationOverride)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .accessibilityIdentifier("economics.inflationField")
                Text("% a year")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    private var exchangeLine: String {
        let base = model.currency == "USD" ? "EUR" : "USD"
        guard let rate = model.converter.convert(1, from: base, to: model.currency, on: .now) else {
            return String(localized: "Not fetched yet")
        }
        let value = NSDecimalNumber(decimal: rate).doubleValue.formatted(.number.precision(.fractionLength(2...4)))
        let day = model.converter.latestDay(model.currency == "USD" ? "USD" : model.currency).map { " · \($0)" } ?? ""
        return "1 \(base) = \(value) \(model.currency)\(day)"
    }

    private var caption: String {
        if let error = model.referenceStatus.error {
            return String(localized: "Could not fetch: \(error)")
        }
        let source = model.countryCode == "TR"
            ? String(localized: "TCMB for today and the ECB for earlier days")
            : String(localized: "the European Central Bank")
        return String(localized: "Each amount is converted at its own day's rate, from \(source). Inflation is the World Bank's yearly figure; type your own to use it instead.")
    }
}

// MARK: - Hourly rates

private struct EconomicsRatesSection: View {
    @ObservedObject var model: EconomicsModel
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var editing: UUID?
    @State private var adding = false
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var from = Date()
    @State private var fromStart = false

    var body: some View {
        SettingsSection(
            title: String(localized: "Hourly rate"), identifier: "economics.settings.rate",
            caption: caption,
            action: (String(localized: "New Rate"), { begin(nil) })
        ) {
            Toggle(isOn: $model.agentTimeIsWork) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Count agent time as your work")
                        .font(Theme.mono(.small, .medium))
                        .foregroundStyle(Theme.text)
                    Text("An agent working on a project while you are not is billed at your rate, as work done for you.")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(14)
            .accessibilityIdentifier("economics.settings.agentTimeIsWork")
            RowDivider()
            if adding { editor }
            if model.rates.isEmpty && !adding {
                Text("No rate yet. Add one to price your time.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            }
            ForEach(Array(model.rates.reversed().enumerated()), id: \.element.id) { index, rate in
                if index > 0 || adding { RowDivider() }
                if editing == rate.id {
                    editor
                } else {
                    RecordRow(
                        title: scopeName(rate.scope),
                        detail: rate.effectiveFrom == .distantPast
                            ? String(localized: "from the start")
                            : String(localized: "from \(day(rate.effectiveFrom))"),
                        amount: String(localized: "\(EconomicsFormat.money(rate.hourly.amount, currency: rate.hourly.currency))/h"),
                        identifier: "economics.rate.\(index)",
                        leading: { TablerIcon(name: rate.scope == .global ? "clock" : "folder", size: 13, color: Theme.textDim) },
                        onEdit: { begin(rate) },
                        onDelete: { model.deleteRate(rate) }
                    )
                }
            }
        }
    }

    private var editor: some View {
        EditorRow(canSave: EconomicsSettingsPage.parse(amount) != nil, identifier: "economics.rateEditor", save: save, cancel: cancel) {
            TextField(String(localized: "Amount"), text: $amount)
                .frame(width: 90)
                .accessibilityIdentifier("economics.rateField")
            EconomicsCurrencyPicker(currency: $currency)
            Toggle(String(localized: "From the start"), isOn: $fromStart)
                .toggleStyle(.checkbox)
            if !fromStart {
                DatePicker("", selection: $from, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
            }
        }
    }

    private var caption: String {
        var text = String(localized: "The latest general rate prices your time. A project's own rate, set on its page, wins for that project.")
        guard let rate = model.rates.last(where: { $0.scope == .global }), let inflation = model.effectiveInflation else { return text }
        let since = rate.effectiveFrom == .distantPast ? rate.createdAt : rate.effectiveFrom
        let factor = InflationMath.factor(annualPercent: inflation.percent, from: since, to: .now)
        if factor > 1.005 {
            let keepUp = Decimal(NSDecimalNumber(decimal: rate.hourly.amount).doubleValue * factor)
            text += " " + String(localized: "With inflation since \(day(since)), the same rate today would be \(EconomicsFormat.money(keepUp, currency: rate.hourly.currency)).")
        } else {
            text += " " + String(localized: "At \(percent(inflation.percent)) a year (\(inflation.label)), a rate loses about \(percent(inflation.percent / 12)) a month.")
        }
        return text
    }

    private func scopeName(_ scope: RateRecord.Scope) -> String {
        switch scope {
        case .global: String(localized: "General")
        case .project(let id): projectStore.projects.first { $0.id == id }?.name ?? String(localized: "Removed project")
        }
    }

    private func begin(_ rate: RateRecord?) {
        editing = rate?.id
        adding = rate == nil
        amount = rate?.hourly.amountString ?? ""
        currency = rate?.hourly.currency ?? model.currency
        fromStart = rate.map { $0.effectiveFrom == .distantPast } ?? model.rates.isEmpty
        from = rate.flatMap { $0.effectiveFrom == .distantPast ? nil : $0.effectiveFrom } ?? Date()
    }

    private func save() {
        guard let value = EconomicsSettingsPage.parse(amount) else { return }
        let start = fromStart ? Date.distantPast : Calendar.current.startOfDay(for: from)
        if let id = editing, let rate = model.rates.first(where: { $0.id == id }) {
            model.editRate(rate, amount: value, currency: currency, from: start)
        } else {
            model.addRate(amount: value, currency: currency, project: nil, from: start)
        }
        cancel()
    }

    private func cancel() {
        editing = nil
        adding = false
    }
}

// MARK: - Subscriptions

private struct EconomicsPlansSection: View {
    @ObservedObject var model: EconomicsModel
    @State private var editing: UUID?
    @State private var adding = false
    @State private var provider: AgentProvider? = .claude
    @State private var name = ""
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var start = Date()
    @State private var hasEnd = false
    @State private var end = Date()
    @State private var accountID: UUID?
    @State private var paidBy: SubscriptionRecord.Payer = .me

    var body: some View {
        SettingsSection(
            title: String(localized: "Subscriptions"), identifier: "economics.settings.subscriptions",
            caption: String(localized: "What you pay each month, tax included. Each plan is set against what its agent's work would have cost on the API, and shared among projects by use."),
            action: (String(localized: "Add Plan"), { begin(nil) })
        ) {
            if adding { editor }
            if model.subscriptions.isEmpty && !adding {
                Text("No plans yet.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            }
            ForEach(Array(model.subscriptions.enumerated()), id: \.element.id) { index, plan in
                if index > 0 || adding { RowDivider() }
                if editing == plan.id {
                    editor
                } else {
                    RecordRow(
                        title: plan.name,
                        detail: planDetail(plan) + " · " + (plan.end.map { "\(day(plan.start)) – \(day($0))" } ?? String(localized: "since \(day(plan.start))")),
                        amount: String(localized: "\(EconomicsFormat.money(plan.monthly.amount, currency: plan.monthly.currency))/mo"),
                        identifier: "economics.plan.\(index)",
                        leading: {
                            if let provider = plan.provider {
                                ProviderMark(provider: provider, size: 13)
                            } else {
                                TablerIcon(name: "credit-card", size: 13, color: Theme.textDim)
                            }
                        },
                        onEdit: { begin(plan) },
                        onDelete: { model.deleteSubscription(plan) }
                    )
                }
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            EditorRow(
                canSave: EconomicsSettingsPage.parse(amount) != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty,
                identifier: "economics.planEditor", save: save, cancel: cancel
            ) {
                Picker("", selection: $provider) {
                    Text("Claude").tag(AgentProvider?.some(.claude))
                    Text("ChatGPT / Codex").tag(AgentProvider?.some(.codex))
                    Text("Other").tag(AgentProvider?.none)
                }
                .labelsHidden()
                .frame(width: 140)
                TextField(String(localized: "Name"), text: $name)
                    .frame(minWidth: 110)
                    .accessibilityIdentifier("economics.planName")
                TextField(String(localized: "Monthly"), text: $amount)
                    .frame(width: 80)
                    .accessibilityIdentifier("economics.planAmount")
                EconomicsCurrencyPicker(currency: $currency)
            }
            HStack(spacing: 8) {
                Picker("", selection: $accountID) {
                    Text("Any account").tag(UUID?.none)
                    ForEach(model.accounts.filter { $0.provider == provider }) { account in
                        Text(account.name).tag(UUID?.some(account.id))
                    }
                }
                .labelsHidden()
                .frame(width: 170)
                .disabled(provider == nil)
                .accessibilityIdentifier("economics.planAccount")
                Picker("", selection: $paidBy) {
                    Text("I pay").tag(SubscriptionRecord.Payer.me)
                    Text("Company pays").tag(SubscriptionRecord.Payer.employer)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                .accessibilityIdentifier("economics.planPayer")
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            HStack(spacing: 8) {
                Text("since")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
                DatePicker("", selection: $start, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Toggle(String(localized: "Ended"), isOn: $hasEnd)
                    .toggleStyle(.checkbox)
                if hasEnd {
                    DatePicker("", selection: $end, in: start..., displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func begin(_ plan: SubscriptionRecord?) {
        editing = plan?.id
        adding = plan == nil
        provider = plan == nil ? .claude : plan?.provider
        name = plan?.name ?? ""
        amount = plan?.monthly.amountString ?? ""
        currency = plan?.monthly.currency ?? "USD"
        start = plan?.start ?? Calendar.current.startOfDay(for: .now)
        hasEnd = plan?.end != nil
        end = plan?.end ?? .now
        accountID = plan?.accountID
        paidBy = plan?.paidBy ?? .me
    }

    private func planDetail(_ plan: SubscriptionRecord) -> String {
        let account = model.account(plan.accountID)?.name ?? String(localized: "any account")
        return plan.isEmployerPaid ? String(localized: "\(account), company pays") : account
    }

    private func save() {
        guard let value = EconomicsSettingsPage.parse(amount) else { return }
        let record = SubscriptionRecord(
            provider: provider, name: name.trimmingCharacters(in: .whitespaces),
            monthly: Money(value, currency),
            start: Calendar.current.startOfDay(for: start),
            end: hasEnd ? end : nil,
            accountID: provider == nil ? nil : accountID,
            paidBy: paidBy
        )
        if let id = editing, let old = model.subscriptions.first(where: { $0.id == id }) {
            model.editSubscription(old, to: record)
        } else {
            model.addSubscription(record)
        }
        cancel()
    }

    private func cancel() {
        editing = nil
        adding = false
    }
}

// MARK: - Expenses

private struct EconomicsExpensesSection: View {
    @ObservedObject var model: EconomicsModel
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var editing: UUID?
    @State private var adding = false
    @State private var title = ""
    @State private var project: UUID?
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var date = Date()

    private var choices: [Project] {
        model.tracked.compactMap { id in projectStore.projects.first { $0.id == id } }
    }

    var body: some View {
        SettingsSection(
            title: String(localized: "Expenses"), identifier: "economics.settings.expenses",
            caption: String(localized: "One-off costs such as a domain, a font or a server. They count in the project's total cost on their day; a shared one counts only in the overview."),
            action: (String(localized: "Add Expense"), { begin(nil) })
        ) {
            if adding { editor }
            if model.expenses.isEmpty && !adding {
                Text("No expenses yet.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            }
            ForEach(Array(model.expenses.reversed().enumerated()), id: \.element.id) { index, expense in
                if index > 0 || adding { RowDivider() }
                if editing == expense.id {
                    editor
                } else {
                    RecordRow(
                        title: expense.title,
                        detail: "\(projectName(expense.projectID)) · \(day(expense.date))",
                        amount: EconomicsFormat.money(expense.amount.amount, currency: expense.amount.currency),
                        identifier: "economics.expense.\(index)",
                        leading: { TablerIcon(name: "receipt", size: 13, color: Theme.textDim) },
                        onEdit: { begin(expense) },
                        onDelete: { model.deleteExpense(expense) }
                    )
                }
            }
        }
    }

    private var editor: some View {
        EditorRow(
            canSave: EconomicsSettingsPage.parse(amount) != nil && !title.trimmingCharacters(in: .whitespaces).isEmpty,
            identifier: "economics.expenseEditor", save: save, cancel: cancel
        ) {
            TextField(String(localized: "What"), text: $title)
                .frame(minWidth: 100)
                .accessibilityIdentifier("economics.expenseTitle")
            Picker("", selection: $project) {
                Text("Shared").tag(UUID?.none)
                ForEach(model.groups) { Text($0.name).tag(UUID?.some($0.id)) }
                ForEach(choices) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .labelsHidden()
            .frame(width: 130)
            TextField(String(localized: "Amount"), text: $amount)
                .frame(width: 80)
                .accessibilityIdentifier("economics.expenseAmount")
            EconomicsCurrencyPicker(currency: $currency)
            DatePicker("", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
        }
    }

    private func projectName(_ id: UUID?) -> String {
        guard let id else { return String(localized: "Shared") }
        if let group = model.group(id) { return group.name }
        return projectStore.projects.first { $0.id == id }?.name ?? String(localized: "Removed project")
    }

    private func begin(_ expense: ExpenseRecord?) {
        editing = expense?.id
        adding = expense == nil
        title = expense?.title ?? ""
        project = expense == nil ? choices.first?.id : expense?.projectID
        amount = expense?.amount.amountString ?? ""
        currency = expense?.amount.currency ?? model.currency
        date = expense?.date ?? .now
    }

    private func save() {
        guard let value = EconomicsSettingsPage.parse(amount) else { return }
        let record = ExpenseRecord(
            projectID: project, title: title.trimmingCharacters(in: .whitespaces),
            category: "other", provenance: .manual,
            amount: Money(value, currency), date: date
        )
        if let id = editing, let old = model.expenses.first(where: { $0.id == id }) {
            model.editExpense(old, to: record)
        } else {
            model.addExpense(record)
        }
        cancel()
    }

    private func cancel() {
        editing = nil
        adding = false
    }
}

// MARK: - Model prices

private struct EconomicsPricesSection: View {
    @ObservedObject var model: EconomicsModel
    @State private var editing: String?
    @State private var input = ""
    @State private var output = ""
    @State private var cacheRead = ""

    var body: some View {
        let models = model.modelsSeen
        SettingsSection(
            title: String(localized: "Model prices"), identifier: "economics.settings.prices",
            caption: String(localized: "USD per million tokens, for API value. Claude's are Anthropic's own; Codex's come from third-party reports. A price you set applies to all of that model's work.")
        ) {
            if models.isEmpty {
                Text("No model has been used yet.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(14)
            }
            ForEach(Array(models.enumerated()), id: \.element.model) { index, item in
                if index > 0 { RowDivider() }
                if editing == item.model {
                    EditorRow(
                        canSave: EconomicsSettingsPage.parse(input) != nil && EconomicsSettingsPage.parse(output) != nil,
                        identifier: "economics.priceEditor", save: { save(item.model) }, cancel: { editing = nil }
                    ) {
                        Text(item.model)
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        TextField(String(localized: "input"), text: $input).frame(width: 70)
                        TextField(String(localized: "output"), text: $output).frame(width: 70)
                        TextField(String(localized: "cache read"), text: $cacheRead).frame(width: 80)
                    }
                } else {
                    let entry = ModelPricing.entry(for: item.model)
                    RecordRow(
                        title: item.model,
                        detail: entry.map(priceLine) ?? String(localized: "No price: tokens are counted, not valued"),
                        amount: "",
                        badge: badge(entry?.basis),
                        identifier: "economics.price.\(item.model)",
                        leading: { ProviderMark(provider: item.provider, size: 13) },
                        onEdit: { begin(item.model, entry?.price) },
                        onDelete: entry?.basis == .custom ? { model.setPrice(nil, for: item.model) } : nil
                    )
                }
            }
        }
    }

    private func priceLine(_ entry: ModelPricing.Entry) -> String {
        let price = entry.price
        return String(localized: "in $\(number(price.input)) · out $\(number(price.output)) · cache read $\(number(price.input * price.cacheReadMultiplier))")
    }

    private func badge(_ basis: ModelPricing.Basis?) -> String {
        switch basis {
        case .published: String(localized: "official")
        case .reported: String(localized: "reported")
        case .custom: String(localized: "yours")
        case nil: String(localized: "no price")
        }
    }

    private func number(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).doubleValue.formatted(.number.precision(.fractionLength(0...3)))
    }

    private func begin(_ id: String, _ price: ModelPrice?) {
        editing = id
        input = price.map { number($0.input) } ?? ""
        output = price.map { number($0.output) } ?? ""
        cacheRead = price.map { number($0.input * $0.cacheReadMultiplier) } ?? ""
    }

    private func save(_ id: String) {
        guard let inPrice = EconomicsSettingsPage.parse(input), let outPrice = EconomicsSettingsPage.parse(output) else { return }
        let read = EconomicsSettingsPage.parse(cacheRead) ?? inPrice / 10
        model.setPrice(ModelPrice(input: inPrice, output: outPrice, cacheReadMultiplier: inPrice > 0 ? read / inPrice : 0.1), for: id)
        editing = nil
    }
}

// MARK: - Agent history

private struct EconomicsHistorySection: View {
    @ObservedObject var model: EconomicsModel
    @ObservedObject private var importStatus = EconomicsImportStatus.shared

    var body: some View {
        SettingsSection(
            title: String(localized: "Agent history"), identifier: "economics.settings.history",
            caption: String(localized: "Claude Code's and Codex's transcripts are read for time and tokens only. Nothing that was said is kept.")
        ) {
            SettingsRow(label: String(localized: "Transcripts")) {
                Text(status)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if importStatus.progress.isRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    IconButton(icon: "refresh", help: String(localized: "Read now"), identifier: "economics.readHistory") {
                        importStatus.refresh()
                    }
                    .disabled(!importStatus.isAvailable)
                }
            }
        }
    }

    private var status: String {
        let progress = importStatus.progress
        if progress.isRunning {
            return String(localized: "Reading \(progress.filesDone) of \(progress.filesTotal)…")
        }
        var parts: [String] = []
        if let start = model.historyStart { parts.append(String(localized: "since \(day(start))")) }
        if let last = progress.lastFinished { parts.append(String(localized: "read \(last.formatted(.relative(presentation: .named)))")) }
        return parts.isEmpty ? String(localized: "Not read yet") : parts.joined(separator: " · ")
    }
}
