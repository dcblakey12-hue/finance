import XCTest
import SwiftData
@testable import Finance

@MainActor
final class PlaidPendingTests: XCTestCase {
    private var context: ModelContext!
    private let acct = "plaid-chk"
    private var cal: Calendar { Calendar.current }
    private func date(_ s: String) -> Date { PlaidMapping.date(s)! }

    override func setUp() async throws {
        let schema = Schema([Account.self, TransactionRecord.self, Envelope.self, RecurringBill.self,
                             OFXProfile.self, CategoryRule.self, CustomCategory.self, SubscriptionMark.self])
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        context.insert(Account(name: "TD Bank", type: .checking, accountId: acct, bankName: "TD", balance: 1000))
        try context.save()
    }

    private func dto(_ id: String, _ amountOut: Double, _ day: String, _ name: String, pending: Bool = false, replaces: String? = nil) -> PlaidTransactionDTO {
        PlaidTransactionDTO(transaction_id: id, account_id: "chk", amount: amountOut, date: day, name: name, merchant_name: nil,
                            pending: pending, pending_transaction_id: replaces)
    }
    private func sync(added: [PlaidTransactionDTO] = [], modified: [PlaidTransactionDTO] = [], removed: [String] = []) -> PlaidSyncReport {
        var r = PlaidSyncReport(institution: "TD", date: Date())
        PlaidSync.apply(added: added, modified: modified, removed: removed, map: ["chk": acct], accountNames: [acct: "TD Bank"],
                        institution: "TD", report: &r, in: context)
        try? context.save()
        return r
    }
    private func records() -> [TransactionRecord] { (try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? [] }
    private func typeIn(_ name: String, _ amount: Double, _ day: String) -> TransactionRecord {
        let a = try! context.fetch(FetchDescriptor<Account>()).first!
        return ManualTransactionService.add(to: a, date: date(day), name: name, amount: amount, in: context)
    }

    func testPendingIsKeptOutOfTheBalanceAndBecomesThePostedOne() {
        let r1 = sync(added: [dto("p1", 42.10, "2026-11-12", "CORNER CAFE", pending: true)])
        XCTAssertEqual(r1.pending.count, 1)
        let pending = records().first!
        XCTAssertTrue(pending.isPending)
        XCTAssertFalse(pending.isOutstanding, "pending isn't counted as an outstanding entry")
        XCTAssertFalse(pending.isReconciled)
        pending.category = "Dining"   // you categorise it while it's pending

        let r2 = sync(added: [dto("x1", 45.60, "2026-11-13", "CORNER CAFE", replaces: "p1")], removed: ["p1"])
        XCTAssertEqual(r2.pendingPosted.count, 1)
        XCTAssertTrue(r2.added.isEmpty)
        let all = records()
        XCTAssertEqual(all.count, 1, "the pending one turned into the posted one, not a second row")
        XCTAssertEqual(all[0].fitid, "plaid-x1")
        XCTAssertFalse(all[0].isPending)
        XCTAssertEqual(all[0].amount, -45.60, "final amount with the tip")
        XCTAssertEqual(all[0].category, "Dining", "your category is kept")
    }

    func testPendingMatchesYourEntryThenThePostedOneReconcilesIt() {
        let mine = typeIn("Affirm", -223.91, "2026-11-11")
        let r1 = sync(added: [dto("p2", 223.91, "2026-11-12", "AFFIRM INC", pending: true)])
        XCTAssertEqual(r1.pendingMatchedToYours.count, 1)
        XCTAssertEqual(records().count, 1, "no second row for the pending one")
        XCTAssertEqual(mine.bankPendingId, "p2")
        XCTAssertTrue(mine.isOutstanding, "still outstanding until the bank posts it")

        let r2 = sync(added: [dto("x2", 223.91, "2026-11-14", "AFFIRM INC", replaces: "p2")], removed: ["p2"])
        XCTAssertEqual(r2.matchedToYours.count, 1)
        let all = records()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].fitid, "plaid-x2")
        XCTAssertTrue(all[0].isReconciled)
    }

    func testPostedAmountDifferentFromYourEntryStillReplacesItViaThePendingLink() {
        _ = typeIn("Dinner", -60, "2026-11-11")
        _ = sync(added: [dto("p3", 60, "2026-11-11", "BISTRO", pending: true)])
        let r = sync(added: [dto("x3", 72, "2026-11-13", "BISTRO", replaces: "p3")], removed: ["p3"])
        XCTAssertEqual(r.matchedToYours.count, 1)
        XCTAssertTrue(r.matchedToYours[0].note?.contains("Dinner") == true)
        XCTAssertEqual(records().map(\.amount), [-72])
    }

    func testPendingThatDropsOffFreesYourEntry() {
        let mine = typeIn("Hold", -50, "2026-11-11")
        _ = sync(added: [dto("p4", 50, "2026-11-11", "HOTEL HOLD", pending: true)])
        let r = sync(removed: ["p4"])
        XCTAssertNil(mine.bankPendingId)
        XCTAssertTrue(r.removed.isEmpty, "nothing of yours was removed")
        XCTAssertEqual(records().count, 1)
    }

    func testPostedMatchesYourEntryWithoutAPendingStep() {
        _ = typeIn("Plumber", -600, "2026-11-12")
        let r = sync(added: [dto("x5", 600, "2026-11-13", "JOE PLUMBING")])
        XCTAssertEqual(r.matchedToYours.count, 1)
        XCTAssertTrue(r.added.isEmpty)
        XCTAssertTrue(records().allSatisfy(\.isReconciled))
        XCTAssertTrue(r.summary.contains("1 matched to entries you typed in"))
    }

    func testReportsAreKeptPerBank() {
        let d = UserDefaults(suiteName: "plaid-report-\(UUID().uuidString)")!
        PlaidSyncReport.save(PlaidSyncReport(institution: "TD", date: Date(timeIntervalSince1970: 1)), d)
        PlaidSyncReport.save(PlaidSyncReport(institution: "Chase", date: Date(timeIntervalSince1970: 2)), d)
        PlaidSyncReport.save(PlaidSyncReport(institution: "TD", date: Date(timeIntervalSince1970: 3)), d)
        XCTAssertEqual(PlaidSyncReport.all(d).map(\.institution), ["TD", "Chase"])
    }
}

/// A card reissued with a new number: the new card carries on in the old card's account.
@MainActor
final class PlaidCardReplacementTests: XCTestCase {
    private func card(_ id: String, _ name: String = "Sapphire", mask: String?, subtype: String = "credit card") -> PlaidAccountInfo {
        PlaidAccountInfo(accountId: id, name: name, mask: mask, type: "credit", subtype: subtype, current: 100)
    }

    func testNewCardReplacesTheOnlyOldCardOfItsKind() {
        let checking = PlaidAccountInfo(accountId: "chk", name: "Checking", mask: "0001", type: "depository", subtype: "checking", current: 5)
        let m = PlaidMapping.replacements(fresh: [card("new", mask: "9999")], gone: [checking, card("old", mask: "1234")])
        XCTAssertEqual(m, ["new": "old"])
    }

    func testSameNamePicksBetweenSeveralOldCards() {
        let m = PlaidMapping.replacements(fresh: [card("new", "Freedom", mask: "9999")],
                                          gone: [card("a", "Sapphire", mask: "1111"), card("b", "Freedom", mask: "2222")])
        XCTAssertEqual(m, ["new": "b"])
    }

    func testAmbiguousCardsAreLeftForYou() {
        let gone = [card("a", "Sapphire", mask: "1111"), card("b", "Freedom", mask: "2222")]
        XCTAssertTrue(PlaidMapping.replacements(fresh: [card("new", "Ink", mask: "9999")], gone: gone).isEmpty)
        let two = PlaidMapping.replacements(fresh: [card("n1", "Ink", mask: "1"), card("n2", "Other", mask: "2")],
                                            gone: [card("a", "Sapphire", mask: "1111")])
        XCTAssertTrue(two.isEmpty, "two new cards for one old one: don't guess")
    }

    func testDifferentKindIsNotAReplacement() {
        let savings = PlaidAccountInfo(accountId: "new", name: "Savings", mask: "9", type: "depository", subtype: "savings", current: 1)
        XCTAssertTrue(PlaidMapping.replacements(fresh: [savings], gone: [card("old", mask: "1234")]).isEmpty)
    }

    func testLabelGetsTheNewLastFour() {
        XCTAssertEqual(PlaidMapping.renamed("Chase Sapphire ••1234", mask: "1234", to: "9999"), "Chase Sapphire ••9999")
        XCTAssertNil(PlaidMapping.renamed("My Card", mask: "1234", to: "9999"), "a name you chose is left alone")
        XCTAssertNil(PlaidMapping.renamed("Chase Sapphire ••1234", mask: "1234", to: "1234"))
    }

    func testStoppedAccountAsksForAReconnect() {
        let p = PlaidProblem(error: "Chase stopped sending this account to Plaid (\(PlaidProblem.accountNotReported))")
        XCTAssertEqual(p.fix, .reconnect)
    }

    func testOldItemsWithoutRetiredAccountsStillDecode() throws {
        let json = #"[{"itemId":"i","institution":"Chase","accountMap":{},"accounts":[]}]"#.data(using: .utf8)!
        let items = try JSONDecoder().decode([PlaidItem].self, from: json)
        XCTAssertNil(items[0].retiredAccounts)
    }

    func testReplacementCardDoesNotRepeatTheOldCardsTransactions() throws {
        let schema = Schema([Account.self, TransactionRecord.self, Envelope.self, RecurringBill.self,
                             OFXProfile.self, CategoryRule.self, CustomCategory.self, SubscriptionMark.self])
        let context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        context.insert(Account(name: "Chase Sapphire ••1234", type: .creditCard, accountId: "plaid-old", bankName: "Chase", balance: -50))
        context.insert(TransactionRecord(fitid: "plaid-t1", accountId: "plaid-old", accountName: "Chase Sapphire ••1234",
                                         date: PlaidMapping.date("2026-12-20")!, name: "GROCER", amount: -42, type: .debit))
        try context.save()
        let resent = PlaidTransactionDTO(transaction_id: "t1-new", account_id: "new", amount: 42, date: "2026-12-20", name: "GROCER",
                                         merchant_name: nil, pending: false)
        let fresh = PlaidTransactionDTO(transaction_id: "t2", account_id: "new", amount: 10, date: "2026-12-26", name: "CAFE",
                                        merchant_name: nil, pending: false)
        var r = PlaidSyncReport(institution: "Chase", date: Date())
        PlaidSync.apply(added: [resent, fresh], modified: [], removed: [], map: ["new": "plaid-old"],
                        accountNames: ["plaid-old": "Chase Sapphire ••1234"], institution: "Chase", creditAccounts: ["new"],
                        replacedTargets: ["plaid-old"], report: &r, in: context)
        try context.save()
        let all = try context.fetch(FetchDescriptor<TransactionRecord>())
        XCTAssertEqual(all.count, 2, "the resent transaction is matched to the old card's copy")
        XCTAssertTrue(all.allSatisfy { $0.accountId == "plaid-old" })
        XCTAssertEqual(r.added.count, 1)
    }

    func testPointingANewAccountAtYoursMovesItsTransactions() throws {
        let schema = Schema([Account.self, TransactionRecord.self, Envelope.self, RecurringBill.self,
                             OFXProfile.self, CategoryRule.self, CustomCategory.self, SubscriptionMark.self])
        let context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        context.insert(Account(name: "Old Card", type: .creditCard, accountId: "plaid-old", bankName: "Chase", balance: -50))
        context.insert(Account(name: "Chase Sapphire ••9999", type: .creditCard, accountId: "plaid-new", bankName: "Chase", balance: -10))
        context.insert(TransactionRecord(fitid: "plaid-t2", accountId: "plaid-new", accountName: "Chase Sapphire ••9999",
                                         date: Date(), name: "CAFE", amount: -10, type: .debit))
        try context.save()
        let items = [PlaidItem(itemId: "i", institution: "Chase", accountMap: ["old": "plaid-old", "new": "plaid-old"])]
        XCTAssertEqual(PlaidSync.mergeAutoAccount("plaid-new", into: "plaid-old", items: items, in: context), 1)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        XCTAssertEqual(accounts.map(\.accountId), ["plaid-old"], "the empty account is gone, so its balance isn't counted twice")
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).first?.accountId, "plaid-old")
    }
}

@MainActor
final class AccountMergeTests: XCTestCase {
    func testMergeMovesHistoryAndKeepsTheDestinationBalance() throws {
        let schema = Schema([Account.self, TransactionRecord.self, Envelope.self, RecurringBill.self,
                             OFXProfile.self, CategoryRule.self, CustomCategory.self, SubscriptionMark.self])
        let context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let old = Account(name: "Old Card", type: .creditCard, accountId: "plaid-old", bankName: "Chase", balance: 120)
        let new = Account(name: "Chase Card ••9999", type: .creditCard, accountId: "plaid-new", bankName: "Chase", balance: -340)
        context.insert(old); context.insert(new)
        context.insert(TransactionRecord(fitid: "plaid-a", accountId: "plaid-old", accountName: "Old Card",
                                         date: Date(), name: "GROCER", amount: -20, type: .debit))
        try context.save()
        XCTAssertEqual(PlaidSync.merge(old, into: new, in: context), 1)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        XCTAssertEqual(accounts.map(\.accountId), ["plaid-new"])
        XCTAssertEqual(accounts[0].balance, -340, "the account the bank feeds keeps its balance")
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).first?.accountId, "plaid-new")
    }

    func testMergingTheNewCardIntoTheOldOneTakesTheNewCardsBalance() throws {
        let schema = Schema([Account.self, TransactionRecord.self, Envelope.self, RecurringBill.self,
                             OFXProfile.self, CategoryRule.self, CustomCategory.self, SubscriptionMark.self])
        let context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let old = Account(name: "Old Card", type: .creditCard, accountId: "plaid-old", bankName: "Chase", balance: 120)
        old.plaidLastSync = Date(timeIntervalSinceNow: -40 * 86400)
        let new = Account(name: "Chase Card ••9999", type: .creditCard, accountId: "plaid-new", bankName: "Chase", balance: -340)
        new.plaidLastSync = Date()
        context.insert(old); context.insert(new)
        try context.save()
        PlaidSync.merge(new, into: old, in: context)
        let kept = try context.fetch(FetchDescriptor<Account>())
        XCTAssertEqual(kept.map(\.name), ["Old Card"])
        XCTAssertEqual(kept[0].balance, -340, "the bank updated the new card last, so its balance wins")
    }
}

final class PlaidStaleFixTests: XCTestCase {
    func testStaleAccountOffersReconnect() {
        XCTAssertEqual(PlaidProblem.stale.fix, .reconnect)
    }
}
