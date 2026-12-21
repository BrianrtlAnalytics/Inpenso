import XCTest
@testable import Inpenso

final class LogicTests: XCTestCase {
    func testZeroDecimalCurrencyInput() {
        for currency in ["IDR", "JPY"] {
            let input = AmountInput(fractionDigits: currencyFractionDigits(for: currency), locale: Locale(identifier: "id_ID"))
            XCTAssertEqual(input.fractionDigits, 0, currency)
            XCTAssertEqual(input.value(of: input.updating("", with: "125.000")), 125_000, currency)
            XCTAssertEqual(input.updating("", with: "000125000"), "125000", currency)
            let typed = input.updating("12500", with: "12.5000")
            XCTAssertEqual(input.display(typed), "125.000", currency)
            XCTAssertNil(input.value(of: input.updating("", with: "-125.000")), currency)
        }
    }

    func testUSDInputKeepsTwoDecimalPlaces() {
        let input = AmountInput(fractionDigits: currencyFractionDigits(for: "USD"), locale: Locale(identifier: "en_US"))
        XCTAssertEqual(input.fractionDigits, 2)
        let pasted = input.updating("", with: "$1,234.567")
        XCTAssertEqual(pasted, "1234.56")
        XCTAssertEqual(input.value(of: pasted), 1_234.56)
        XCTAssertEqual(input.display(pasted), "1,234.56")
    }

    func testBudgetCarriesForwardAcrossYears() {
        let budgets: [String: Double] = ["09-2024": 100, "12-2024": 250, "03-2025": 300]
        XCTAssertEqual(StorageService.effectiveBudget(month: 1, year: 2_025, in: budgets), 250)
        XCTAssertEqual(StorageService.effectiveBudget(month: 3, year: 2_025, in: budgets), 300)
        XCTAssertEqual(StorageService.effectiveBudget(month: 8, year: 2_024, in: budgets), 0)
    }

    func testMonthlyOccurrencesClampShortMonthsAndHonorSkips() {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_024, 1, 15, hour: 13), day: 31)
        rule.skippedMonths = ["2024-03"]
        let now = TestFixtures.date(2_024, 4, 29)
        let occurrences = RecurringService.dueOccurrences(rules: [rule], postedIDs: [], now: now, calendar: TestFixtures.calendar)
        XCTAssertEqual(occurrences.map(\.monthKey), ["2024-01", "2024-02"])
        XCTAssertEqual(occurrences.map(\.dueDate), [TestFixtures.date(2_024, 1, 31), TestFixtures.date(2_024, 2, 29)])
        let remaining = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: Set(occurrences.prefix(1).map(\.id)), now: now, calendar: TestFixtures.calendar
        )
        XCTAssertEqual(remaining.map(\.id), Array(occurrences.dropFirst().map(\.id)))
        XCTAssertEqual(Set(occurrences.map(\.id)).count, 2)
    }

    func testDayOneNormalizesToMidnight() {
        let rule = TestFixtures.rule(startDate: TestFixtures.date(2_025, 1, 1, hour: 13), day: 1)
        let occurrences = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: TestFixtures.date(2_025, 2, 1), calendar: TestFixtures.calendar
        )
        XCTAssertEqual(occurrences.map(\.dueDate), [TestFixtures.date(2_025, 1, 1), TestFixtures.date(2_025, 2, 1)])
    }

    func testBiweeklyPaydaysCrossMonthAndYearWithoutCollisions() {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_025, 12, 19, hour: 13), day: 19)
        rule.frequency = .biweekly
        let now = TestFixtures.date(2_026, 1, 31)
        let occurrences = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: now, calendar: TestFixtures.calendar
        )
        XCTAssertEqual(occurrences.map(\.monthKey), ["2025-12-19", "2026-01-02", "2026-01-16", "2026-01-30"])
        XCTAssertEqual(Set(occurrences.map(\.id)).count, 4)
        rule.skippedMonths.insert("2026-01-16")
        let remaining = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [occurrences[0].id, occurrences[1].id], now: now, calendar: TestFixtures.calendar
        )
        XCTAssertEqual(remaining.map(\.id), [occurrences[3].id])
    }

    func testWeeklyAndCustomSchedulesUseCalendarDays() {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_026, 1, 1), day: 1)
        rule.frequency = .weekly
        let now = TestFixtures.date(2_026, 1, 25)
        let weekly = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: now, calendar: TestFixtures.calendar
        )
        XCTAssertEqual(weekly.map(\.monthKey), ["2026-01-01", "2026-01-08", "2026-01-15", "2026-01-22"])
        rule.frequency = .custom
        rule.customIntervalDays = 10
        let custom = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: now, calendar: TestFixtures.calendar
        )
        XCTAssertEqual(custom.map(\.monthKey), ["2026-01-01", "2026-01-11", "2026-01-21"])
    }

    func testSemimonthlyClampsWithoutDroppingASecondPayday() {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_026, 1, 1), day: 30)
        rule.frequency = .semimonthly
        rule.secondDayOfMonth = 31
        let occurrences = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: TestFixtures.date(2_026, 2, 28), calendar: TestFixtures.calendar
        )
        XCTAssertEqual(occurrences.map(\.monthKey), ["2026-01-30", "2026-01-31", "2026-02-27", "2026-02-28"])
    }

    func testYearlyLeapDayClampsInNonLeapYear() {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_024, 2, 29), day: 29)
        rule.frequency = .yearly
        let occurrences = RecurringService.dueOccurrences(
            rules: [rule], postedIDs: [], now: TestFixtures.date(2_025, 2, 28), calendar: TestFixtures.calendar
        )
        XCTAssertEqual(occurrences.map(\.monthKey), ["2024-02-29", "2025-02-28"])
    }

    func testLegacyRuleDecodesAsMonthlyAndKeepsExistingID() throws {
        let rule = TestFixtures.rule(startDate: TestFixtures.date(2_026, 1, 1), day: 15)
        let saved = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(RecurringRule.self, from: saved)
        XCTAssertNil(decoded.frequency)
        XCTAssertEqual(decoded.scheduleFrequency, .monthly)
        let existing = RecurringOccurrence.transactionID(ruleID: rule.id, monthKey: "2026-01")
        let occurrences = RecurringService.dueOccurrences(
            rules: [decoded], postedIDs: [existing], now: TestFixtures.date(2_026, 2, 15), calendar: TestFixtures.calendar
        )
        XCTAssertEqual(occurrences.map(\.monthKey), ["2026-02"])
    }

    func testNewRecurringRulesRoundTrip() throws {
        var rule = TestFixtures.rule(startDate: TestFixtures.date(2_026, 1, 1), day: 1)
        rule.frequency = .biweekly
        rule.skippedMonths = ["2026-01-15"]
        XCTAssertEqual(try JSONDecoder().decode(RecurringRule.self, from: JSONEncoder().encode(rule)), rule)
    }

    func testPrepareForWriteReplacesStaleFeeRows() throws {
        var ledger = TestFixtures.ledger()
        var transfer = TestFixtures.transfer(in: ledger)
        let feeID = UUID()
        transfer.feeExpenseID = feeID
        ledger.transfers = [transfer]
        let stale = Expense(id: feeID, title: "Stale", price: 1, date: transfer.date, category: .others)
        let ordinary = Expense(title: "Lunch", price: 20, date: transfer.date, category: .others, walletID: ledger.defaultWalletID)
        ledger.transactions = [stale, ordinary, stale]

        try ledger.prepareForWrite()
        try ledger.prepareForWrite()

        let expected = Expense(
            id: feeID, title: "Transfer fee", price: 2_500, date: transfer.date,
            category: .feesInterest, walletID: transfer.fromWalletID
        )
        XCTAssertEqual(ledger.transactions, [ordinary, expected])
    }

    func testPrepareForWriteRejectsInvalidTransfers() {
        var ledger = TestFixtures.ledger()
        var transfer = TestFixtures.transfer(in: ledger)
        transfer.feeExpenseID = UUID()
        var sameWallet = transfer
        sameWallet.toWalletID = sameWallet.fromWalletID
        var missingWallet = transfer
        missingWallet.toWalletID = UUID()
        var zeroAmount = transfer
        zeroAmount.amount = 0
        var negativeFee = transfer
        negativeFee.feeAmount = -1

        for invalid in [sameWallet, missingWallet, zeroAmount, negativeFee] {
            ledger.transfers = [invalid]
            XCTAssertThrowsError(try ledger.prepareForWrite()) { error in
                XCTAssertEqual(error as? WalletError, .invalidAmount)
            }
        }
    }
}
