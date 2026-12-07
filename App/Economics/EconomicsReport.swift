import Foundation

/// What a report reads: the spans and signals that touch its range.
struct EconomicsActivity: Equatable {
    var spans: [ActivitySpan] = []
    var signals: [HumanSignal] = []
    /// Token usage in the range, each with the project it resolved to.
    var usage: [UsageLine] = []
}

/// The span of time a report covers.
enum EconomicsRange: String, CaseIterable, Identifiable {
    case today
    case week
    case month
    case year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: String(localized: "Today")
        case .week: String(localized: "7 Days")
        case .month: String(localized: "30 Days")
        case .year: String(localized: "12 Months")
        }
    }

    var iconName: String {
        switch self {
        case .today: "sun"
        case .week: "calendar-week"
        case .month: "calendar-month"
        case .year: "calendar"
        }
    }

    func interval(endingAt now: Date, calendar: Calendar = .current) -> DateInterval {
        let start: Date
        switch self {
        case .today: start = calendar.startOfDay(for: now)
        case .week: start = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        case .month: start = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        case .year: start = calendar.date(byAdding: .month, value: -12, to: now) ?? now
        }
        return DateInterval(start: start, end: max(start, now))
    }
}

/// Tokens and what they would cost at API prices, for one scope.
struct UsageSummary: Equatable {
    var responses = 0
    var tokens = 0
    var outputTokens = 0
    /// USD at the providers' API prices, for the tokens whose model is priced.
    var cost: Decimal = 0
    /// Tokens from models with no price in the table: counted, not priced.
    var unpricedTokens = 0
    /// Part of `cost` priced from third-party reports rather than the
    /// provider's own list.
    var reportedCost: Decimal = 0

    var isEmpty: Bool { responses == 0 }

    mutating func add(_ line: UsageLine) {
        responses += 1
        tokens += line.record.totalTokens
        outputTokens += line.record.outputTokens
        if let cost = line.cost {
            self.cost += cost
            if ModelPricing.entry(for: line.record.model)?.basis == .reported { reportedCost += cost }
        } else {
            unpricedTokens += line.record.totalTokens
        }
    }
}

/// Time, tokens and money per project and per agent over one range — the
/// figures the Economics page draws. Pure: built from records, so it is the
/// same for the live store and for a fixture, and every rule in it is the
/// calculator's.
struct EconomicsReport: Equatable {
    struct ProjectLine: Equatable, Identifiable {
        var projectID: UUID
        var summary: ActivitySummary
        var usage = UsageSummary()
        /// The user's time priced at the rate in effect when it was spent.
        var labor = MoneyTotals()
        var id: UUID { projectID }
        /// What orders the list: the user's time and the agents' wall time.
        var weight: TimeInterval { summary.human + summary.agentActiveWall }
    }

    struct ModelLine: Equatable, Identifiable {
        var provider: AgentProvider
        var model: String
        var usage: UsageSummary
        var id: String { "\(provider.rawValue)|\(model)" }
    }

    var range: DateInterval
    var total: ActivitySummary
    /// Projects with any time or tokens in the range, busiest first.
    var projects: [ProjectLine]
    /// Agent-hours per provider, largest first.
    var providers: [(provider: AgentProvider, active: TimeInterval)]
    var usage = UsageSummary()
    /// Most expensive first.
    var models: [ModelLine] = []
    var labor = MoneyTotals()
    /// The user's time in the range with no rate to price it.
    var unpricedHuman: TimeInterval = 0
    var hasRate = false

    var isEmpty: Bool {
        total.elapsed <= 0 && total.human <= 0 && total.agentWaiting <= 0 && usage.isEmpty
    }

    static func == (lhs: EconomicsReport, rhs: EconomicsReport) -> Bool {
        lhs.range == rhs.range && lhs.total == rhs.total && lhs.projects == rhs.projects
            && lhs.providers.map(\.provider) == rhs.providers.map(\.provider)
            && lhs.providers.map(\.active) == rhs.providers.map(\.active)
            && lhs.usage == rhs.usage && lhs.models == rhs.models
            && lhs.labor == rhs.labor && lhs.unpricedHuman == rhs.unpricedHuman
    }

    static func build(
        _ activity: EconomicsActivity,
        range: DateInterval,
        rates: [RateRecord] = [],
        policy: ActivityPolicy = .standard
    ) -> EconomicsReport {
        let total = ActivityCalculator.summary(
            spans: activity.spans, signals: activity.signals, range: range, policy: policy
        )

        // The user's time, priced at the rate of its moment.
        let human = ActivityCalculator.humanIntervals(
            signals: activity.signals,
            manual: activity.spans.filter { $0.actor == .human && $0.source != .measured },
            policy: policy
        ).compactMap { item -> HumanInterval? in
            ActivityCalculator.clip(item.interval, to: range).map {
                HumanInterval(projectID: item.projectID, interval: $0, source: item.source)
            }
        }
        let priced = LaborValuation.lines(for: human, rates: rates)

        var usageByProject: [UUID: UsageSummary] = [:]
        var usageByModel: [String: ModelLine] = [:]
        var usage = UsageSummary()
        for line in activity.usage where range.contains(line.record.at) {
            usage.add(line)
            usageByProject[line.projectID, default: UsageSummary()].add(line)
            let key = "\(line.record.provider.rawValue)|\(line.record.model)"
            usageByModel[key, default: ModelLine(provider: line.record.provider, model: line.record.model, usage: UsageSummary())]
                .usage.add(line)
        }

        var ids = Set(activity.spans.map(\.projectID))
        ids.formUnion(activity.signals.compactMap(\.projectID))
        ids.formUnion(usageByProject.keys)
        var projects: [ProjectLine] = []
        for id in ids {
            var line = ProjectLine(
                projectID: id,
                summary: ActivityCalculator.summary(
                    spans: activity.spans, signals: activity.signals,
                    range: range, projectID: id, policy: policy
                ),
                usage: usageByProject[id] ?? UsageSummary()
            )
            line.labor = LaborValuation.total(priced.filter { $0.projectID == id })
            if line.weight > 0 || line.summary.agentWaiting > 0 || !line.usage.isEmpty { projects.append(line) }
        }
        projects.sort { lhs, rhs in
            if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
            if lhs.usage.cost != rhs.usage.cost { return lhs.usage.cost > rhs.usage.cost }
            return lhs.projectID.uuidString < rhs.projectID.uuidString
        }
        let ranked: [(key: AgentProvider, value: TimeInterval)] = total.agentActiveByProvider
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.rawValue < rhs.key.rawValue
            }
        let providers = ranked.map { (provider: $0.key, active: $0.value) }
        let models = usageByModel.values.sorted { lhs, rhs in
            if lhs.usage.cost != rhs.usage.cost { return lhs.usage.cost > rhs.usage.cost }
            if lhs.usage.tokens != rhs.usage.tokens { return lhs.usage.tokens > rhs.usage.tokens }
            return lhs.id < rhs.id
        }
        return EconomicsReport(
            range: range, total: total, projects: projects, providers: providers,
            usage: usage, models: models,
            labor: LaborValuation.total(priced),
            unpricedHuman: LaborValuation.unpricedDuration(priced),
            hasRate: !rates.isEmpty
        )
    }
}

enum EconomicsFormat {
    /// Written the way the currency's own country writes it, always with
    /// cents: "₺43.667,00", "$1,204.00", "€12,40".
    static func money(_ amount: Decimal, currency: String = "USD", cents: Bool = true) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(cents ? 2 : 0)).locale(locale(for: currency)))
    }

    /// The locale whose conventions a currency is written in; the user's own
    /// for one not listed.
    static func locale(for currency: String) -> Locale {
        switch currency {
        case "TRY": Locale(identifier: "tr_TR")
        case "USD": Locale(identifier: "en_US")
        case "EUR": Locale(identifier: "de_DE")
        case "GBP": Locale(identifier: "en_GB")
        case "JPY": Locale(identifier: "ja_JP")
        default: .current
        }
    }

    /// "820", "14.2K", "3.1M", "1.2B".
    static func tokens(_ count: Int) -> String {
        let value = Double(count)
        switch value {
        case ..<1_000: return "\(count)"
        case ..<1_000_000: return String(format: "%.1fK", value / 1_000)
        case ..<1_000_000_000: return String(format: "%.1fM", value / 1_000_000)
        default: return String(format: "%.1fB", value / 1_000_000_000)
        }
    }

    /// Every currency on its own, never added together.
    static func totals(_ totals: MoneyTotals) -> String {
        totals.currencies.map { money(totals.amount(in: $0), currency: $0) }.joined(separator: " + ")
    }

    /// "0m", "45m", "3h 12m", "12h" — minutes are dropped past ten hours,
    /// where they stop being information.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        if hours >= 10 || rest == 0 { return "\(hours)h" }
        return "\(hours)h \(rest)m"
    }
}

/// Synthetic records for `-economics-fixture`, so the page can be looked at
/// populated on a machine that has recorded nothing (UI-test launches never
/// record).
enum EconomicsFixture {
    static func activity(now: Date, projectIDs: [UUID]) -> EconomicsActivity {
        guard !projectIDs.isEmpty else { return EconomicsActivity() }
        var spans: [ActivitySpan] = []
        var signals: [HumanSignal] = []
        var usage: [UsageLine] = []
        let providers: [AgentProvider] = [.claude, .codex, .claude]
        for (index, projectID) in projectIDs.prefix(3).enumerated() {
            let weight = Double(3 - index)
            for day in 0..<5 {
                let base = now.addingTimeInterval(-Double(day) * 86_400 - Double(index) * 5_400 - 600)
                let start = base.addingTimeInterval(-weight * 2_400)
                spans.append(ActivitySpan(
                    actor: .agent, projectID: projectID, provider: providers[index % providers.count],
                    state: "running", start: start, end: start.addingTimeInterval(weight * 1_500)
                ))
                spans.append(ActivitySpan(
                    actor: .agent, projectID: projectID, provider: .codex,
                    state: "thinking", start: start.addingTimeInterval(600),
                    end: start.addingTimeInterval(600 + weight * 900)
                ))
                spans.append(ActivitySpan(
                    actor: .agent, projectID: projectID, provider: providers[index % providers.count],
                    state: "waitingForPermission", start: start.addingTimeInterval(weight * 1_500),
                    end: start.addingTimeInterval(weight * 1_500 + 240)
                ))
                for response in 0..<Int(weight * 6) {
                    let claude = response % 3 != 2
                    usage.append(UsageLine(
                        record: TokenUsageRecord(
                            id: .stable("fixture|\(projectID)|\(day)|\(response)"),
                            at: start.addingTimeInterval(Double(response) * 120),
                            provider: claude ? .claude : .codex,
                            model: claude ? (response % 4 == 0 ? "claude-fable-5-2" : "claude-opus-5-5") : "gpt-6.2-sol",
                            cwd: "/fixture",
                            inputTokens: 1_200, outputTokens: 2_400 + response * 300,
                            cacheReadTokens: 180_000, cacheWrite1hTokens: claude ? 12_000 : 0
                        ),
                        projectID: projectID
                    ))
                }
                for minute in stride(from: 0, to: Int(weight * 40), by: 4) {
                    signals.append(HumanSignal(
                        at: start.addingTimeInterval(Double(minute) * 60),
                        kind: minute == 0 ? .prompt : .keystroke,
                        projectID: projectID
                    ))
                }
            }
        }
        return EconomicsActivity(spans: spans, signals: signals, usage: usage)
    }

    /// Two plans, so the subscription comparison has something to compare.
    static func subscriptions(now: Date) -> [SubscriptionRecord] {
        [
            SubscriptionRecord(provider: .claude, name: "Claude Max", monthly: Money(200, "USD"), start: now.addingTimeInterval(-90 * 86_400)),
            SubscriptionRecord(provider: .codex, name: "ChatGPT Pro", monthly: Money(200, "USD"), start: now.addingTimeInterval(-40 * 86_400), paidBy: .employer),
        ]
    }

    /// An invoice and a part payment for the first project.
    static func billing(now: Date, projectIDs: [UUID]) -> [BillingRecord] {
        guard let project = projectIDs.first else { return [] }
        return [
            BillingRecord(scopeID: project, kind: .invoice, amount: Money(60_000, "TRY"), date: now.addingTimeInterval(-4 * 86_400), note: "December, first half"),
            BillingRecord(scopeID: project, kind: .payment, amount: Money(40_000, "TRY"), date: now.addingTimeInterval(-86_400), note: "Bank transfer"),
        ]
    }

    /// Weekly limit runs for both agents: the current week and the ones before.
    static func limitPeriods(now: Date) -> [LimitPeriod] {
        let week = 7.0 * 86_400
        let reset = now.addingTimeInterval(2 * 86_400)
        return [(AgentProvider.claude, [62.0, 81, 55, 40]), (.codex, [18.0, 30, 12, 0])].flatMap { provider, used in
            used.enumerated().map { index, percent in
                let end = reset.addingTimeInterval(-Double(index) * week)
                return LimitPeriod(provider: provider, accountID: nil, title: "Weekly", start: end.addingTimeInterval(-week), end: end, usedPercent: percent)
            }
        }
    }

    /// Fixed rates for the last weeks: one euro buys 1.09 dollars and 55.4 lira.
    static func fxRates(now: Date) -> [FXRate] {
        stride(from: 0, to: 400, by: 1).flatMap { day -> [FXRate] in
            let date = CurrencyConverter.dayString(now.addingTimeInterval(-Double(day) * 86_400))
            return [
                FXRate(day: date, currency: "USD", perEuro: Decimal(string: "1.0865")!, source: .ecb),
                FXRate(day: date, currency: "TRY", perEuro: Decimal(string: "55.3554")!, source: .ecb),
                FXRate(day: date, currency: "GBP", perEuro: Decimal(string: "0.8367")!, source: .ecb),
            ]
        }
    }

    /// A rate, so the fixture shows the value of the user's time.
    static let rates = [
        RateRecord(scope: .global, hourly: Money(85, "USD"), effectiveFrom: .distantPast),
    ]
}
