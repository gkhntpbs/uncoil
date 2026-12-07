import Foundation

/// An amount in one currency. `Decimal`, never `Double`: money adds up exactly.
/// Stored as its decimal string so no binary rounding ever touches it.
struct Money: Codable, Equatable, Hashable {
    var amount: Decimal
    /// ISO 4217 code, upper-case: `USD`, `TRY`, `EUR`.
    var currency: String

    init(_ amount: Decimal, _ currency: String) {
        self.amount = amount
        self.currency = currency.uppercased()
    }

    init?(string: String, currency: String) {
        guard let value = Decimal(string: string, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        self.init(value, currency)
    }

    /// Canonical text form: `.` as the separator, no grouping.
    var amountString: String {
        NSDecimalNumber(decimal: amount).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    /// Rounded to `scale` places, banker's rounding avoided — plain half-up,
    /// which is what a person checking by hand expects.
    func rounded(_ scale: Int = 2) -> Money {
        var input = amount
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, .plain)
        return Money(output, currency)
    }
}

/// Totals kept per currency. Nothing is converted implicitly: adding USD to
/// TRY without a dated exchange rate would be a number nobody could explain.
struct MoneyTotals: Equatable {
    private(set) var byCurrency: [String: Decimal] = [:]

    mutating func add(_ money: Money) {
        byCurrency[money.currency, default: 0] += money.amount
    }

    func amount(in currency: String) -> Decimal {
        byCurrency[currency.uppercased()] ?? 0
    }

    var isEmpty: Bool { byCurrency.isEmpty }
    var currencies: [String] { byCurrency.keys.sorted() }
}

/// Where a monetary figure comes from. Every figure carries one, and the
/// interface shows it: a measured expense and an estimate never look alike.
enum MoneyProvenance: String, Codable, CaseIterable {
    /// Actually incurred and observed: a metered API charge.
    case measured
    /// A share of a real cost spread across projects (a subscription).
    case allocated
    /// Not incurred, or not yet: a projection.
    case estimated
    /// Entered by the user.
    case manual
}

/// An hourly rate, effective from a moment on. Rates are never edited: a new
/// rate is a new record, so work done before it keeps the rate it was done at.
struct RateRecord: Codable, Equatable, Identifiable {
    enum Scope: Equatable, Hashable, Codable {
        case global
        case project(UUID)
    }

    var id: UUID = UUID()
    var scope: Scope
    var hourly: Money
    var effectiveFrom: Date
    /// When the record was written; breaks ties between two rates set for the
    /// same scope and moment — the later one wins.
    var createdAt: Date = .now
    var note: String?
}

/// A cost attached to a project, or shared (projectID nil).
struct ExpenseRecord: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var projectID: UUID?
    var title: String
    /// Free-form grouping: `ai`, `hosting`, `software`, `infrastructure`…
    var category: String
    var provenance: MoneyProvenance
    var amount: Money
    var date: Date
    var createdAt: Date = .now
    var note: String?
}
