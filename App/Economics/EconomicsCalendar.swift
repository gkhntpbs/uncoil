import Foundation

/// Time and money in calendar periods: the days of recent weeks, the days of
/// a month, the months of a year. Each period is priced on its own, so a
/// plan's share in a day is that day's part of the plan, at that day's use.
enum EconomicsCalendar {
    enum Mode: String, CaseIterable, Identifiable {
        case week
        case month
        case year
        var id: String { rawValue }
    }

    /// How many weeks the week grid shows.
    static let weekRows = 6

    struct Bucket: Identifiable, Equatable {
        var start: Date
        var end: Date
        var human: TimeInterval = 0
        var agents: TimeInterval = 0
        var agentHours: TimeInterval = 0
        /// Agent sessions that worked in the period.
        var sessions = 0
        var scope = EconomicsLedger.Scope()
        /// Each project's part, for the day's chips.
        var projects: [UUID: EconomicsLedger.Scope] = [:]
        var received: Decimal = 0
        var invoiced: Decimal = 0
        /// Share of each provider's long limit these projects used: the
        /// average over the limit periods that ended in this bucket.
        var limits: [AgentProvider: Double] = [:]
        var id: Date { start }
        var isEmpty: Bool { human == 0 && agents == 0 && scope.apiValue == 0 && scope.spent == 0 && received == 0 && invoiced == 0 }
    }

    struct Input {
        var activity: EconomicsActivity
        var projects: Set<UUID>?
        var rates: [RateRecord]
        var subscriptions: [SubscriptionRecord]
        var expenses: [ExpenseRecord]
        var billing: [BillingRecord]
        var periods: [LimitPeriod]
        var currency: String
        var converter: CurrencyConverter
        var agentTimeIsWork = true
        var accountKeys: [UUID: String] = [:]
        var now: Date = .now
    }

    /// The periods a mode shows around a moment: every day of the six weeks
    /// ending with the moment's, the days of its month, or the months of its
    /// year.
    static func intervals(_ mode: Mode, anchor: Date, calendar: Calendar = .current) -> [DateInterval] {
        switch mode {
        case .week:
            guard let week = calendar.dateInterval(of: .weekOfYear, for: anchor),
                  let first = calendar.date(byAdding: .weekOfYear, value: -(weekRows - 1), to: week.start) else { return [] }
            return days(from: first, to: week.end, calendar: calendar)
        case .month:
            guard let month = calendar.dateInterval(of: .month, for: anchor) else { return [] }
            return days(from: month.start, to: month.end, calendar: calendar)
        case .year:
            guard let year = calendar.dateInterval(of: .year, for: anchor) else { return [] }
            return (0..<12).compactMap { index in
                guard let start = calendar.date(byAdding: .month, value: index, to: year.start),
                      let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
                return DateInterval(start: start, end: end)
            }
        }
    }

    private static func days(from start: Date, to end: Date, calendar: Calendar) -> [DateInterval] {
        var result: [DateInterval] = []
        var day = start
        while day < end, let next = calendar.date(byAdding: .day, value: 1, to: day) {
            result.append(DateInterval(start: day, end: next))
            day = next
        }
        return result
    }

    static func buckets(_ mode: Mode, anchor: Date, input: Input, calendar: Calendar = .current) -> [Bucket] {
        intervals(mode, anchor: anchor, calendar: calendar).map { bucket(interval: $0, input: input) }
    }

    static func bucket(interval: DateInterval, input: Input) -> Bucket {
        var bucket = Bucket(start: interval.start, end: interval.end)
        guard interval.start < input.now else { return bucket }
        let summary = ActivityCalculator.summary(
            spans: input.activity.spans, signals: input.activity.signals, range: interval, projects: input.projects
        )
        bucket.human = summary.human
        bucket.agents = summary.agentActiveWall
        bucket.agentHours = summary.agentActiveSum
        bucket.sessions = Set(input.activity.spans.compactMap { span -> String? in
            guard span.actor == .agent, input.projects?.contains(span.projectID) ?? true,
                  AgentEffortClass(rawStatus: span.state) == .active,
                  ActivityCalculator.clip(span.interval, to: interval) != nil else { return nil }
            return (span.sessionID ?? span.id).uuidString
        }).count
        let ledger = EconomicsLedger.build(
            input.activity, range: interval, rates: input.rates, subscriptions: input.subscriptions,
            expenses: input.expenses, currency: input.currency, converter: input.converter, now: input.now,
            agentTimeIsWork: input.agentTimeIsWork, accountKeys: input.accountKeys
        )
        bucket.scope = ledger.scope(for: input.projects)
        bucket.projects = ledger.projects.filter { (input.projects?.contains($0.key) ?? true) && $0.value.workTime > 0 }
        let money = BillingSummary.build(input.billing, scopes: input.projects, range: interval,
                                         currency: input.currency, converter: input.converter)
        bucket.received = money.received
        bucket.invoiced = money.invoiced
        bucket.limits = limits(in: interval, input: input)
        return bucket
    }

    /// Each provider's long-limit share for the periods ending in `interval`.
    static func limits(in interval: DateInterval, input: Input) -> [AgentProvider: Double] {
        var sums: [AgentProvider: (Double, Int)] = [:]
        for period in input.periods where period.end > interval.start && period.end <= interval.end {
            guard let share = LimitMath.share(of: period, usage: input.activity.usage, projects: input.projects) else { continue }
            let current = sums[period.provider] ?? (0, 0)
            sums[period.provider] = (current.0 + share, current.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }
}
