import XCTest
@testable import Finance

final class ReportTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private var today: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 11))! }
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
    private func row(_ name: String, _ amount: Double, _ d: Date, _ category: String = "Groceries", account: String = "A") -> ReportRow {
        ReportRow(date: d, name: name, amount: amount, category: category, accountId: account, accountName: account)
    }

    func testRanges() {
        let q = ReportRange.containing(date(2026, 8, 15), kind: .quarter, calendar: cal)
        XCTAssertEqual(q.start, cal.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        XCTAssertEqual(q.end, cal.date(from: DateComponents(year: 2026, month: 10, day: 1)))
        XCTAssertEqual(q.label, "Q3 2026")
        XCTAssertEqual(q.shifted(-1, kind: .quarter, calendar: cal).label, "Q2 2026")
        let y = ReportRange.containing(date(2026, 3, 1), kind: .year, calendar: cal)
        XCTAssertEqual(y.shifted(1, kind: .year, calendar: cal).label, "2027")
        let c = ReportRange.custom(from: date(2026, 3, 10), through: date(2026, 3, 1), calendar: cal)
        XCTAssertTrue(c.contains(date(2026, 3, 10)))
        XCTAssertFalse(c.contains(date(2026, 3, 11)))
    }

    func testIncomeSpendingSavingsRateAndTransfersLeftOut() {
        let rows = [
            row("PAYROLL", 4000, date(2026, 1, 15), "Income"),
            row("FRESH MARKET #12", -300, date(2026, 1, 20)),
            row("FRESH MARKET #40", -200, date(2026, 2, 3)),
            row("CORNER BISTRO", -400, date(2026, 2, 9), "Dining"),
            row("Transfer to savings", -1000, date(2026, 2, 16), Categorizer.transfer),
            row("PAYROLL", 4000, date(2025, 12, 15), "Income"),   // outside the year
        ]
        let r = ReportService.report(rows: rows, range: .containing(date(2026, 6, 1), kind: .year, calendar: cal),
                                     today: today, calendar: cal)
        XCTAssertEqual(r.income, 4000)
        XCTAssertEqual(r.spending, 900)
        XCTAssertEqual(r.savingsRate!, 0.775, accuracy: 0.0001)
        XCTAssertEqual(r.byCategory.first?.category, "Groceries")
        XCTAssertEqual(r.byMerchant.first?.name, "Fresh Market", "store numbers are grouped together")
        XCTAssertEqual(r.byMerchant.first?.count, 2)
        XCTAssertEqual(r.months.count, 11, "January through November (not months after today)")
        XCTAssertEqual(r.biggestMonths(1).first?.month, cal.date(from: DateComponents(year: 2026, month: 2, day: 1)))
        XCTAssertEqual(r.rows.count, 5, "the transfer is still listed")
    }

    func testFiltersByAccountAndCategory() {
        let rows = [
            row("FRESH MARKET", -100, date(2026, 5, 1), account: "A"),
            row("FRESH MARKET", -50, date(2026, 5, 2), account: "B"),
            row("CORNER BISTRO", -20, date(2026, 5, 3), "Dining", account: "A"),
        ]
        let range = ReportRange.containing(date(2026, 5, 1), kind: .month, calendar: cal)
        let a = ReportService.report(rows: rows, range: range, filter: ReportFilter(accountIds: ["A"]), today: today, calendar: cal)
        XCTAssertEqual(a.spending, 120)
        let g = ReportService.report(rows: rows, range: range, filter: ReportFilter(categories: ["Groceries"]),
                                     netWorthToday: 1000, today: today, calendar: cal)
        XCTAssertEqual(g.spending, 150)
        XCTAssertNil(g.netWorthChange, "net worth means nothing for one category")
    }

    func testNetWorthChangeWorksBackFromToday() {
        let rows = [
            row("PAYROLL", 3000, date(2026, 3, 15), "Income"),
            row("RENT", -1000, date(2026, 3, 1), "Housing"),
            row("PAYROLL", 3000, date(2026, 4, 15), "Income"),   // after March
        ]
        let r = ReportService.report(rows: rows, range: .containing(date(2026, 3, 1), kind: .month, calendar: cal),
                                     netWorthToday: 10_000, today: today, calendar: cal)
        XCTAssertEqual(r.netWorthEnd, 7000)
        XCTAssertEqual(r.netWorthStart, 5000)
        XCTAssertEqual(r.netWorthChange, 2000)
    }

    func testFeesAndInterest() {
        XCTAssertTrue(ReportService.isFeeOrInterest(row("MONTHLY SERVICE FEE", -12, today, "Other")))
        XCTAssertTrue(ReportService.isFeeOrInterest(row("INTEREST CHARGE ON PURCHASES", -8.62, today, "Other")))
        XCTAssertTrue(ReportService.isFeeOrInterest(row("Anything", -5, today, "Bank Fees")))
        XCTAssertTrue(ReportService.isFeeOrInterest(row("FINANCE CHARGE", -3, today, "Other")))
        XCTAssertFalse(ReportService.isFeeOrInterest(row("BEAN THERE COFFEE", -5, today, "Dining")), "COFFEE isn't FEE")
        XCTAssertFalse(ReportService.isFeeOrInterest(row("INTEREST PAID", 4.10, today, "Income")), "interest earned isn't a cost")
    }

    func testSubscriptionsPaidInRange() {
        let charges = (1...6).map { row("STREAMFLIX", -15.49, date(2026, $0 + 4, 7), "Entertainment") }
        let subs = SubscriptionService.detect(charges.map {
            ChargeRow(id: $0.id, name: $0.name, amount: $0.amount, date: $0.date, category: $0.category, accountId: "A")
        }, today: today, calendar: cal)
        let r = ReportService.report(rows: charges, range: .containing(date(2026, 1, 1), kind: .year, calendar: cal),
                                     subscriptions: subs, today: today, calendar: cal)
        XCTAssertEqual(r.subscriptionsPaid, 15.49 * 6, accuracy: 0.001)
        XCTAssertEqual(r.subscriptionsAnnual, 15.49 * 12, accuracy: 0.001)
        XCTAssertEqual(r.subscriptionCount, 1)
    }

    func testCSVEscapesAndListsEverything() {
        let rows = [row("=HYPERLINK(\"x\")", -10, date(2026, 5, 1)), row("SMITH, JONES & CO", -5, date(2026, 5, 2))]
        let r = ReportService.report(rows: rows, range: .containing(date(2026, 5, 1), kind: .month, calendar: cal), today: today, calendar: cal)
        let csv = ReportService.csv(r)
        XCTAssertTrue(csv.contains("\"'=HYPERLINK(\"\"x\"\")\""), csv)
        XCTAssertTrue(csv.contains("\"SMITH, JONES & CO\""))
        XCTAssertTrue(csv.contains("Spending,15.00"))
        XCTAssertEqual(ReportService.escape("-12.50"), "-12.50", "numbers aren't touched")
    }

    func testDemoDataHasFeesInTheYearInReview() {
        let file = DemoData.make(today: today, calendar: cal)
        let rows = file.transactions.map {
            ReportRow(id: $0.id, date: $0.date, name: $0.name, amount: $0.amount, category: $0.category,
                      accountId: $0.accountId, accountName: $0.accountName, isLinkedTransfer: $0.transferPeerId != nil)
        }
        let r = ReportService.report(rows: rows, range: .containing(today, kind: .year, calendar: cal), today: today, calendar: cal)
        XCTAssertGreaterThanOrEqual(r.fees.count, 3)
        XCTAssertGreaterThan(r.income, r.spending, "the demo household saves money")
    }
}

final class CardDebtTests: XCTestCase {
    private let cal = Calendar(identifier: .gregorian)
    private func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: 12))! }

    func testOwedUtilizationAndThisMonth() {
        let today = d(2026, 12, 27)
        let cards = CardDebt.cards(
            [.init(accountId: "v", name: "Visa", balanceToday: -600, limit: 1000, aprPercent: 24, dueDay: 5)],
            transactions: [("v", d(2026, 12, 3), -250, false), ("v", d(2026, 12, 10), 400, false),
                           ("v", d(2026, 12, 20), -50, true), ("v", d(2026, 11, 28), -999, false)],
            schedules: [], today: today, calendar: cal)
        let c = cards[0]
        XCTAssertEqual(c.owed, 600)
        XCTAssertEqual(c.utilization!, 0.6, accuracy: 0.0001)
        XCTAssertEqual(CardDebt.level(c.utilization!), .high)
        XCTAssertEqual(c.chargedThisMonth, 250, "pending and last month's charges don't count")
        XCTAssertEqual(c.paidThisMonth, 400)
        XCTAssertTrue(c.needsPayment)
    }

    func testStatementBalanceFromTheClosingDay() {
        let c = CardDebt.cards(
            [.init(accountId: "v", name: "Visa", balanceToday: -900, limit: nil, aprPercent: nil, dueDay: nil, statementClosingDay: 15)],
            transactions: [("v", d(2026, 12, 14), -100, false),   // on the statement
                           ("v", d(2026, 12, 18), -300, false),   // after it closed
                           ("v", d(2026, 12, 20), 250, false)],   // a payment after it closed
            schedules: [], today: d(2026, 12, 27), calendar: cal)[0]
        XCTAssertEqual(c.statementBalance!, 850, accuracy: 0.001, "900 owed now, less 300 spent since, plus 250 paid since")
        XCTAssertEqual(cal.component(.day, from: c.statementDate!), 15)
        XCTAssertEqual(c.statementLeftToPay!, 600, accuracy: 0.001)
    }

    func testClosingDayEarlierThisMonthOrLastMonth() {
        XCTAssertEqual(CardDebt.lastClosing(day: 31, today: d(2026, 3, 10), calendar: cal).map { cal.component(.day, from: $0) }, 28,
                       "February closes on its last day")
        XCTAssertEqual(CardDebt.lastClosing(day: 5, today: d(2026, 3, 10), calendar: cal).map { cal.component(.month, from: $0) }, 3)
    }

    func testScheduledTransferIsTheNextPayment() {
        let pay = ScheduleItem(name: "Pay Visa", amount: 300, dueDay: 5, category: "Transfer", isTransfer: true,
                               fromAccountId: "chk", toAccountId: "v")
        let c = CardDebt.cards([.init(accountId: "v", name: "Visa", balanceToday: -600, limit: nil, aprPercent: nil, dueDay: nil)],
                               transactions: [], schedules: [pay], today: d(2026, 12, 27), calendar: cal)[0]
        XCTAssertEqual(c.nextPayment?.amount, 300)
        XCTAssertEqual(c.nextPayment.map { cal.component(.day, from: $0.date) }, 5)
        XCTAssertFalse(c.needsPayment)
        XCTAssertNil(c.utilization)
    }

    private func card(_ id: String, owed: Double, apr: Double?) -> CardDebt.Card {
        CardDebt.Card(accountId: id, name: id, owed: owed, limit: nil, aprPercent: apr, dueDay: nil,
                      chargedThisMonth: 0, paidThisMonth: 0, nextPayment: nil)
    }

    func testPlanPaysHighestRateFirst() {
        let plan = CardDebt.plan([card("low", owed: 1000, apr: 10), card("high", owed: 1000, apr: 29.99)], monthly: 300)
        XCTAssertTrue(plan.paysOff)
        XCTAssertEqual(plan.cards.map(\.accountId), ["high", "low"])
        XCTAssertLessThan(plan.cards[0].paidOffInMonths, plan.cards[1].paidOffInMonths)
        XCTAssertEqual(plan.months, plan.cards[1].paidOffInMonths)
        XCTAssertGreaterThan(plan.totalInterest, 0)
        XCTAssertLessThan(plan.months, 9)
        XCTAssertEqual(plan.cards.reduce(0) { $0 + $1.payThisMonth }, 300, accuracy: 0.01, "the whole amount is shared out")
        XCTAssertEqual(plan.cards[1].payThisMonth, plan.cards[1].minimumThisMonth, accuracy: 0.001, "the lower rate gets only its minimum")
        XCTAssertGreaterThan(plan.cards[0].payThisMonth, plan.cards[0].minimumThisMonth)
    }

    func testChargeCardIsPaidInFullFirst() {
        var amex = card("amex", owed: 300, apr: nil); amex.payInFull = true
        let plan = CardDebt.plan([card("visa", owed: 1000, apr: 25), amex], monthly: 500)
        XCTAssertEqual(plan.cards.first?.accountId, "amex")
        XCTAssertEqual(plan.cards[0].payThisMonth, 300, accuracy: 0.001)
        XCTAssertEqual(plan.cards[1].payThisMonth, 200, accuracy: 0.001, "only what's left goes to the other card")
        XCTAssertTrue(plan.missingRates.isEmpty, "a charge card needs no rate")
        XCTAssertEqual(plan.payInFullShortfall, 0)
        XCTAssertEqual(CardDebt.plan([amex], monthly: 100).payInFullShortfall, 200)
    }

    func testPlanThatCantKeepUpWithInterest() {
        let plan = CardDebt.plan([card("v", owed: 10000, apr: 30)], monthly: 100)
        XCTAssertFalse(plan.paysOff)
    }

    func testMissingRateIsFlagged() {
        let plan = CardDebt.plan([card("v", owed: 500, apr: nil)], monthly: 100)
        XCTAssertEqual(plan.missingRates, ["v"])
        XCTAssertEqual(plan.months, 5)
        XCTAssertEqual(plan.totalInterest, 0)
    }

    func testHistoryIsPositiveOwed() {
        let h = CardDebt.history(totalBalanceToday: -600, transactions: [(d(2026, 12, 10), -100)], months: 2,
                                 today: d(2026, 12, 27), calendar: cal)
        XCTAssertEqual(h.last?.balance, 600)
        XCTAssertEqual(h[h.count - 2].balance, 500, "before the December charge you owed 100 less")
    }
}
