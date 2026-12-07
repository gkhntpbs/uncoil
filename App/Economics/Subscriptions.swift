import Foundation

/// A plan paid by the month — Claude Max, ChatGPT Pro, a hosting bill —
/// whose cost Economics sets against what the work would have cost on the API.
///
/// Subscriptions are history like every other record: changing one voids it
/// and writes a new one, so a report over last spring still sees the plan and
/// the price that applied then.
struct SubscriptionRecord: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    /// The agent the plan pays for; nil for a plan that is not an agent's.
    var provider: AgentProvider?
    var name: String
    var monthly: Money
    var start: Date
    /// nil while the plan is still running.
    var end: Date?
    var createdAt: Date = .now
    /// The account profile this plan is for; nil covers every account of
    /// its provider.
    var accountID: UUID?
    /// Who pays. A plan an employer provides is tracked for use, never
    /// counted as the user's spending.
    var paidBy: Payer?

    enum Payer: String, Codable, CaseIterable {
        case me
        case employer
    }

    var isEmployerPaid: Bool { paidBy == .employer }

    /// Average month: a year's days over twelve, so a 30-day range of a
    /// $200 plan is a fair 197, not exactly 200 or 206.
    static let monthLength: TimeInterval = 365.25 / 12 * 86_400

    /// What the plan cost over `range`: the monthly price for the part of the
    /// range the plan was running.
    func cost(in range: DateInterval, now: Date = .now) -> Money {
        let running = DateInterval(start: start, end: max(start, end ?? now))
        guard let overlap = ActivityCalculator.clip(running, to: range) else { return Money(0, monthly.currency) }
        return Money(monthly.amount * Decimal(overlap.duration) / Decimal(Self.monthLength), monthly.currency)
    }

    /// The day the plan's cost is counted at for currency conversion: the
    /// middle of the part of the range it covered.
    func midpoint(in range: DateInterval, now: Date = .now) -> Date {
        let running = DateInterval(start: start, end: max(start, end ?? now))
        guard let overlap = ActivityCalculator.clip(running, to: range) else { return range.start }
        return overlap.start.addingTimeInterval(overlap.duration / 2)
    }
}
