import Foundation

/// Puts a price on human time with the rate that applied *when the work was
/// done*. A rate set today never reaches back: history keeps its own rates.
enum LaborValuation {
    /// The rate for `project` at `moment`: the project's own rate if one is in
    /// effect, else the global one. Among rates of the same scope, the latest
    /// `effectiveFrom` not after `moment` wins; a tie goes to the one written last.
    static func rate(at moment: Date, project: UUID, rates: [RateRecord]) -> RateRecord? {
        func latest(_ scope: RateRecord.Scope) -> RateRecord? {
            let candidates = rates.filter { $0.scope == scope && $0.effectiveFrom <= moment }
            return candidates.max { a, b in
                a.effectiveFrom != b.effectiveFrom ? a.effectiveFrom < b.effectiveFrom : a.createdAt < b.createdAt
            }
        }
        return latest(.project(project)) ?? latest(.global)
    }

    /// One priced piece of work: the time, the rate it was priced at, the value.
    struct Line: Equatable {
        var projectID: UUID
        var interval: DateInterval
        /// nil when no rate was in effect: the time is real, its value unknown.
        var rate: RateRecord?
        var value: Money?
    }

    /// Prices each interval, split wherever a relevant rate takes effect inside it.
    static func lines(for intervals: [HumanInterval], rates: [RateRecord]) -> [Line] {
        var result: [Line] = []
        for item in intervals {
            let boundaries = rates
                .filter { $0.scope == .global || $0.scope == .project(item.projectID) }
                .map(\.effectiveFrom)
                .filter { $0 > item.interval.start && $0 < item.interval.end }
            let cuts = ([item.interval.start] + Set(boundaries).sorted() + [item.interval.end])
            for (start, end) in zip(cuts, cuts.dropFirst()) where end > start {
                let piece = DateInterval(start: start, end: end)
                let rate = rate(at: start, project: item.projectID, rates: rates)
                var value: Money?
                if let rate {
                    // Multiplied before dividing, so whole minutes at a round
                    // rate come out exact.
                    let amount = Decimal(piece.duration) * rate.hourly.amount / Decimal(3600)
                    value = Money(amount, rate.hourly.currency)
                }
                result.append(Line(projectID: item.projectID, interval: piece, rate: rate, value: value))
            }
        }
        return result
    }

    static func total(_ lines: [Line]) -> MoneyTotals {
        var totals = MoneyTotals()
        for case let value? in lines.map(\.value) { totals.add(value) }
        return totals
    }

    /// Human time with no rate to price it, so a missing rate is visible
    /// rather than silently counted as zero.
    static func unpricedDuration(_ lines: [Line]) -> TimeInterval {
        lines.filter { $0.rate == nil }.reduce(0) { $0 + $1.interval.duration }
    }
}

/// Expense totals, kept apart by provenance: measured, allocated, estimated
/// and manual money are never summed into one figure without the user seeing
/// what it is made of.
enum ExpenseSummary {
    static func totals(
        _ expenses: [ExpenseRecord],
        projectID: UUID?
    ) -> [MoneyProvenance: MoneyTotals] {
        var result: [MoneyProvenance: MoneyTotals] = [:]
        for expense in expenses where projectID == nil || expense.projectID == projectID {
            result[expense.provenance, default: MoneyTotals()].add(expense.amount)
        }
        return result
    }
}
