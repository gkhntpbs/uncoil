import Foundation
import SwiftUI

/// What the Economics page shows, shared by its sidebar and its page — the
/// two live in different columns of the window but show the same thing.
@MainActor
final class EconomicsModel: ObservableObject {
    static let shared = EconomicsModel()

    enum Selection: Equatable, Hashable {
        case overview
        /// Every personal project, or every work project, together.
        case group(personal: Bool)
        /// A group the user made: several projects that are one piece of work.
        case collection(UUID)
        /// A folder of the main sidebar, with everything inside it.
        case folder(UUID)
        case project(UUID)
        case settings

        var storageValue: String {
            switch self {
            case .overview: "overview"
            case .settings: "settings"
            case .group(let personal): personal ? "group.personal" : "group.work"
            case .collection(let id): "collection." + id.uuidString
            case .folder(let id): "folder." + id.uuidString
            case .project(let id): id.uuidString
            }
        }

        init(storageValue: String) {
            switch storageValue {
            case "settings": self = .settings
            case "group.personal": self = .group(personal: true)
            case "group.work": self = .group(personal: false)
            case let value where value.hasPrefix("folder."):
                self = UUID(uuidString: String(value.dropFirst("folder.".count))).map(Selection.folder) ?? .overview
            case let value where value.hasPrefix("collection."):
                self = UUID(uuidString: String(value.dropFirst("collection.".count))).map(Selection.collection) ?? .overview
            default: self = UUID(uuidString: storageValue).map(Selection.project) ?? .overview
            }
        }
    }

    private let defaults = LaunchConfig.shared.appDefaults

    @Published var selection: Selection {
        didSet { defaults.set(selection.storageValue, forKey: "economics.selection") }
    }
    @Published var range: EconomicsRange {
        didSet {
            defaults.set(range.rawValue, forKey: "economics.range")
            reload()
        }
    }
    /// Where the user works: the currency, the official exchange rates and
    /// the inflation that apply.
    @Published var countryCode: String {
        didSet {
            defaults.set(countryCode, forKey: "economics.country")
            reload()
            refreshReferenceData(force: true)
        }
    }
    /// The user's own inflation figure, in percent, which wins over the
    /// published one; empty to use the published one.
    @Published var inflationOverride: String {
        didSet { defaults.set(inflationOverride, forKey: "economics.inflationOverride") }
    }

    /// The projects the user chose to follow here, in the order chosen.
    /// Economics shows these, not every project Uncoil knows.
    @Published private(set) var tracked: [UUID] {
        didSet { defaults.set(tracked.map(\.uuidString), forKey: "economics.tracked") }
    }
    /// Which of them are personal rather than work.
    @Published private(set) var personal: Set<UUID> {
        didSet { defaults.set(personal.map(\.uuidString).sorted(), forKey: "economics.personal") }
    }
    /// Projects the user put together under one name: a product and its
    /// apps, a client and its repositories.
    struct ProjectGroup: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String
        var personal = false
        var members: [UUID] = []
    }

    @Published private(set) var groups: [ProjectGroup] {
        didSet { defaults.set(try? JSONEncoder().encode(groups), forKey: "economics.groups") }
    }
    /// The main sidebar's folders shape the tree, so Economics reads like the
    /// rest of the app; off, every project stands on its own.
    @Published var useFolders: Bool {
        didSet { defaults.set(useFolders, forKey: "economics.useFolders") }
    }
    /// The main sidebar's folders and which folder each project sits in.
    @Published private(set) var folders: [ProjectFolder] = []
    private var folderOf: [UUID: UUID] = [:]

    /// Groups and folders whose contents are shown under them.
    @Published var expanded: Set<UUID> {
        didSet { defaults.set(expanded.map(\.uuidString), forKey: "economics.expanded") }
    }

    /// The user's own model prices, USD per million tokens.
    @Published private(set) var priceOverrides: [String: ModelPrice] = [:]
    @Published private(set) var expenses: [ExpenseRecord] = []

    @Published private(set) var billing: [BillingRecord] = []
    /// The agent accounts set up in Uncoil, for binding plans to one.
    @Published private(set) var accounts: [AccountProfile] = []
    @Published private(set) var limitPeriods: [LimitPeriod] = []
    /// The last thirteen months, for the calendar; loaded when it is shown.
    @Published private(set) var longActivity = EconomicsActivity()
    private var longLoadedAt: Date?
    @Published var calendarMode: EconomicsCalendar.Mode {
        didSet { defaults.set(calendarMode.rawValue, forKey: "economics.calendarMode") }
    }
    @Published var calendarAnchor = Date()
    /// Agent time counts as the user's work, priced at their rate.
    @Published var agentTimeIsWork: Bool {
        didSet {
            defaults.set(agentTimeIsWork, forKey: "economics.agentTimeIsWork")
            reload()
        }
    }

    @Published private(set) var report: EconomicsReport?
    @Published private(set) var ledger: EconomicsLedger?
    @Published private(set) var activity = EconomicsActivity()
    @Published private(set) var rates: [RateRecord] = []
    @Published private(set) var subscriptions: [SubscriptionRecord] = []
    @Published private(set) var converter = CurrencyConverter([])
    @Published private(set) var inflation: [InflationRate] = []
    @Published private(set) var historyStart: Date?
    @Published private(set) var loadError: String?
    @Published private(set) var referenceStatus = ReferenceStatus()

    struct ReferenceStatus: Equatable {
        var isFetching = false
        var lastFetched: Date?
        var error: String?
    }

    private var appliedLaunchSelection = false
    /// Project ids and roots, from the window's project store.
    private var projects: [(id: UUID, path: String)] = []

    private init() {
        selection = Selection(storageValue: defaults.string(forKey: "economics.selection") ?? "overview")
        range = EconomicsRange(rawValue: defaults.string(forKey: "economics.range") ?? "") ?? .week
        countryCode = defaults.string(forKey: "economics.country") ?? EconomicsCountry.current.code
        inflationOverride = defaults.string(forKey: "economics.inflationOverride") ?? ""
        tracked = (defaults.stringArray(forKey: "economics.tracked") ?? []).compactMap(UUID.init(uuidString:))
        personal = Set((defaults.stringArray(forKey: "economics.personal") ?? []).compactMap(UUID.init(uuidString:)))
        groups = (defaults.data(forKey: "economics.groups")).flatMap { try? JSONDecoder().decode([ProjectGroup].self, from: $0) } ?? []
        agentTimeIsWork = defaults.object(forKey: "economics.agentTimeIsWork") as? Bool ?? true
        calendarMode = EconomicsCalendar.Mode(rawValue: defaults.string(forKey: "economics.calendarMode") ?? "") ?? .week
        useFolders = defaults.object(forKey: "economics.useFolders") as? Bool ?? true
        expanded = Set((defaults.stringArray(forKey: "economics.expanded") ?? []).compactMap(UUID.init(uuidString:)))
        priceOverrides = Self.loadPrices(defaults.data(forKey: "economics.prices"))
        ModelPricing.overrides = priceOverrides
        if let last = defaults.object(forKey: "economics.referenceFetched") as? Date {
            referenceStatus.lastFetched = last
        }
    }

    var country: EconomicsCountry { EconomicsCountry.named(countryCode) ?? .current }
    var currency: String { country.currency }
    var isFixture: Bool { LaunchConfig.shared.economicsFixture }
    var canEdit: Bool { ActivityRecorder.shared != nil && !isFixture }

    var interval: DateInterval { range.interval(endingAt: Date()) }

    /// The latest annual inflation in effect: the user's figure, else the
    /// latest published one.
    var effectiveInflation: (percent: Decimal, label: String)? {
        let typed = inflationOverride.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if let value = Decimal(string: typed, locale: Locale(identifier: "en_US_POSIX")) {
            return (value, String(localized: "your figure"))
        }
        guard let latest = inflation.last else { return nil }
        return (latest.percent, String(localized: "World Bank, \(String(latest.year))"))
    }

    // MARK: - Loading

    func setFolders(_ folders: [ProjectFolder], projects: [Project]) {
        let ids = Set(folders.map(\.id))
        let next = Dictionary(projects.compactMap { project in
            project.folderID.flatMap { ids.contains($0) ? (project.id, $0) : nil }
        }, uniquingKeysWith: { a, _ in a })
        if folders != self.folders { self.folders = folders }
        if next != folderOf { folderOf = next; objectWillChange.send() }
    }

    func folder(_ id: UUID) -> ProjectFolder? {
        folders.first { $0.id == id }
    }

    /// Whether a project sits in a folder, directly or further down.
    func project(_ project: UUID, isIn folder: UUID) -> Bool {
        var current = folderOf[project]
        var seen = Set<UUID>()
        while let id = current, seen.insert(id).inserted {
            if id == folder { return true }
            current = self.folder(id)?.parentID
        }
        return false
    }

    func setProjects(_ projects: [Project]) {
        if let wanted = LaunchConfig.shared.economicsSelection, !appliedLaunchSelection {
            appliedLaunchSelection = true
            switch wanted {
            case "settings": selection = .settings
            case "project": selection = projects.first.map { .project($0.id) } ?? .overview
            default: selection = .overview
            }
        }
        if isFixture, tracked.isEmpty, let first = projects.first {
            // Sample data: the first project personal, so both groups show.
            tracked = projects.map(\.id)
            if first.folderID != nil {
                // In a sidebar folder already: show the folder, open.
                personal = [first.id]
                expanded = Set(folders.map(\.id))
            } else {
                groups = [ProjectGroup(name: String(localized: "Sample group"), personal: true, members: [first.id])]
                expanded = [groups[0].id]
            }
        }
        let next = projects.map { (id: $0.id, path: $0.rootPath) }
        guard next.map(\.id) != self.projects.map(\.id) || next.map(\.path) != self.projects.map(\.path) else { return }
        self.projects = next
        reload()
    }

    func reload() {
        let interval = self.interval
        if isFixture {
            activity = EconomicsFixture.activity(now: interval.end, projectIDs: projects.map(\.id))
            rates = EconomicsFixture.rates
            subscriptions = EconomicsFixture.subscriptions(now: interval.end)
            converter = CurrencyConverter(EconomicsFixture.fxRates(now: interval.end))
            inflation = [InflationRate(country: countryCode, year: 2025, percent: Decimal(string: "34.9")!, source: .worldBank)]
            billing = EconomicsFixture.billing(now: interval.end, projectIDs: projects.map(\.id))
            limitPeriods = EconomicsFixture.limitPeriods(now: interval.end)
        } else if let recorder = ActivityRecorder.shared {
            do {
                activity = try recorder.activity(in: interval, projects: projects)
                rates = try recorder.rates()
                subscriptions = try recorder.subscriptions()
                expenses = try recorder.expenses()
                billing = try recorder.billing()
                limitPeriods = LimitMath.periods(try recorder.limitSamples(since: Date().addingTimeInterval(-400 * 86_400)))
                converter = CurrencyConverter(try recorder.fxRates(), preferred: countryCode == "TR" ? .tcmb : nil)
                inflation = try recorder.inflation(country: countryCode)
                historyStart = try recorder.earliestImport()
                loadError = nil
            } catch {
                loadError = error.localizedDescription
                return
            }
        } else {
            activity = EconomicsActivity()
        }
        report = EconomicsReport.build(activity, range: interval, rates: rates)
        ledger = EconomicsLedger.build(
            activity, range: interval, rates: rates, subscriptions: subscriptions,
            expenses: expenses, currency: currency, converter: converter, agentTimeIsWork: agentTimeIsWork,
            accountKeys: accountKeys
        )
    }

    // MARK: - Which projects

    func isTracked(_ id: UUID) -> Bool { tracked.contains(id) }

    /// A project in a group is what its group is.
    func isPersonal(_ id: UUID) -> Bool {
        group(of: id)?.personal ?? personal.contains(id)
    }

    func group(of project: UUID) -> ProjectGroup? {
        groups.first { $0.members.contains(project) }
    }

    func group(_ id: UUID) -> ProjectGroup? {
        groups.first { $0.id == id }
    }

    func setTracked(_ id: UUID, _ on: Bool) {
        if on {
            if !tracked.contains(id) { tracked.append(id) }
        } else {
            tracked.removeAll { $0 == id }
            personal.remove(id)
            setGroup(of: id, to: nil)
            if selection == .project(id) { selection = .overview }
        }
    }

    func setPersonal(_ id: UUID, _ on: Bool) {
        setTracked(id, true)
        if let group = group(of: id) {
            setGroupPersonal(group.id, on)
            return
        }
        if on { personal.insert(id) } else { personal.remove(id) }
    }

    // MARK: - Groups

    @discardableResult
    func createGroup(named name: String, with members: [UUID] = []) -> UUID {
        var group = ProjectGroup(name: name)
        group.personal = members.first.map(isPersonal) ?? false
        groups.append(group)
        for member in members { setGroup(of: member, to: group.id) }
        expanded.insert(group.id)
        return group.id
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = name
    }

    func setGroupPersonal(_ id: UUID, _ on: Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].personal = on
    }

    /// Its projects stay followed, on their own again.
    func deleteGroup(_ id: UUID) {
        guard let group = group(id) else { return }
        for member in group.members where group.personal { personal.insert(member) }
        groups.removeAll { $0.id == id }
        expanded.remove(id)
        if selection == .collection(id) { selection = .overview }
    }

    /// Moves a project into a group, or out of every group with nil.
    func setGroup(of project: UUID, to id: UUID?) {
        for index in groups.indices { groups[index].members.removeAll { $0 == project } }
        guard let id, let index = groups.firstIndex(where: { $0.id == id }) else { return }
        if !tracked.contains(project) { tracked.append(project) }
        groups[index].members.append(project)
    }

    func toggleExpanded(_ id: UUID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// One node of the project tree: a group the user made, a sidebar
    /// folder, or a project.
    enum Entry: Identifiable {
        case group(ProjectGroup, members: [UUID])
        case folder(ProjectFolder, children: [Entry])
        case project(UUID)

        var id: UUID {
            switch self {
            case .group(let group, _): group.id
            case .folder(let folder, _): folder.id
            case .project(let id): id
            }
        }

        var selection: Selection {
            switch self {
            case .group(let group, _): .collection(group.id)
            case .folder(let folder, _): .folder(folder.id)
            case .project(let id): .project(id)
            }
        }
    }

    /// Personal or work (nil: both): the groups the user made, then the
    /// sidebar's folders as the sidebar has them, then projects on their own.
    /// A folder with nothing followed inside is left out.
    func entries(personal wanted: Bool?, among existing: Set<UUID>) -> [Entry] {
        let grouped = groups
            .filter { wanted == nil || $0.personal == wanted }
            .map { group in Entry.group(group, members: group.members.filter { existing.contains($0) && tracked.contains($0) }) }
        let loose = tracked.filter {
            existing.contains($0) && group(of: $0) == nil && (wanted == nil || personal.contains($0) == wanted)
        }
        guard useFolders else { return grouped + loose.map(Entry.project) }
        let knownFolders = Set(folders.map(\.id))
        var visited = Set<UUID>()
        func children(of parent: UUID?) -> [Entry] {
            let subfolders = folders
                .filter { ($0.parentID.flatMap { knownFolders.contains($0) ? $0 : nil }) == parent }
                .sorted { $0.sortIndex < $1.sortIndex }
                .compactMap { folder -> Entry? in
                    guard visited.insert(folder.id).inserted else { return nil }
                    let inside = children(of: folder.id)
                    return inside.isEmpty ? nil : .folder(folder, children: inside)
                }
            let projects = loose.filter { folderOf[$0] == parent }.map(Entry.project)
            return subfolders + projects
        }
        return grouped + children(of: nil)
    }

    /// The tree as rows, opened where the user opened it.
    func rows(_ entries: [Entry], level: Int = 0) -> [(entry: Entry, level: Int)] {
        var result: [(entry: Entry, level: Int)] = []
        for entry in entries {
            result.append((entry, level))
            guard expanded.contains(entry.id) else { continue }
            switch entry {
            case .group(_, let members): result += members.map { (Entry.project($0), level + 1) }
            case .folder(_, let inside): result += rows(inside, level: level + 1)
            case .project: break
            }
        }
        return result
    }

    /// Every followed project that still exists, personal or work.
    func members(personal wanted: Bool?, among existing: Set<UUID>) -> [UUID] {
        tracked.filter { existing.contains($0) && (wanted == nil || isPersonal($0) == wanted) }
    }

    /// The ids a selection's money is summed over: its projects, plus the
    /// groups themselves, which can carry expenses of their own. Nil when
    /// nothing is followed yet, so the overview falls back to everything.
    func scopeIDs(_ selection: Selection, existing: Set<UUID>) -> Set<UUID>? {
        switch selection {
        case .project(let id):
            return [id]
        case .collection(let id):
            return Set((group(id)?.members ?? []).filter { existing.contains($0) }).union([id])
        case .folder(let id):
            return Set(tracked.filter { existing.contains($0) && project($0, isIn: id) }).union([id])
        case .group(let personal):
            return Set(members(personal: personal, among: existing))
                .union(groups.filter { $0.personal == personal }.map(\.id))
        case .overview, .settings:
            let all = members(personal: nil, among: existing)
            return all.isEmpty ? nil : Set(all).union(groups.map(\.id)).union(folders.map(\.id))
        }
    }

    // MARK: - Calendar

    /// Loads the calendar's thirteen months, at most every five minutes.
    func loadLongActivity(force: Bool = false) {
        if !force, let loaded = longLoadedAt, Date().timeIntervalSince(loaded) < 300 { return }
        let now = Date()
        let start = Calendar.current.date(byAdding: .month, value: -13, to: now) ?? now
        let window = DateInterval(start: start, end: now)
        if isFixture {
            longActivity = EconomicsFixture.activity(now: now, projectIDs: projects.map(\.id))
        } else if let recorder = ActivityRecorder.shared {
            longActivity = (try? recorder.activity(in: window, projects: projects)) ?? EconomicsActivity()
        }
        longLoadedAt = now
    }

    func calendarBuckets(_ ids: Set<UUID>?) -> [EconomicsCalendar.Bucket] {
        EconomicsCalendar.buckets(calendarMode, anchor: calendarAnchor, input: .init(
            activity: longActivity, projects: ids, rates: rates, subscriptions: subscriptions,
            expenses: expenses, billing: billing, periods: limitPeriods,
            currency: currency, converter: converter, agentTimeIsWork: agentTimeIsWork,
            accountKeys: accountKeys
        ))
    }

    /// Moves the calendar a page back or forward.
    func stepCalendar(_ direction: Int) {
        let unit: Calendar.Component = switch calendarMode {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        let step = calendarMode == .week ? 6 * direction : direction
        calendarAnchor = Calendar.current.date(byAdding: unit, value: step, to: calendarAnchor) ?? calendarAnchor
    }

    // MARK: - Accounts

    func setAccounts(_ accounts: [AccountProfile]) {
        guard accounts != self.accounts else { return }
        self.accounts = accounts
        reload()
    }

    /// Account id → the key its usage records carry: the profile's
    /// directory, or empty for the provider's default account.
    var accountKeys: [UUID: String] {
        Dictionary(accounts.map { ($0.id, $0.directoryName ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    func account(_ id: UUID?) -> AccountProfile? {
        id.flatMap { id in accounts.first { $0.id == id } }
    }

    /// How a plan's account was used in the range: on work, on the user's
    /// own projects, and elsewhere — as API value.
    struct AccountUse: Identifiable {
        var subscription: SubscriptionRecord
        var work: Decimal = 0
        var personal: Decimal = 0
        var other: Decimal = 0
        var total: Decimal { work + personal + other }
        var id: UUID { subscription.id }
    }

    func accountUses() -> [AccountUse] {
        let keys = accountKeys
        return subscriptions.filter { plan in
            plan.provider != nil && plan.start < interval.end && (plan.end ?? .distantFuture) > interval.start
        }.map { plan in
            var use = AccountUse(subscription: plan)
            let key = plan.accountID.map { keys[$0] ?? "" }
            for line in activity.usage where line.record.provider == plan.provider && interval.contains(line.record.at) {
                if let key, (line.record.account ?? "") != key { continue }
                guard let usd = line.cost,
                      let value = converter.convert(usd, from: "USD", to: currency, on: line.record.at) else { continue }
                if !isTracked(line.projectID) {
                    use.other += value
                } else if isPersonal(line.projectID) {
                    use.personal += value
                } else {
                    use.work += value
                }
            }
            return use
        }
    }

    // MARK: - Billing

    func billingRecords(_ ids: Set<UUID>?) -> [BillingRecord] {
        billing.filter { ids?.contains($0.scopeID) ?? true }.sorted { $0.date > $1.date }
    }

    func billingSummary(_ ids: Set<UUID>?, range: DateInterval?) -> BillingSummary {
        BillingSummary.build(billing, scopes: ids, range: range, currency: currency, converter: converter)
    }

    func addBilling(_ record: BillingRecord) {
        perform { try $0.addBilling(record) }
        refreshReferenceData(force: false)
    }

    func editBilling(_ old: BillingRecord, to new: BillingRecord) {
        perform { recorder in
            var next = new
            next.id = UUID()
            next.createdAt = .now
            try recorder.void(old.id, reason: "edited")
            try recorder.addBilling(next)
        }
    }

    func deleteBilling(_ record: BillingRecord) {
        perform { try $0.void(record.id, reason: "deleted") }
    }

    /// The limit periods running now, latest reading each.
    var currentLimits: [LimitPeriod] {
        let now = Date()
        var latest: [String: LimitPeriod] = [:]
        for period in limitPeriods where period.end > now && period.start <= now {
            let key = "\(period.provider.rawValue)|\(period.accountID?.uuidString ?? "-")|\(period.title)"
            latest[key] = period
        }
        return latest.values.sorted { $0.provider.rawValue < $1.provider.rawValue }
    }

    // MARK: - Editing

    func setRate(amount: Decimal, currency: String, project: UUID?, reachesBack: Bool) {
        perform {
            try $0.setRate(RateRecord(
                scope: project.map(RateRecord.Scope.project) ?? .global,
                hourly: Money(amount, currency),
                effectiveFrom: reachesBack ? .distantPast : .now
            ))
        }
    }

    func addRate(amount: Decimal, currency: String, project: UUID?, from: Date) {
        perform {
            try $0.setRate(RateRecord(
                scope: project.map(RateRecord.Scope.project) ?? .global,
                hourly: Money(amount, currency), effectiveFrom: from
            ))
        }
    }

    /// Changes a rate already set: the old record is voided and a corrected
    /// one written in its place, from the same moment unless moved.
    func editRate(_ rate: RateRecord, amount: Decimal, currency: String, from: Date) {
        perform { recorder in
            var next = rate
            next.id = UUID()
            next.hourly = Money(amount, currency)
            next.effectiveFrom = from
            next.createdAt = .now
            try recorder.void(rate.id, reason: "edited")
            try recorder.setRate(next)
        }
    }

    func deleteRate(_ rate: RateRecord) {
        perform { try $0.void(rate.id, reason: "deleted") }
    }

    /// Drops a project's own rate; its time goes back to the general rate.
    func clearProjectRate(_ project: UUID) {
        perform { recorder in
            for rate in self.rates where rate.scope == .project(project) {
                try recorder.void(rate.id, reason: "project rate cleared")
            }
        }
    }

    func addSubscription(_ subscription: SubscriptionRecord) {
        perform { try $0.addSubscription(subscription) }
        refreshReferenceData(force: false)
    }

    /// Ends a plan today: the old record is voided and replaced by one with
    /// an end, so its history up to today still counts.
    func endSubscription(_ subscription: SubscriptionRecord) {
        perform { recorder in
            var ended = subscription
            ended.id = UUID()
            ended.end = .now
            ended.createdAt = .now
            try recorder.void(subscription.id, reason: "ended")
            try recorder.addSubscription(ended)
        }
    }

    /// Corrects a plan: same story as a rate, void and replace.
    func editSubscription(_ old: SubscriptionRecord, to new: SubscriptionRecord) {
        perform { recorder in
            var next = new
            next.id = UUID()
            next.createdAt = .now
            try recorder.void(old.id, reason: "edited")
            try recorder.addSubscription(next)
        }
        refreshReferenceData(force: false)
    }

    func addExpense(_ expense: ExpenseRecord) {
        perform { try $0.addExpense(expense) }
        refreshReferenceData(force: false)
    }

    func editExpense(_ old: ExpenseRecord, to new: ExpenseRecord) {
        perform { recorder in
            var next = new
            next.id = UUID()
            next.createdAt = .now
            try recorder.void(old.id, reason: "edited")
            try recorder.addExpense(next)
        }
    }

    func deleteExpense(_ expense: ExpenseRecord) {
        perform { try $0.void(expense.id, reason: "deleted") }
    }

    /// Sets or clears the user's price for a model. Every response of that
    /// model is repriced, past ones too: a price is a fact about the model,
    /// not about the day.
    func setPrice(_ price: ModelPrice?, for model: String) {
        let id = ModelPricing.normalized(model)
        if let price { priceOverrides[id] = price } else { priceOverrides.removeValue(forKey: id) }
        ModelPricing.overrides = priceOverrides
        if !isFixture { defaults.set(Self.savePrices(priceOverrides), forKey: "economics.prices") }
        reload()
    }

    /// Every model seen in the range, priced or not.
    var modelsSeen: [(provider: AgentProvider, model: String)] {
        var seen = Set<String>()
        var result: [(AgentProvider, String)] = []
        for line in activity.usage where seen.insert(ModelPricing.normalized(line.record.model)).inserted {
            result.append((line.record.provider, ModelPricing.normalized(line.record.model)))
        }
        for id in priceOverrides.keys where seen.insert(id).inserted {
            result.append((id.hasPrefix("claude") ? .claude : .codex, id))
        }
        return result.sorted { $0.1 < $1.1 }.map { (provider: $0.0, model: $0.1) }
    }

    private struct StoredPrice: Codable {
        var input: Decimal
        var output: Decimal
        var cacheRead: Decimal
    }

    private static func loadPrices(_ data: Data?) -> [String: ModelPrice] {
        guard let data, let stored = try? JSONDecoder().decode([String: StoredPrice].self, from: data) else { return [:] }
        return stored.mapValues { item in
            ModelPrice(input: item.input, output: item.output,
                       cacheReadMultiplier: item.input > 0 ? item.cacheRead / item.input : 0.1)
        }
    }

    private static func savePrices(_ prices: [String: ModelPrice]) -> Data? {
        try? JSONEncoder().encode(prices.mapValues {
            StoredPrice(input: $0.input, output: $0.output, cacheRead: $0.input * $0.cacheReadMultiplier)
        })
    }

    /// Removes a plan entered by mistake: it never counted.
    func deleteSubscription(_ subscription: SubscriptionRecord) {
        perform { try $0.void(subscription.id, reason: "deleted") }
    }

    private func perform(_ change: (ActivityRecorder) throws -> Void) {
        guard canEdit, let recorder = ActivityRecorder.shared else { return }
        do {
            try change(recorder)
            reload()
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: - Exchange rates and inflation

    /// Fetches what is missing, at most once a day unless forced. Rates go
    /// back as far as the history does, so June's work converts at June's rate.
    func refreshReferenceData(force: Bool) {
        guard canEdit, !referenceStatus.isFetching else { return }
        if !force, let last = referenceStatus.lastFetched, Date().timeIntervalSince(last) < 12 * 3600 { return }
        var currencies: Set<String> = ["USD", currency]
        currencies.formUnion(rates.map(\.hourly.currency))
        currencies.formUnion(subscriptions.map(\.monthly.currency))
        currencies.formUnion(expenses.map(\.amount.currency))
        let since = min(historyStart ?? .now, rates.map(\.effectiveFrom).filter { $0 > .distantPast }.min() ?? .now,
                        subscriptions.map(\.start).min() ?? .now)
            .addingTimeInterval(-14 * 86_400)
        let earliest = max(since, Date().addingTimeInterval(-3 * 365 * 86_400))
        let country = countryCode
        referenceStatus.isFetching = true
        referenceStatus.error = nil
        Task {
            var errors: [String] = []
            var fx: [FXRate] = []
            var inflation: [InflationRate] = []
            do { fx += try await ReferenceDataFetcher.ecb(currencies: Array(currencies), since: earliest) }
            catch { errors.append("ECB: \(error.localizedDescription)") }
            if country == "TR" {
                do { fx += try await ReferenceDataFetcher.tcmbToday() }
                catch { errors.append("TCMB: \(error.localizedDescription)") }
            }
            do { inflation = try await ReferenceDataFetcher.worldBankInflation(country: country) }
            catch { errors.append("World Bank: \(error.localizedDescription)") }
            do { try ActivityRecorder.shared?.storeReference(fx: fx, inflation: inflation) }
            catch { errors.append(error.localizedDescription) }
            referenceStatus.isFetching = false
            referenceStatus.error = errors.isEmpty ? nil : errors.joined(separator: " · ")
            if !fx.isEmpty || !inflation.isEmpty {
                referenceStatus.lastFetched = .now
                defaults.set(Date(), forKey: "economics.referenceFetched")
            }
            reload()
        }
    }

    // MARK: - Reading figures

    func scope(_ project: UUID?) -> EconomicsLedger.Scope {
        guard let ledger else { return .init() }
        guard let project else { return ledger.total }
        return ledger.projects[project] ?? .init()
    }

    func scope(_ ids: Set<UUID>?) -> EconomicsLedger.Scope {
        ledger?.scope(for: ids) ?? .init()
    }

    /// Time for a set of projects; nil is everything.
    func summary(_ ids: Set<UUID>?) -> ActivitySummary {
        guard let ids else { return report?.total ?? ActivitySummary() }
        return ActivityCalculator.summary(
            spans: activity.spans, signals: activity.signals, range: interval, projects: ids
        )
    }

    /// Tokens and API value by model, for a set of projects; nil is everything.
    func modelLines(_ ids: Set<UUID>?) -> [EconomicsReport.ModelLine] {
        var byModel: [String: EconomicsReport.ModelLine] = [:]
        let range = interval
        for line in activity.usage where range.contains(line.record.at) && (ids?.contains(line.projectID) ?? true) {
            let key = "\(line.record.provider.rawValue)|\(line.record.model)"
            byModel[key, default: .init(provider: line.record.provider, model: line.record.model, usage: UsageSummary())]
                .usage.add(line)
        }
        return byModel.values.sorted {
            $0.usage.cost != $1.usage.cost ? $0.usage.cost > $1.usage.cost : $0.usage.tokens > $1.usage.tokens
        }
    }

    func line(_ project: UUID) -> EconomicsReport.ProjectLine? {
        report?.projects.first { $0.projectID == project }
    }

    /// The rate that prices a project's time now: its own, else the general one.
    func currentRate(project: UUID?) -> RateRecord? {
        let now = Date()
        if let project, let own = LaborValuation.rate(at: now, project: project, rates: rates.filter { $0.scope == .project(project) }) {
            return own
        }
        return LaborValuation.rate(at: now, project: project ?? ProjectPathResolver.outside, rates: rates.filter { $0.scope == .global })
    }

    /// An amount in the user's currency with its dollar value beside it:
    /// "₺43.667,00 ($857,12)" — at the latest known rate.
    func money(_ amount: Decimal) -> String {
        let text = EconomicsFormat.money(amount, currency: currency)
        guard currency != "USD", amount != 0,
              let usd = converter.convert(amount, from: currency, to: "USD", on: .now) else { return text }
        return "\(text) (\(EconomicsFormat.money(usd, currency: "USD")))"
    }

    /// The same without the dollars, for tight places: calendar cells, the
    /// sidebar.
    func moneyCompact(_ amount: Decimal) -> String {
        let text = abs(amount) >= 1000 ? EconomicsFormat.money(amount, currency: currency, cents: false) : EconomicsFormat.money(amount, currency: currency)
        return text
    }
}
