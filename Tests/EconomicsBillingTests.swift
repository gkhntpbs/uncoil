import XCTest
@testable import Uncoil

final class EconomicsBillingTests: XCTestCase {
    private let converter = CurrencyConverter([])

    func testOutstandingIsInvoicedMinusReceivedNeverNegative() {
        let scope = UUID()
        let records = [
            BillingRecord(scopeID: scope, kind: .invoice, amount: Money(100, "USD"), date: .now),
            BillingRecord(scopeID: scope, kind: .payment, amount: Money(40, "USD"), date: .now),
            BillingRecord(scopeID: UUID(), kind: .invoice, amount: Money(999, "USD"), date: .now),
        ]
        let summary = BillingSummary.build(records, scopes: [scope], range: nil, currency: "USD", converter: converter)
        XCTAssertEqual(summary.invoiced, 100)
        XCTAssertEqual(summary.received, 40)
        XCTAssertEqual(summary.outstanding, 60)
        let over = BillingSummary(invoiced: 10, received: 50)
        XCTAssertEqual(over.outstanding, 0)
    }

    func testLimitPeriodsKeepHighestReadingPerRun() {
        let reset = Date(timeIntervalSince1970: 2_000_000_000)
        func sample(_ percent: Double, _ drift: TimeInterval) -> LimitSample {
            LimitSample(provider: .claude, accountID: nil, windowID: "weekly", title: "Weekly", usedPercent: percent,
                        resetsAt: reset.addingTimeInterval(drift), windowMinutes: 7 * 24 * 60, at: reset.addingTimeInterval(-86_400))
        }
        let periods = LimitMath.periods([sample(20, 0), sample(55, 30), sample(40, -20)])
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(periods.first?.usedPercent, 55)
    }

    func testCalendarIntervals() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        let anchor = ISO8601DateFormatter().date(from: "2026-02-10T12:00:00Z")!
        XCTAssertEqual(EconomicsCalendar.intervals(.week, anchor: anchor, calendar: calendar).count, 42)
        XCTAssertEqual(EconomicsCalendar.intervals(.month, anchor: anchor, calendar: calendar).count, 28)
        XCTAssertEqual(EconomicsCalendar.intervals(.year, anchor: anchor, calendar: calendar).count, 12)
    }
}
