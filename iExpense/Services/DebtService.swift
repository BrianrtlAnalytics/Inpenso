import Foundation

struct DebtInterestEstimate: Identifiable {
    let wallet: Wallet
    let cycle: String
    let closingDate: Date
    let firstDate: Date
    let averageDailyBalance: Double
    let days: Int
    let amount: Double
    let graceAssumed: Bool
    var id: String { "\(wallet.id.uuidString)|\(cycle)" }
}

enum PaymentMethod: String, CaseIterable, Identifiable {
    case credit, bank, cash, digital, loan, other
    var id: Self { self }
    var label: String {
        switch self {
        case .credit: return "Credit cards"
        case .bank: return "Debit / bank"
        case .cash: return "Cash"
        case .digital: return "E-wallets"
        case .loan: return "Other debt"
        case .other: return "Other / unknown"
        }
    }
    static func forWallet(_ wallet: Wallet?) -> Self {
        guard let wallet else { return .other }
        switch wallet.kind {
        case .credit: return (wallet.debtProfile?.kind ?? .creditCard) == .creditCard ? .credit : .loan
        case .bank: return .bank
        case .cash: return .cash
        case .eWallet: return .digital
        case .other: return .other
        }
    }
}

struct PaymentMethodTotal: Identifiable {
    let method: PaymentMethod
    let amount: Double
    var id: PaymentMethod { method }
}

struct WalletSpendingTotal: Identifiable {
    let id: UUID?
    let name: String
    let method: PaymentMethod
    let amount: Double
}

struct PaymentMethodBreakdown {
    let methods: [PaymentMethodTotal]
    let wallets: [WalletSpendingTotal]
}

enum DebtPayoffMethod: String, CaseIterable, Identifiable {
    case snowball, avalanche
    var id: Self { self }
    var label: String { self == .snowball ? "Snowball" : "Avalanche" }
}

struct DebtPayoffInput: Identifiable {
    let id: UUID
    let name: String
    let balance: Double
    let apr: Double
    let minimum: Double
}

struct DebtPayoffItem: Identifiable {
    let id: UUID
    let name: String
    let payoffMonths: Int?
    let firstPayment: Double
    let interest: Double
}

struct DebtPayoffResult {
    let items: [DebtPayoffItem]
    let months: Int?
    let interest: Double
    let monthlyBudget: Double
    let remaining: Double
    let balances: [BalancePoint]

    struct BalancePoint: Identifiable {
        let month: Int
        let balance: Double
        var id: Int { month }
    }
}

enum DebtService {
    static func money(_ amount: Double, digits: Int = 2) -> Double {
        guard amount.isFinite else { return 0 }
        let factor = pow(10.0, Double(min(4, max(0, digits))))
        return (amount * factor).rounded() / factor
    }

    static func cycleKey(for date: Date, calendar: Calendar = .current) -> String {
        RecurringService.monthKey(for: date, calendar: calendar)
    }

    static func chargeID(walletID: UUID, cycle: String) -> UUID {
        RecurringOccurrence.transactionID(ruleID: walletID, monthKey: "debt-interest|\(cycle)")
    }

    static func actualInterest(in ledger: WalletLedger, walletID: UUID, estimates: Bool? = nil) -> Double {
        ledger.transactions.filter { expense in
            expense.walletID == walletID && expense.type == .expense && expense.interestCycle != nil
                && (estimates.map { flag in (expense.interestEstimated == true) == flag } ?? true)
        }.reduce(0) { $0 + $1.price }
    }

    /// Credit-card purchase-rate estimate only; actual lender statements are authoritative.
    /// Never estimates future or incomplete closing days. Each wallet is reviewed oldest first
    /// so a previous month's posted charge contributes to subsequent daily balances.
    static func nextEstimate(for wallet: Wallet, in ledger: WalletLedger,
                             now: Date = .now, calendar: Calendar = .current) -> DebtInterestEstimate? {
        guard wallet.kind.isCredit, !wallet.isArchived,
              let profile = wallet.debtProfile, profile.kind == .creditCard,
              profile.interestMode != .off, let apr = profile.annualAPR,
              let start = profile.interestStartDate, profile.isValid,
              let oldest = calendar.date(byAdding: .month, value: -12, to: now),
              var month = calendar.dateInterval(of: .month, for: max(start, oldest))?.start
        else { return nil }
        let today = calendar.startOfDay(for: now)
        let statementDay = wallet.statementDay ?? 31
        let digits = currencyFractionDigits(for: ledger.currency)
        while month < today {
            guard let close = creditDate(day: statementDay, inMonthOf: month, calendar: calendar),
                  let nextMonth = calendar.date(byAdding: .month, value: 1, to: month),
                  let priorMonth = calendar.date(byAdding: .month, value: -1, to: month),
                  let priorClose = creditDate(day: statementDay, inMonthOf: priorMonth, calendar: calendar),
                  let cycleStart = calendar.date(byAdding: .day, value: 1, to: priorClose) else { return nil }
            let key = cycleKey(for: close, calendar: calendar)
            let first = max(cycleStart, calendar.startOfDay(for: start),
                            wallet.openingDate.map { calendar.startOfDay(for: $0) } ?? cycleStart)
            if close < today, close >= first, !profile.processedInterestCycles.contains(key),
               !ledger.transactions.contains(where: { $0.id == chargeID(walletID: wallet.id, cycle: key)
                   || ($0.walletID == wallet.id && $0.interestCycle == key) }) {
                let grace = profile.assumePurchaseGrace && assumesGrace(
                    wallet: wallet, priorClose: priorClose, currentClose: close,
                    trackingStart: start, ledger: ledger, calendar: calendar
                )
                var day = first
                var sum = 0.0
                var count = 0
                while day <= close {
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                    let balance = WalletService.balances(in: ledger, asOf: next.addingTimeInterval(-0.001))[wallet.id] ?? 0
                    sum += max(0, -balance)
                    count += 1
                    day = next
                }
                if count > 0 {
                    return DebtInterestEstimate(wallet: wallet, cycle: key, closingDate: close, firstDate: first,
                        averageDailyBalance: sum / Double(count), days: count,
                        amount: grace ? 0 : money(sum * apr / 100 / 365, digits: digits), graceAssumed: grace)
                }
            }
            month = nextMonth
        }
        return nil
    }

    /// Conservative approximation: assume purchase grace only if tracked history covers the
    /// prior statement, and that statement was paid in full by its next due date.
    private static func assumesGrace(wallet: Wallet, priorClose: Date, currentClose: Date,
                                     trackingStart: Date, ledger: WalletLedger, calendar: Calendar) -> Bool {
        guard calendar.startOfDay(for: trackingStart) <= priorClose,
              let dueDay = wallet.dueDay,
              let afterPrior = calendar.date(byAdding: .day, value: 1, to: priorClose),
              let nextMonth = calendar.date(byAdding: .month, value: 1, to: priorClose),
              let sameMonthDue = creditDate(day: dueDay, inMonthOf: priorClose, calendar: calendar),
              let followingDue = creditDate(day: dueDay, inMonthOf: nextMonth, calendar: calendar)
        else { return false }
        if let opened = wallet.openingDate, calendar.startOfDay(for: opened) > priorClose { return false }
        let due = sameMonthDue > priorClose ? sameMonthDue : followingDue
        guard due <= currentClose, let end = calendar.date(byAdding: .day, value: 1, to: due) else { return false }
        let owed = max(0, -(WalletService.balances(in: ledger, asOf: afterPrior.addingTimeInterval(-0.001))[wallet.id] ?? 0))
        if owed == 0 { return true }
        let payments = ledger.transfers.filter {
            $0.toWalletID == wallet.id && $0.date >= afterPrior && $0.date < end
        }.reduce(0.0) { $0 + $1.amount }
        let credits = ledger.transactions.filter {
            $0.walletID == wallet.id && $0.type.isInflow && $0.date >= afterPrior && $0.date < end
        }.reduce(0.0) { $0 + $1.price }
        return money(payments + credits, digits: currencyFractionDigits(for: ledger.currency)) >= money(owed, digits: currencyFractionDigits(for: ledger.currency))
    }

    /// Replaces a managed charge, never adds a duplicate for the same card + statement.
    /// A zero actual charge is a confirmed no-interest cycle, not a zero-amount expense.
    static func recordInterest(in ledger: inout WalletLedger, walletID: UUID, cycle: String,
                               date: Date, amount: Double, estimated: Bool,
                               calendar: Calendar = .current, now: Date = .now) throws {
        guard let i = ledger.wallets.firstIndex(where: { $0.id == walletID && $0.kind.isCredit }),
              amount.isFinite, amount >= 0, date <= now,
              ledger.wallets[i].openingDate.map({ $0 <= date }) ?? true,
              cycle == cycleKey(for: date, calendar: calendar) else { throw WalletError.invalidAmount }
        let id = chargeID(walletID: walletID, cycle: cycle)
        ledger.transactions.removeAll { $0.id == id || ($0.walletID == walletID && $0.interestCycle == cycle) }
        let value = money(amount, digits: currencyFractionDigits(for: ledger.currency))
        if value > 0 {
            ledger.transactions.append(Expense(id: id, title: estimated ? "Estimated Interest" : "Interest Charge",
                price: value, date: date, category: .feesInterest, type: .expense,
                notes: estimated ? "Estimated statement interest; reconcile with the lender's actual charge." : "Confirmed statement interest.",
                walletID: walletID, interestCycle: cycle, interestEstimated: estimated))
        }
        var profile = ledger.wallets[i].debtProfile ?? DebtProfile()
        profile.processedInterestCycles.insert(cycle)
        ledger.wallets[i].debtProfile = profile
    }

    static func recordInterest(walletID: UUID, cycle: String, date: Date, amount: Double, estimated: Bool) throws {
        try StorageService.updateLedger { ledger in
            try recordInterest(in: &ledger, walletID: walletID, cycle: cycle, date: date, amount: amount, estimated: estimated)
        }
        NotificationCenter.default.post(name: .inpensoDataDidChange, object: nil)
    }

    static func saveProfile(walletID: UUID, profile: DebtProfile, statementDay: Int?, dueDay: Int?) throws {
        guard profile.isValid else { throw WalletError.invalidAmount }
        try StorageService.updateLedger { ledger in
            guard let index = ledger.wallets.firstIndex(where: { $0.id == walletID && $0.kind.isCredit })
            else { throw WalletError.unknownWallet }
            var updated = profile
            updated.processedInterestCycles.formUnion(ledger.wallets[index].debtProfile?.processedInterestCycles ?? [])
            ledger.wallets[index].debtProfile = updated
            ledger.wallets[index].statementDay = statementDay
            ledger.wallets[index].dueDay = dueDay
        }
        NotificationCenter.default.post(name: .inpensoDataDidChange, object: nil)
    }

    /// Called when opening the app or returning to the foreground, never before opt-in.
    /// No background/internet scheduling is implied.
    @discardableResult
    static func autoPostDueInterest(now: Date = .now) throws -> Int {
        guard let current = StorageService.loadLedger(),
              current.wallets.contains(where: { $0.debtProfile?.interestMode == .automatic
                  && nextEstimate(for: $0, in: current, now: now) != nil }) else { return 0 }
        let count = try StorageService.updateLedger { ledger -> Int in
            var posted = 0
            let ids = ledger.wallets.filter { $0.debtProfile?.interestMode == .automatic }.map(\.id)
            for id in ids {
                for _ in 0..<13 {
                    guard let wallet = ledger.wallets.first(where: { $0.id == id }),
                          let estimate = nextEstimate(for: wallet, in: ledger, now: now) else { break }
                    try recordInterest(in: &ledger, walletID: id, cycle: estimate.cycle, date: estimate.closingDate,
                        amount: estimate.amount, estimated: true, now: now)
                    posted += 1
                }
            }
            return posted
        }
        if count > 0 { NotificationCenter.default.post(name: .inpensoDataDidChange, object: nil) }
        return count
    }

    /// Linked refunds reduce spending on the purchase's wallet and month; transfers are never purchases.
    static func spendingBreakdown(expenses: [Expense], wallets: [Wallet], month: Int, year: Int,
                                  calendar: Calendar = .current) -> PaymentMethodBreakdown {
        let byID = Dictionary(wallets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let purchases = Dictionary(expenses.filter { $0.type == .expense }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var totals: [UUID?: Double] = [:]
        for entry in expenses where entry.type != .income {
            let linked = entry.type == .refund ? entry.refundOfID.flatMap { purchases[$0] } : nil
            let date = linked?.date ?? entry.date
            guard calendar.component(.month, from: date) == month,
                  calendar.component(.year, from: date) == year else { continue }
            let walletID = linked?.walletID ?? entry.walletID
            totals[walletID, default: 0] += entry.type == .refund ? -entry.price : entry.price
        }
        let rows = totals.map { id, amount -> WalletSpendingTotal in
            let wallet = id.flatMap { byID[$0] }
            return WalletSpendingTotal(id: id, name: wallet?.name ?? "Unknown wallet",
                                      method: PaymentMethod.forWallet(wallet), amount: amount)
        }.sorted { $0.amount > $1.amount }
        let methods = PaymentMethod.allCases.map { method in
            PaymentMethodTotal(method: method, amount: rows.filter { $0.method == method }.reduce(0) { $0 + $1.amount })
        }
        return PaymentMethodBreakdown(methods: methods, wallets: rows)
    }

    /// Fixed monthly budget: minimums first, extra to the target. Closed debts release their
    /// minimum into the same budget. Scope is 50 years; no new purchases or fees are assumed.
    static func payoff(_ input: [DebtPayoffInput], extra: Double, method: DebtPayoffMethod,
                       digits: Int = 2, maxMonths: Int = 600) -> DebtPayoffResult? {
        guard extra.isFinite, extra >= 0, (1...600).contains(maxMonths),
              input.allSatisfy({ $0.balance.isFinite && $0.balance >= 0 && $0.apr.isFinite && (0...1000).contains($0.apr) && $0.minimum.isFinite && $0.minimum >= 0 }),
              Set(input.map(\.id)).count == input.count else { return nil }
        let active = input.filter { money($0.balance, digits: digits) > 0 }.sorted {
            switch method {
            case .snowball:
                if $0.balance != $1.balance { return $0.balance < $1.balance }
                if $0.apr != $1.apr { return $0.apr > $1.apr }
            case .avalanche:
                if $0.apr != $1.apr { return $0.apr > $1.apr }
                if $0.balance != $1.balance { return $0.balance < $1.balance }
            }
            return $0.id.uuidString < $1.id.uuidString
        }
        let budget = money(active.reduce(extra) { $0 + $1.minimum }, digits: digits)
        guard budget.isFinite, budget > 0 || active.isEmpty else { return nil }
        var balances = active.map { money($0.balance, digits: digits) }
        var interest = Array(repeating: 0.0, count: active.count)
        var firstPayments = interest
        var paidMonths = Array<Int?>(repeating: nil, count: active.count)
        var chart = [DebtPayoffResult.BalancePoint(month: 0, balance: balances.reduce(0, +))]
        var finishedMonth: Int? = active.isEmpty ? 0 : nil
        if !active.isEmpty {
            for month in 1...maxMonths {
                var available = budget
                var payments = Array(repeating: 0.0, count: active.count)
                for i in active.indices where balances[i] > 0 {
                    let charge = money(balances[i] * active[i].apr / 1200, digits: digits)
                    interest[i] += charge
                    balances[i] += charge
                    let minimum = min(available, balances[i], money(active[i].minimum, digits: digits))
                    payments[i] += minimum
                    balances[i] = money(balances[i] - minimum, digits: digits)
                    available = money(available - minimum, digits: digits)
                }
                for i in active.indices where balances[i] > 0 && available > 0 {
                    let amount = min(available, balances[i])
                    payments[i] += amount
                    balances[i] = money(balances[i] - amount, digits: digits)
                    available = money(available - amount, digits: digits)
                }
                if month == 1 { firstPayments = payments }
                for i in active.indices where balances[i] <= 0 && paidMonths[i] == nil {
                    paidMonths[i] = month
                }
                let remaining = balances.reduce(0, +)
                chart.append(.init(month: month, balance: remaining))
                if remaining <= 0 { finishedMonth = month; break }
                if !remaining.isFinite || remaining > 1.0e15 { break }
            }
        }
        return DebtPayoffResult(items: active.indices.map {
            DebtPayoffItem(id: active[$0].id, name: active[$0].name, payoffMonths: paidMonths[$0],
                           firstPayment: firstPayments[$0], interest: interest[$0])
        }, months: finishedMonth, interest: interest.reduce(0, +), monthlyBudget: budget,
           remaining: balances.reduce(0, +), balances: chart)
    }
}
