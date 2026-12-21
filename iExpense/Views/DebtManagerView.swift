import SwiftUI
import Charts

private struct InterestDraft: Identifiable {
    let wallet: Wallet
    let date: Date
    let amount: Double?
    let cycle: String?
    let estimated: Bool
    var id: String { "\(wallet.id.uuidString)|\(cycle ?? "manual")" }
}

struct DebtManagerView: View {
    @ObservedObject var walletsViewModel: WalletsViewModel
    @ObservedObject var expenseViewModel: ExpenseViewModel
    @EnvironmentObject private var settingsViewModel: SettingsViewModel
    @Environment(\.locale) private var locale
    @State private var ledger: WalletLedger?
    @State private var editingWallet: Wallet?
    @State private var addingWallet: Wallet?
    @State private var interestDraft: InterestDraft?
    @State private var errorMessage: String?
    @AppStorage("debtPayoffMethod") private var methodRaw = DebtPayoffMethod.snowball.rawValue
    @AppStorage("debtExtraPayment") private var extraText = "0"

    private var currency: String { settingsViewModel.selectedCurrency }
    private var amountInput: AmountInput { AmountInput(fractionDigits: currencyFractionDigits(for: currency), locale: locale) }
    private var debts: [Wallet] { walletsViewModel.wallets.filter { $0.kind.isCredit } }
    private var outstanding: [Wallet] { debts.filter { walletsViewModel.owed(for: $0) > 0 } }
    private var totalOwed: Double { outstanding.reduce(0) { $0 + walletsViewModel.owed(for: $1) } }
    private var minimumTotal: Double { outstanding.reduce(0) { $0 + ($1.debtProfile?.minimumPayment ?? 0) } }
    private var confirmedInterest: Double {
        guard let ledger else { return 0 }
        return debts.reduce(0) { $0 + DebtService.actualInterest(in: ledger, walletID: $1.id, estimates: false) }
    }
    private var estimatedInterest: Double {
        guard let ledger else { return 0 }
        return debts.reduce(0) { $0 + DebtService.actualInterest(in: ledger, walletID: $1.id, estimates: true) }
    }
    private var method: DebtPayoffMethod { DebtPayoffMethod(rawValue: methodRaw) ?? .snowball }
    private var estimates: [DebtInterestEstimate] {
        guard let ledger else { return [] }
        return debts.compactMap { DebtService.nextEstimate(for: $0, in: ledger) }
            .sorted { $0.closingDate < $1.closingDate }
    }
    private var recentInterest: [Expense] {
        (ledger?.transactions ?? []).filter { $0.interestCycle != nil }.sorted { $0.date > $1.date }
    }
    private var missingProfiles: [Wallet] {
        outstanding.filter { $0.debtProfile?.annualAPR == nil || $0.debtProfile?.minimumPayment == nil }
    }
    private var plannerInputs: [DebtPayoffInput] {
        outstanding.compactMap { wallet in
            guard let profile = wallet.debtProfile, let apr = profile.annualAPR, let min = profile.minimumPayment else { return nil }
            return DebtPayoffInput(id: wallet.id, name: wallet.name, balance: walletsViewModel.owed(for: wallet),
                                  apr: apr, minimum: min)
        }
    }
    private var principalBaseline: Double {
        debts.reduce(0) { total, wallet in
            total + max(wallet.debtProfile?.originalBalance ?? max(0, -wallet.openingBalance), walletsViewModel.owed(for: wallet))
        }
    }
    private func projection(_ method: DebtPayoffMethod) -> DebtPayoffResult? {
        guard missingProfiles.isEmpty, let extra = amountInput.value(of: extraText) else { return nil }
        return DebtService.payoff(plannerInputs, extra: extra, method: method, digits: amountInput.fractionDigits)
    }

    var body: some View {
        List {
            overview
            Section {
                if debts.isEmpty {
                    Text("Create a credit card or loan to track what you owe.")
                        .foregroundStyle(.secondary)
                }
                ForEach(debts) { wallet in
                    debtRow(wallet)
                }
                Button {
                    addingWallet = Wallet(name: "", kind: .credit, iconName: WalletKind.credit.defaultIconName,
                        colorHex: "#0A84FF", openingDate: Calendar.current.startOfDay(for: .now),
                        sortOrder: (walletsViewModel.wallets.map(\.sortOrder).max() ?? 0) + 1)
                } label: { Label("Add Debt", systemImage: "plus.circle") }
            } header: { Text("Accounts") }
            planner
            interestSection
        }
        .navigationTitle("Debt Manager")
        .sheet(item: $editingWallet) { wallet in
            DebtSettingsEditor(wallet: wallet, owed: walletsViewModel.owed(for: wallet))
        }
        .sheet(item: $addingWallet) { wallet in
            WalletEditor(wallet: wallet, isNew: true, onSave: { wallet in
                try walletsViewModel.save(wallet)
                refresh()
            })
        }
        .sheet(item: $interestDraft) { draft in
            DebtInterestEditor(wallet: draft.wallet, date: draft.date, amount: draft.amount,
                               cycle: draft.cycle, fromEstimate: draft.estimated)
        }
        .onAppear { refresh(); runAutomatic() }
        .onReceive(NotificationCenter.default.publisher(for: .inpensoDataDidChange)) { _ in refresh() }
        .alert("Debt Manager", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func refresh() {
        ledger = StorageService.loadLedger()
        walletsViewModel.refresh()
    }

    private func runAutomatic() {
        do { try DebtService.autoPostDueInterest(); refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    private var overview: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Total outstanding").font(.caption).foregroundStyle(.secondary)
                Text(totalOwed, format: .currency(code: currency))
                    .font(.largeTitle.bold()).monospacedDigit()
                    .foregroundStyle(totalOwed > 0 ? Color.red : Color.primary)
                if principalBaseline > 0 {
                    let progress = max(0, min(1, (principalBaseline - totalOwed) / principalBaseline))
                    ProgressView(value: progress).tint(.green)
                    Text("\(progress.formatted(.percent.precision(.fractionLength(0)))) repaid from recorded starting balances")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
            LabeledContent("Recorded monthly minimums") {
                Text(minimumTotal, format: .currency(code: currency))
            }
            LabeledContent("Confirmed interest recorded") {
                Text(confirmedInterest, format: .currency(code: currency))
            }
            LabeledContent("Unreconciled interest estimates") {
                Text(estimatedInterest, format: .currency(code: currency))
            }
        } footer: {
            Text("Balances use your existing wallets; bill payments are transfers, not a second expense.")
        }
    }

    private func debtRow(_ wallet: Wallet) -> some View {
        let owed = walletsViewModel.owed(for: wallet)
        let profile = wallet.debtProfile
        let original = profile?.originalBalance ?? max(0, -wallet.openingBalance)
        return VStack(alignment: .leading, spacing: 7) {
            NavigationLink {
                WalletDetailView(walletID: wallet.id, walletsViewModel: walletsViewModel, expenseViewModel: expenseViewModel)
            } label: {
                HStack {
                    WalletIcon(wallet: wallet, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(wallet.name).font(.headline)
                        Text(profile?.kind.label ?? "Credit Card").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(owed, format: .currency(code: currency)).monospacedDigit()
                }
            }
            if original > 0 {
                ProgressView(value: max(0, min(1, 1 - owed / original))).tint(.green)
            }
            HStack {
                if let apr = profile?.annualAPR {
                    Text("APR \(apr.formatted(.number.precision(.fractionLength(0...2))))%")
                } else {
                    Text("APR not set")
                }
                Spacer()
                if let payment = profile?.minimumPayment {
                    Text("Min \(payment.formatted(.currency(code: currency)))")
                } else {
                    Text("Minimum not set")
                }
            }.font(.caption).foregroundStyle(.secondary)
            Button("Configure Debt") { editingWallet = wallet }
                .buttonStyle(.borderless).font(.subheadline)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var planner: some View {
        Section {
            Picker("Strategy", selection: $methodRaw) {
                ForEach(DebtPayoffMethod.allCases) { method in Text(method.label).tag(method.rawValue) }
            }.pickerStyle(.segmented)
            HStack {
                Text("Extra monthly payment")
                AmountTextField(placeholder: amountInput.placeholder, raw: $extraText, input: amountInput)
                    .multilineTextAlignment(.trailing)
            }
            if !missingProfiles.isEmpty {
                Text("Enter APR and minimum payment for: \(missingProfiles.map(\.name).joined(separator: ", ")). Use 0 for interest-free debt.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let result = projection(method), !outstanding.isEmpty {
                LabeledContent("Monthly debt budget") { Text(result.monthlyBudget, format: .currency(code: currency)) }
                if let months = result.months {
                    LabeledContent("Estimated debt-free") {
                        if let date = Calendar.current.date(byAdding: .month, value: months, to: .now) {
                            Text(date, format: .dateTime.month(.abbreviated).year())
                        } else { Text("\(months) months") }
                    }
                    LabeledContent("Estimated total interest") { Text(result.interest, format: .currency(code: currency)) }
                } else {
                    Label("Not projected to be debt-free within 50 years. Increase your available payment or review rates.",
                          systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if result.balances.count > 1 {
                    Chart(result.balances) { point in
                        LineMark(x: .value("Month", point.month), y: .value("Balance", point.balance))
                            .foregroundStyle(Color.blue)
                        AreaMark(x: .value("Month", point.month), y: .value("Balance", point.balance))
                            .foregroundStyle(Color.blue.opacity(0.12))
                    }.frame(height: 170)
                }
                ForEach(result.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\((result.items.firstIndex(where: { $0.id == item.id }) ?? 0) + 1). \(item.name)").font(.subheadline.weight(.semibold))
                        LabeledContent("First-month payment") { Text(item.firstPayment, format: .currency(code: currency)) }
                            .font(.caption)
                        if let months = item.payoffMonths {
                            Text("Estimated payoff: \(months) months").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Not paid off in projection").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let snowball = projection(.snowball), let avalanche = projection(.avalanche),
                   let snowballMonths = snowball.months, let avalancheMonths = avalanche.months {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Compare strategies").font(.subheadline.weight(.semibold))
                        LabeledContent("Snowball · \(snowballMonths) mo") {
                            Text(snowball.interest, format: .currency(code: currency))
                        }
                        LabeledContent("Avalanche · \(avalancheMonths) mo") {
                            Text(avalanche.interest, format: .currency(code: currency))
                        }
                        Text("Estimated interest for each method").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if outstanding.isEmpty {
                Text("No outstanding balances to plan.").foregroundStyle(.secondary)
            } else {
                Text("Enter a valid extra payment and nonzero total monthly budget.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Debt Payoff Planner")
        } footer: {
            Text("Snowball targets the smallest balance; avalanche targets the highest APR. Minimums are paid first and rolled forward. Estimates assume a fixed monthly budget, unchanged rates, monthly interest, and no new spending or fees; actual terms may differ.")
        }
    }

    private var interestSection: some View {
        Section {
            if estimates.isEmpty {
                Text("No closed statement estimates awaiting review.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(estimates) { estimate in
                Button {
                    interestDraft = InterestDraft(wallet: estimate.wallet, date: estimate.closingDate,
                        amount: estimate.amount, cycle: estimate.cycle, estimated: true)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(estimate.wallet.name) {
                            Text(estimate.amount, format: .currency(code: currency))
                        }
                        Text("Statement \(estimate.closingDate.formatted(date: .abbreviated, time: .omitted))")
                        Text(estimate.graceAssumed ? "Estimated no interest (assumed purchase grace)" :
                            "\(estimate.days) days · Avg \(estimate.averageDailyBalance.formatted(.currency(code: currency)))")
                    }.font(.subheadline)
                }
            }
            if !debts.isEmpty {
                Menu {
                    ForEach(debts) { wallet in
                        Button(wallet.name) {
                            interestDraft = InterestDraft(wallet: wallet, date: .now, amount: nil, cycle: nil, estimated: false)
                        }
                    }
                } label: { Label("Record Actual Interest", systemImage: "plus.circle") }
            }
            ForEach(Array(recentInterest.prefix(20))) { expense in
                if let wallet = walletsViewModel.wallet(for: expense.walletID) {
                    Button {
                        interestDraft = InterestDraft(wallet: wallet, date: expense.date, amount: expense.price,
                            cycle: expense.interestCycle, estimated: expense.interestEstimated == true)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent(wallet.name) { Text(expense.price, format: .currency(code: currency)) }
                            Text("\(expense.interestCycle ?? "") · \(expense.interestEstimated == true ? "Estimate — reconcile" : "Actual")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { Text("Statement Interest") } footer: {
            Text("Enable estimates in Configure Debt. Only closed billing cycles are estimated. Review or reconcile against the actual statement; automatic posting occurs on app launch/foreground, not while closed. Loan interest can be entered from actual statements.")
        }
    }
}
