import XCTest
@testable import Inpenso

final class DebtServiceTests: XCTestCase {
    private let calendar = TestFixtures.calendar

    private func makeLedger() -> (WalletLedger, Wallet, Wallet) {
        let bank = Wallet(name: "Checking", kind: .bank, iconName: "building.columns", colorHex: "#0A84FF", openingBalance: 10_000)
        let profile = DebtProfile(kind: .creditCard, annualAPR: 36.5, minimumPayment: 50, originalBalance: 1_000,
            interestMode: .review, interestStartDate: TestFixtures.date(2_026, 1, 1), assumePurchaseGrace: false)
        let card = Wallet(name: "Card", kind: .credit, iconName: "creditcard", colorHex: "#0A84FF",
            openingBalance: -1_000, openingDate: TestFixtures.date(2_026, 1, 1), statementDay: 31, dueDay: 25,
            debtProfile: profile)
        return (WalletLedger(wallets: [bank, card], defaultWalletID: bank.id, transactions: [], transfers: [], currency: "USD"), bank, card)
    }

    func testInterestReflectsDateOfPayment() throws {
        var (ledger, bank, card) = makeLedger()
        ledger.transfers = [Transfer(fromWalletID: bank.id, toWalletID: card.id, amount: 300, date: TestFixtures.date(2_026, 1, 16))]
        let close = TestFixtures.date(2_026, 1, 31)
        XCTAssertNil(DebtService.nextEstimate(for: card, in: ledger, now: close, calendar: calendar))
        let estimate = try XCTUnwrap(DebtService.nextEstimate(for: card, in: ledger, now: TestFixtures.date(2_026, 2, 1), calendar: calendar))
        XCTAssertEqual(estimate.days, 31)
        XCTAssertEqual(estimate.amount, 26.20, accuracy: 0.001)
        XCTAssertEqual(estimate.cycle, "2026-01")
    }

    func testInterestReconciliationIsIdempotentAndZeroConfirmsCycle() throws {
        var (ledger, _, card) = makeLedger()
        let closing = TestFixtures.date(2_026, 1, 31)
        let now = TestFixtures.date(2_026, 2, 1)
        try DebtService.recordInterest(in: &ledger, walletID: card.id, cycle: "2026-01", date: closing, amount: 31, estimated: true, calendar: calendar, now: now)
        try DebtService.recordInterest(in: &ledger, walletID: card.id, cycle: "2026-01", date: closing, amount: 25.5, estimated: false, calendar: calendar, now: now)
        XCTAssertEqual(ledger.transactions.count, 1)
        XCTAssertEqual(ledger.transactions.first?.interestEstimated, false)
        XCTAssertEqual(DebtService.actualInterest(in: ledger, walletID: card.id, estimates: false), 25.5)
        XCTAssertEqual(WalletService.balances(in: ledger, asOf: now)[card.id], -1_025.5)
        let updated = try XCTUnwrap(ledger.wallets.first(where: { $0.id == card.id }))
        XCTAssertNil(DebtService.nextEstimate(for: updated, in: ledger, now: now, calendar: calendar))
        try DebtService.recordInterest(in: &ledger, walletID: card.id, cycle: "2026-01", date: closing, amount: 0, estimated: false, calendar: calendar, now: now)
        XCTAssertTrue(ledger.transactions.isEmpty)
        let zero = try XCTUnwrap(ledger.wallets.first(where: { $0.id == card.id }))
        XCTAssertNil(DebtService.nextEstimate(for: zero, in: ledger, now: now, calendar: calendar))
    }

    func testGraceAssumptionWithPriorBalancePaidByDueDate() throws {
        var (ledger, bank, card) = makeLedger()
        card.openingDate = TestFixtures.date(2_025, 12, 1)
        card.debtProfile?.interestStartDate = TestFixtures.date(2_025, 12, 1)
        card.debtProfile?.assumePurchaseGrace = true
        card.debtProfile?.processedInterestCycles = ["2025-12"]
        ledger.wallets[1] = card
        ledger.transfers = [Transfer(fromWalletID: bank.id, toWalletID: card.id, amount: 1000, date: TestFixtures.date(2_026, 1, 10))]
        ledger.transactions = [Expense(title: "Purchase", price: 200, date: TestFixtures.date(2_026, 1, 15), category: .shopping, walletID: card.id)]
        let estimate = try XCTUnwrap(DebtService.nextEstimate(for: card, in: ledger, now: TestFixtures.date(2_026, 2, 1), calendar: calendar))
        XCTAssertTrue(estimate.graceAssumed)
        XCTAssertEqual(estimate.amount, 0)
    }

    func testPaymentMethodSpendingFollowsLinkedPurchase() throws {
        let (_, bank, card) = makeLedger()
        let purchase = Expense(title: "Card purchase", price: 100, date: TestFixtures.date(2_026, 1, 5), category: .shopping, walletID: card.id)
        let refund = Expense(title: "Refund", price: 20, date: TestFixtures.date(2_026, 2, 1), category: .shopping,
            type: .refund, walletID: bank.id, refundOfID: purchase.id)
        let debit = Expense(title: "Debit purchase", price: 50, date: TestFixtures.date(2_026, 1, 2), category: .food, walletID: bank.id)
        let income = Expense(title: "Salary", price: 2_000, date: TestFixtures.date(2_026, 1, 1), category: .others, type: .income, walletID: bank.id)
        let result = DebtService.spendingBreakdown(expenses: [purchase, refund, debit, income], wallets: [bank, card], month: 1, year: 2_026, calendar: calendar)
        XCTAssertEqual(result.methods.first(where: { $0.method == .credit })?.amount, 80)
        XCTAssertEqual(result.methods.first(where: { $0.method == .bank })?.amount, 50)
    }

    func testPayoffComparisonAndRollingMinimums() throws {
        let a = DebtPayoffInput(id: UUID(), name: "Small", balance: 1_000, apr: 10, minimum: 100)
        let b = DebtPayoffInput(id: UUID(), name: "High APR", balance: 2_000, apr: 30, minimum: 100)
        let snowball = try XCTUnwrap(DebtService.payoff([a, b], extra: 200, method: .snowball))
        let avalanche = try XCTUnwrap(DebtService.payoff([a, b], extra: 200, method: .avalanche))
        XCTAssertEqual(snowball.items.map(\.id), [a.id, b.id])
        XCTAssertEqual(avalanche.items.map(\.id), [b.id, a.id])
        XCTAssertEqual(snowball.items.first?.firstPayment, 300)
        XCTAssertEqual(avalanche.items.first?.firstPayment, 300)
        XCTAssertEqual(snowball.monthlyBudget, 400)
        XCTAssertNotNil(snowball.months)
        XCTAssertNotNil(avalanche.months)
        XCTAssertLessThan(avalanche.interest, snowball.interest)
        XCTAssertEqual(avalanche.remaining, 0)
    }

    func testZeroAPRAndNonAmortizingDebt() throws {
        let zero = DebtPayoffInput(id: UUID(), name: "Zero", balance: 1_200, apr: 0, minimum: 100)
        let result = try XCTUnwrap(DebtService.payoff([zero], extra: 0, method: .snowball))
        XCTAssertEqual(result.months, 12)
        XCTAssertEqual(result.interest, 0)
        let high = DebtPayoffInput(id: UUID(), name: "High", balance: 1_000, apr: 36, minimum: 5)
        let capped = try XCTUnwrap(DebtService.payoff([high], extra: 0, method: .avalanche, maxMonths: 12))
        XCTAssertNil(capped.months)
        XCTAssertGreaterThan(capped.remaining, 1_000)
    }

    func testBackupProfileAndOldRecordsDecode() throws {
        let (ledger, bank, card) = makeLedger()
        let encoded = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(WalletLedger.self, from: encoded)
        XCTAssertEqual(restored.wallets, [bank, card])
        let legacy = try JSONEncoder().encode(bank)
        XCTAssertNil(try JSONDecoder().decode(Wallet.self, from: legacy).debtProfile)
        let expense = Expense(title: "Old purchase", price: 20, date: TestFixtures.date(2_026, 1, 1), category: .food)
        XCTAssertNil(try JSONDecoder().decode(Expense.self, from: JSONEncoder().encode(expense)).interestCycle)
    }
}
