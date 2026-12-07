import Foundation

/// The money side of a report, in the user's own currency.
///
/// Every amount is converted at the exchange rate of its own day: a response
/// from June at June's rate, an hour of work in October at October's. Nothing
/// is converted at "today's rate" after the fact, because that would rewrite
/// the past every time the lira moved.
///
/// Subscriptions are set against what the work would have cost on the API.
/// A plan's cost over the range is shared out among projects by each
/// project's part of that provider's API value; a plan for no agent in
/// particular, by each project's part of all API value. What no project used
/// stays visible as unused rather than vanishing.
struct EconomicsLedger: Equatable {
    struct Scope: Equatable {
        /// What the tokens would have cost on the API.
        var apiValue: Decimal = 0
        /// The user's time at their rate.
        var laborValue: Decimal = 0
        /// The share of subscriptions this scope used.
        var subscriptionShare: Decimal = 0
        /// One-off costs entered for it: a domain, a font, a design.
        var expenses: Decimal = 0
        /// Agent time while the user was not at work on the same project,
        /// priced at the user's rate: the agent did the user's job.
        var agentValue: Decimal = 0
        /// The user's time plus that agent-only time.
        var workTime: TimeInterval = 0
        /// What the work is worth to bill: the user's time and the agents'
        /// time on their behalf, at the user's rate.
        var workValue: Decimal { laborValue + agentValue }
        /// Money that actually went out: plans and purchases.
        var spent: Decimal { subscriptionShare + expenses }
        /// What the work actually cost: the user's time, the plans that paid
        /// for the agents, and what was bought for it.
        var totalCost: Decimal { laborValue + subscriptionShare + expenses }

        static func + (lhs: Scope, rhs: Scope) -> Scope {
            Scope(
                apiValue: lhs.apiValue + rhs.apiValue,
                laborValue: lhs.laborValue + rhs.laborValue,
                subscriptionShare: lhs.subscriptionShare + rhs.subscriptionShare,
                expenses: lhs.expenses + rhs.expenses,
                agentValue: lhs.agentValue + rhs.agentValue,
                workTime: lhs.workTime + rhs.workTime
            )
        }
    }

    struct Plan: Equatable, Identifiable {
        var subscription: SubscriptionRecord
        /// The plan's price over the range, converted.
        var cost: Decimal
        /// API value of the work its provider did in the range.
        var apiValue: Decimal
        var id: UUID { subscription.id }
        /// Provided by an employer: tracked, never the user's cost.
        var isEmployerPaid: Bool { subscription.isEmployerPaid }
        /// How many times over the plan paid for itself; nil when it cost nothing.
        var multiple: Double? {
            cost > 0 ? NSDecimalNumber(decimal: apiValue / cost).doubleValue : nil
        }
    }

    struct Day: Equatable, Identifiable {
        var start: Date
        var human: TimeInterval = 0
        var agents: TimeInterval = 0
        var apiValue: Decimal = 0
        var id: Date { start }
    }

    var currency: String
    var total = Scope()
    var projects: [UUID: Scope] = [:]
    var plans: [Plan] = []
    /// Subscription cost no project's work accounts for.
    var unusedSubscriptions: Decimal = 0
    /// Expenses entered for no project in particular.
    var sharedExpenses: Decimal = 0
    /// Something could not be converted: exchange rates are missing.
    var isIncomplete = false

    static func build(
        _ activity: EconomicsActivity,
        range: DateInterval,
        rates: [RateRecord],
        subscriptions: [SubscriptionRecord],
        expenses: [ExpenseRecord] = [],
        currency: String,
        converter: CurrencyConverter,
        now: Date = .now,
        policy: ActivityPolicy = .standard,
        agentTimeIsWork: Bool = true,
        accountKeys: [UUID: String] = [:]
    ) -> EconomicsLedger {
        var ledger = EconomicsLedger(currency: currency)
        func convert(_ amount: Decimal, _ from: String, _ date: Date) -> Decimal {
            if let value = converter.convert(amount, from: from, to: currency, on: date) { return value }
            ledger.isIncomplete = true
            return 0
        }

        // API value, per project and per provider.
        var apiByProvider: [AgentProvider: Decimal] = [:]
        var apiByProjectProvider: [UUID: [AgentProvider: Decimal]] = [:]
        // Per account too, for plans bound to one account.
        var apiByAccount: [String: Decimal] = [:]
        var apiByProjectAccount: [UUID: [String: Decimal]] = [:]
        for line in activity.usage where range.contains(line.record.at) {
            guard let usd = line.cost else { continue }
            let value = convert(usd, "USD", line.record.at)
            let account = "\(line.record.provider.rawValue)|\(line.record.account ?? "")"
            apiByAccount[account, default: 0] += value
            apiByProjectAccount[line.projectID, default: [:]][account, default: 0] += value
            ledger.total.apiValue += value
            ledger.projects[line.projectID, default: Scope()].apiValue += value
            apiByProvider[line.record.provider, default: 0] += value
            apiByProjectProvider[line.projectID, default: [:]][line.record.provider, default: 0] += value
        }

        // The user's time, at the rate of its moment, in the currency of its day.
        let human = ActivityCalculator.humanIntervals(
            signals: activity.signals,
            manual: activity.spans.filter { $0.actor == .human && $0.source != .measured },
            policy: policy
        ).compactMap { item -> HumanInterval? in
            ActivityCalculator.clip(item.interval, to: range).map {
                HumanInterval(projectID: item.projectID, interval: $0, source: item.source)
            }
        }
        for item in human {
            ledger.total.workTime += item.interval.duration
            ledger.projects[item.projectID, default: Scope()].workTime += item.interval.duration
        }
        for line in LaborValuation.lines(for: human, rates: rates) {
            guard let value = line.value else { continue }
            let converted = convert(value.amount, value.currency, line.interval.start)
            ledger.total.laborValue += converted
            ledger.projects[line.projectID, default: Scope()].laborValue += converted
        }

        // Agent time on a project while the user was not working on it.
        if agentTimeIsWork {
            var agentByProject: [UUID: [DateInterval]] = [:]
            for span in activity.spans where span.actor == .agent {
                guard AgentEffortClass(rawStatus: span.state) == .active,
                      let clipped = ActivityCalculator.clip(span.interval, to: range) else { continue }
                agentByProject[span.projectID, default: []].append(clipped)
            }
            var agentOnly: [HumanInterval] = []
            for (project, intervals) in agentByProject {
                let mine = human.filter { $0.projectID == project }.map(\.interval)
                let pieces = ActivityCalculator.subtract(ActivityCalculator.union(intervals), mine)
                agentOnly += pieces.map { HumanInterval(projectID: project, interval: $0, source: .measured) }
            }
            for item in agentOnly {
                ledger.total.workTime += item.interval.duration
                ledger.projects[item.projectID, default: Scope()].workTime += item.interval.duration
            }
            for line in LaborValuation.lines(for: agentOnly, rates: rates) {
                guard let value = line.value else { continue }
                let converted = convert(value.amount, value.currency, line.interval.start)
                ledger.total.agentValue += converted
                ledger.projects[line.projectID, default: Scope()].agentValue += converted
            }
        }

        // Plans, shared out by use.
        for subscription in subscriptions {
            let price = subscription.cost(in: range, now: now)
            guard price.amount > 0 else { continue }
            let cost = convert(price.amount, price.currency, subscription.midpoint(in: range, now: now))
            let accountKey = subscription.accountID.flatMap { id in
                subscription.provider.map { "\($0.rawValue)|\(accountKeys[id] ?? "")" }
            }
            let basis: Decimal = if let accountKey {
                apiByAccount[accountKey] ?? 0
            } else {
                subscription.provider.map { apiByProvider[$0] ?? 0 } ?? ledger.total.apiValue
            }
            ledger.plans.append(Plan(subscription: subscription, cost: cost, apiValue: basis))
            // An employer's plan is shown, compared, and kept out of the bill.
            guard !subscription.isEmployerPaid else { continue }
            ledger.total.subscriptionShare += cost
            guard basis > 0 else {
                ledger.unusedSubscriptions += cost
                continue
            }
            for (project, byProvider) in apiByProjectProvider {
                let used: Decimal = if let accountKey {
                    apiByProjectAccount[project]?[accountKey] ?? 0
                } else {
                    subscription.provider.map { byProvider[$0] ?? 0 } ?? byProvider.values.reduce(0, +)
                }
                guard used > 0 else { continue }
                ledger.projects[project, default: Scope()].subscriptionShare += cost * used / basis
            }
        }
        ledger.plans.sort { $0.cost > $1.cost }

        // One-off costs, on their own day. A shared one (no project) counts
        // in the whole, not in any project.
        for expense in expenses where range.contains(expense.date) {
            let value = convert(expense.amount.amount, expense.amount.currency, expense.date)
            ledger.total.expenses += value
            if let project = expense.projectID {
                ledger.projects[project, default: Scope()].expenses += value
            } else {
                ledger.sharedExpenses += value
            }
        }
        return ledger
    }

    /// The sum of a set of projects; nil is everything.
    func scope(for projects: Set<UUID>?) -> Scope {
        guard let projects else { return total }
        return projects.reduce(Scope()) { $0 + (self.projects[$1] ?? Scope()) }
    }

    /// One row per calendar day of `range` for a set of projects — or for all
    /// of them when `projects` is nil.
    static func days(
        _ activity: EconomicsActivity,
        range: DateInterval,
        projects: Set<UUID>?,
        currency: String,
        converter: CurrencyConverter,
        calendar: Calendar = .current,
        policy: ActivityPolicy = .standard
    ) -> [Day] {
        var result: [Day] = []
        var start = calendar.startOfDay(for: range.start)
        while start < range.end {
            guard let next = calendar.date(byAdding: .day, value: 1, to: start) else { break }
            let day = DateInterval(start: max(start, range.start), end: min(next, range.end))
            if day.duration > 0 {
                let summary = ActivityCalculator.summary(
                    spans: activity.spans, signals: activity.signals,
                    range: day, projects: projects, policy: policy
                )
                result.append(Day(start: start, human: summary.human, agents: summary.agentActiveWall))
            }
            start = next
        }
        for line in activity.usage where range.contains(line.record.at) && (projects?.contains(line.projectID) ?? true) {
            guard let usd = line.cost,
                  let value = converter.convert(usd, from: "USD", to: currency, on: line.record.at),
                  let index = result.lastIndex(where: { $0.start <= line.record.at }) else { continue }
            result[index].apiValue += value
        }
        return result
    }
}
