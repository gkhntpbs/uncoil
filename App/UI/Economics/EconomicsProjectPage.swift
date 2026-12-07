import SwiftUI

/// One project's economics, or a group's — every personal project together,
/// or every work one: its time, what it cost, day by day, by model, and for a
/// project the rate its time is priced at.
struct EconomicsProjectPage: View {
    @ObservedObject var model: EconomicsModel
    let selection: EconomicsModel.Selection
    @EnvironmentObject private var projectStore: ProjectStore

    private static let listInset: CGFloat = 6
    private static let rowRadius = Theme.Radius.concentric(Theme.Radius.panel, inset: listInset)
    /// Days listed before the rest are summed into one line.
    private static let dayLimit = 62

    private var projectID: UUID? {
        if case .project(let id) = selection { return id }
        return nil
    }
    private var project: Project? { projectID.flatMap { id in projectStore.projects.first { $0.id == id } } }
    private var existing: Set<UUID> { Set(projectStore.projects.map(\.id)).union([ProjectPathResolver.outside]) }
    private var ids: Set<UUID> { model.scopeIDs(selection, existing: existing) ?? [] }

    var body: some View {
        let ids = self.ids
        let summary = model.summary(ids)
        let scope = model.scope(ids)
        VStack(alignment: .leading, spacing: 14) {
            header
            EconomicsSummaryPanel(model: model, summary: summary, scope: scope, projectID: projectID)
            HStack(alignment: .top, spacing: 14) {
                EconomicsCalendarPanel(model: model, ids: ids)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 14) {
                    EconomicsClientPanel(model: model, ids: ids, scopeID: billingScope, summary: summary, scope: scope)
                    EconomicsLimitsPanel(model: model, ids: ids, showsShare: true)
                    if let projectID, projectID != ProjectPathResolver.outside {
                        EconomicsProjectRateCard(model: model, projectID: projectID)
                    }
                    if case .group(let personal) = selection {
                        membersPanel(entries: model.entries(personal: personal, among: existing))
                    }
                    if case .folder(let id) = selection {
                        membersPanel(entries: folderEntries(id))
                    }
                    if case .collection(let id) = selection {
                        membersPanel(entries: (model.group(id)?.members ?? []).filter(existing.contains).map(EconomicsModel.Entry.project))
                    }
                    let expenses = model.expenses.filter { $0.projectID.map(ids.contains) == true && model.interval.contains($0.date) }
                    if !expenses.isEmpty {
                        EconomicsExpensesPanel(model: model, expenses: expenses)
                    }
                    let models = model.modelLines(ids)
                    if !models.isEmpty {
                        EconomicsModelsPanel(model: model, models: models)
                    }
                }
                .frame(width: 320)
            }
            EconomicsFootnote(model: model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.projectPage")
    }

    /// Personal or work, and how to switch it: a project's own, or its
    /// group's; a group's for a group.
    private var kindTarget: (personal: Bool, set: (Bool) -> Void)? {
        switch selection {
        case .project(let id) where id != ProjectPathResolver.outside:
            return (model.isPersonal(id), { model.setPersonal(id, $0) })
        case .collection(let id):
            guard let group = model.group(id) else { return nil }
            return (group.personal, { model.setGroupPersonal(id, $0) })
        default:
            return nil
        }
    }

    /// Where invoices and payments entered on this page belong.
    private var billingScope: UUID? {
        switch selection {
        case .project(let id): id == ProjectPathResolver.outside ? nil : id
        case .collection(let id), .folder(let id): id
        default: nil
        }
    }

    private var title: String {
        switch selection {
        case .group(let personal): personal ? String(localized: "Personal") : String(localized: "Work")
        case .collection(let id): model.group(id)?.name ?? String(localized: "Removed group")
        case .folder(let id): model.folder(id)?.name ?? String(localized: "Removed folder")
        default: project?.name ?? String(localized: "Other folders")
        }
    }

    private var subtitle: String {
        switch selection {
        case .group(let personal):
            String(localized: "Every \(personal ? String(localized: "personal") : String(localized: "work")) project, counted together")
        case .collection(let id):
            String(localized: "\(model.group(id)?.members.count ?? 0) projects, their shared work counted once")
        case .folder:
            String(localized: "A sidebar folder: \(ids.count) followed projects, their shared work counted once")
        default:
            project?.rootPath ?? String(localized: "Work in folders that are not one of your projects")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let project {
                ProjectIcon(project: project)
            } else if case .group(let personal) = selection {
                TablerIcon(name: personal ? "user" : "briefcase", size: 14, color: Theme.textDim)
            } else if case .collection = selection {
                TablerIcon(name: "stack-2", size: 14, color: Theme.textDim)
            } else if case .folder(let id) = selection, let folder = model.folder(id) {
                EconomicsEntryIcon(entry: .folder(folder, children: []), project: nil)
            } else {
                TablerIcon(name: "folders", size: 14, color: Theme.textDim)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.mono(.title, .semibold))
                    .foregroundStyle(Theme.text)
                Text(subtitle)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let kindTarget {
                let isPersonal = kindTarget.personal
                Button {
                    kindTarget.set(!isPersonal)
                } label: {
                    HStack(spacing: 5) {
                        TablerIcon(name: isPersonal ? "user" : "briefcase", size: 11, color: Theme.textDim)
                        Text(isPersonal ? "Personal" : "Work")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textDim)
                        TablerIcon(name: "arrows-exchange", size: 10, color: Theme.textFaint)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip))
                }
                .buttonStyle(.pressable)
                .help(isPersonal ? String(localized: "Move to Work") : String(localized: "Move to Personal"))
                .accessibilityIdentifier("economics.projectKind")
                .accessibilityIdentifier("economics.projectKind")
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Members

    /// What sits directly in a folder, as the tree has it.
    private func folderEntries(_ id: UUID) -> [EconomicsModel.Entry] {
        func find(_ entries: [EconomicsModel.Entry]) -> [EconomicsModel.Entry]? {
            for entry in entries {
                if case .folder(let folder, let inside) = entry {
                    if folder.id == id { return inside }
                    if let found = find(inside) { return found }
                }
            }
            return nil
        }
        return [true, false].flatMap { find(model.entries(personal: $0, among: existing)) ?? [] }
    }

    private func membersPanel(entries: [EconomicsModel.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Inside"), count: entries.count)
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    switch entry {
                    case .group(let group, _):
                        EconomicsMemberRow(
                            model: model, title: group.name, target: .collection(group.id),
                            scope: model.scope(model.scopeIDs(.collection(group.id), existing: existing)),
                            radius: Self.rowRadius
                        ) { TablerIcon(name: "stack-2", size: 13, color: Theme.textDim) }
                    case .folder(let folder, _):
                        EconomicsMemberRow(
                            model: model, title: folder.name, target: .folder(folder.id),
                            scope: model.scope(model.scopeIDs(.folder(folder.id), existing: existing)),
                            radius: Self.rowRadius
                        ) { EconomicsEntryIcon(entry: entry, project: nil) }
                    case .project(let id):
                        if let project = projectStore.projects.first(where: { $0.id == id }) {
                            EconomicsMemberRow(
                                model: model, title: project.name, target: .project(id),
                                scope: model.scope(id), radius: Self.rowRadius
                            ) { ProjectIcon(project: project) }
                        }
                    }
                }
                if entries.isEmpty {
                    Text("Nothing here yet.")
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                        .padding(8)
                }
            }
            .padding(Self.listInset)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.members")
    }

    // MARK: - Day by day

    private func days(_ ids: Set<UUID>) -> [EconomicsLedger.Day] {
        EconomicsLedger.days(
            model.activity, range: model.interval, projects: ids,
            currency: model.currency, converter: model.converter
        )
        .filter { $0.human > 0 || $0.agents > 0 || $0.apiValue > 0 }
        .reversed()
    }

    private func daysPanel(_ ids: Set<UUID>) -> some View {
        let all = days(ids)
        let shown = Array(all.prefix(Self.dayLimit))
        let longest = shown.map { max($0.human, $0.agents) }.max() ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Day by day"), count: all.count)
            HStack(spacing: 12) {
                EconomicsLegendItem(color: Theme.text.opacity(0.75), title: String(localized: "You"))
                EconomicsLegendItem(color: Theme.highlight, title: String(localized: "Agents"))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            if shown.isEmpty {
                Text("Nothing in this range.")
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(shown) { day in
                        EconomicsDayRow(model: model, day: day, longest: longest, radius: Self.rowRadius)
                    }
                    if all.count > shown.count {
                        Text("\(all.count - shown.count) earlier days")
                            .font(Theme.mono(.micro))
                            .foregroundStyle(Theme.textFaint)
                            .padding(8)
                    }
                }
                .padding(Self.listInset)
            }
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.days")
    }
}

/// A project or group inside a group: its cost, and a click away.
private struct EconomicsMemberRow<Icon: View>: View {
    @ObservedObject var model: EconomicsModel
    let title: String
    let target: EconomicsModel.Selection
    let scope: EconomicsLedger.Scope
    let radius: CGFloat
    @ViewBuilder let icon: () -> Icon
    @State private var hovering = false

    var body: some View {
        Button {
            model.selection = target
        } label: {
            HStack(spacing: 8) {
                icon()
                    .frame(width: 16)
                Text(title)
                    .font(Theme.mono(.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(scope.workValue > 0 ? model.money(scope.workValue) : (scope.apiValue > 0 ? model.money(scope.apiValue) : "—"))
                    .font(Theme.mono(.small, .medium))
                    .foregroundStyle(Theme.textDim)
                    .monospacedDigit()
                TablerIcon(name: "chevron-right", size: 10, color: Theme.textFaint)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: radius))
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("economics.member.\(title)")
    }
}

/// One-off costs in the range.
private struct EconomicsExpensesPanel: View {
    @ObservedObject var model: EconomicsModel
    let expenses: [ExpenseRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Expenses"), count: expenses.count)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(expenses) { expense in
                    HStack(spacing: 8) {
                        Text(expense.title)
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(EconomicsFormat.money(expense.amount.amount, currency: expense.amount.currency))
                            .font(Theme.mono(.small, .medium))
                            .foregroundStyle(Theme.textDim)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
    }
}

private struct EconomicsDayRow: View {
    @ObservedObject var model: EconomicsModel
    let day: EconomicsLedger.Day
    let longest: TimeInterval
    let radius: CGFloat
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(day.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                .font(Theme.mono(.small, .medium))
                .foregroundStyle(Theme.textDim)
                .frame(width: 110, alignment: .leading)
            VStack(spacing: 4) {
                EconomicsBar(fraction: longest > 0 ? day.human / longest : 0, color: Theme.text.opacity(0.75))
                EconomicsBar(fraction: longest > 0 ? day.agents / longest : 0, color: Theme.highlight)
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(EconomicsFormat.duration(day.human))
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
                Text(EconomicsFormat.duration(day.agents))
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.highlight)
            }
            .monospacedDigit()
            .frame(width: 56, alignment: .trailing)
            Text(day.apiValue > 0 ? model.money(day.apiValue) : "—")
                .font(Theme.mono(.small, .medium))
                .foregroundStyle(day.apiValue > 0 ? Theme.text : Theme.textFaint)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: radius))
        .onHover { hovering = $0 }
        .help(String(localized: "API value of the agents' work that day"))
        .accessibilityElement(children: .combine)
    }
}

/// The rate this project's time is priced at. A project can have its own —
/// a client who pays more, a side project priced at nothing — or follow the
/// general rate set in Settings.
private struct EconomicsProjectRateCard: View {
    @ObservedObject var model: EconomicsModel
    let projectID: UUID
    @State private var amount = ""
    @State private var currency = ""
    @State private var reachesBack = true

    private var own: RateRecord? {
        model.rates.last { $0.scope == .project(projectID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Hourly rate"), count: nil)
            VStack(alignment: .leading, spacing: 10) {
                Text(summary)
                    .font(Theme.mono(.small))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if model.canEdit {
                    HStack(spacing: 8) {
                        TextField(String(localized: "Rate"), text: $amount)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .onSubmit(save)
                            .accessibilityIdentifier("economics.projectRateField")
                        EconomicsCurrencyPicker(currency: $currency)
                        Spacer(minLength: 0)
                        Button(String(localized: "Save"), action: save)
                            .disabled(EconomicsSettingsPage.parse(amount) == nil)
                            .accessibilityIdentifier("economics.projectRateSave")
                    }
                    Toggle(isOn: $reachesBack) {
                        Text("Price this project's earlier work at it too")
                            .font(Theme.mono(.small))
                            .foregroundStyle(Theme.textDim)
                    }
                    .toggleStyle(.checkbox)
                    if own != nil {
                        Button(String(localized: "Use the general rate")) {
                            model.clearProjectRate(projectID)
                        }
                        .buttonStyle(.link)
                        .font(Theme.mono(.small))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.projectRate")
        .onAppear(perform: fill)
        .onChange(of: projectID) { fill() }
    }

    private var summary: String {
        if let own {
            return String(localized: "This project is priced at \(EconomicsFormat.money(own.hourly.amount, currency: own.hourly.currency)) an hour.")
        }
        if let general = model.currentRate(project: nil) {
            return String(localized: "Follows the general rate, \(EconomicsFormat.money(general.hourly.amount, currency: general.hourly.currency)) an hour. Set one here to price this project differently.")
        }
        return String(localized: "No rate yet. Set one here for this project, or a general one in Settings.")
    }

    private func fill() {
        let current = own ?? model.currentRate(project: nil)
        amount = current?.hourly.amountString ?? ""
        currency = current?.hourly.currency ?? model.currency
        reachesBack = own == nil
    }

    private func save() {
        guard let value = EconomicsSettingsPage.parse(amount) else { return }
        model.setRate(amount: value, currency: currency, project: projectID, reachesBack: reachesBack)
    }
}

/// The currencies Economics can convert, the user's own first.
struct EconomicsCurrencyPicker: View {
    @Binding var currency: String
    @ObservedObject private var model = EconomicsModel.shared

    private var choices: [String] {
        var list = [model.currency, "USD", "EUR"]
        list += Set(EconomicsCountry.all.map(\.currency)).sorted()
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    var body: some View {
        Picker("", selection: $currency) {
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(width: 80)
    }
}
