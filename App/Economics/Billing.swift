import Foundation

/// Money between the user and a client: an invoice sent, or a payment that
/// came in. Attached to a project, a group or a sidebar folder by id. Like
/// every other record, never edited: a correction voids it and writes anew.
struct BillingRecord: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case invoice
        case payment
    }

    var id = UUID()
    var scopeID: UUID
    var kind: Kind
    var amount: Money
    var date: Date
    var note: String?
    var createdAt: Date = .now
}

/// What a subscription's limit window read at one moment.
struct LimitSample: Codable, Equatable {
    var provider: AgentProvider
    var accountID: UUID?
    var windowID: String
    var title: String
    var usedPercent: Double
    var resetsAt: Date?
    var windowMinutes: Int?
    var at: Date

    var key: String { "\(provider.rawValue)|\(accountID?.uuidString ?? "-")|\(windowID)" }
    var id: String { "\(key)|\(Int(at.timeIntervalSince1970))" }
}

/// One full run of a limit window: from its start to its reset, and how much
/// of it was used by the end.
struct LimitPeriod: Equatable, Identifiable {
    var provider: AgentProvider
    var accountID: UUID?
    var title: String
    var start: Date
    var end: Date
    var usedPercent: Double
    var id: String { "\(provider.rawValue)|\(accountID?.uuidString ?? "-")|\(title)|\(Int(end.timeIntervalSince1970))" }
}

enum LimitMath {
    /// Periods of the long windows (a week or more) from their samples. A
    /// window is told apart by its reset: every sample with the same reset
    /// belongs to the same run, and the highest reading is what it reached.
    static func periods(_ samples: [LimitSample], minimumMinutes: Int = 24 * 60) -> [LimitPeriod] {
        var byRun: [String: LimitPeriod] = [:]
        for sample in samples {
            guard let reset = sample.resetsAt else { continue }
            let minutes = sample.windowMinutes ?? 7 * 24 * 60
            guard minutes >= minimumMinutes else { continue }
            // Resets drift by seconds between readings; an hour groups them.
            let runKey = "\(sample.key)|\(Int(reset.timeIntervalSince1970 / 3_600))"
            let start = reset.addingTimeInterval(-Double(minutes) * 60)
            if var period = byRun[runKey] {
                period.usedPercent = max(period.usedPercent, sample.usedPercent)
                byRun[runKey] = period
            } else {
                byRun[runKey] = LimitPeriod(provider: sample.provider, accountID: sample.accountID, title: sample.title,
                                            start: start, end: reset, usedPercent: sample.usedPercent)
            }
        }
        return byRun.values.sorted { $0.end < $1.end }
    }

    /// The part of a period's use that a set of projects accounts for: the
    /// period's percentage times their share of that provider's API value
    /// in it. Nil when the provider did no priced work in the period.
    static func share(of period: LimitPeriod, usage: [UsageLine], projects: Set<UUID>?) -> Double? {
        var total: Decimal = 0
        var mine: Decimal = 0
        let until = min(period.end, .now)
        for line in usage where line.record.provider == period.provider
            && line.record.at >= period.start && line.record.at < until {
            guard let cost = line.cost else { continue }
            total += cost
            if projects?.contains(line.projectID) ?? true { mine += cost }
        }
        guard total > 0 else { return nil }
        return period.usedPercent * NSDecimalNumber(decimal: mine / total).doubleValue
    }
}

/// Billing for a set of projects: what was invoiced, what came in, and what
/// is still owed.
struct BillingSummary: Equatable {
    var invoiced: Decimal = 0
    var received: Decimal = 0
    /// Invoiced and not yet paid; never below zero.
    var outstanding: Decimal { max(0, invoiced - received) }

    static func build(_ records: [BillingRecord], scopes: Set<UUID>?, range: DateInterval?,
                      currency: String, converter: CurrencyConverter) -> BillingSummary {
        var result = BillingSummary()
        for record in records where (scopes?.contains(record.scopeID) ?? true) && (range?.contains(record.date) ?? true) {
            let value = converter.convert(record.amount.amount, from: record.amount.currency, to: currency, on: record.date) ?? 0
            switch record.kind {
            case .invoice: result.invoiced += value
            case .payment: result.received += value
            }
        }
        return result
    }
}
