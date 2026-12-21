import SwiftUI

struct DebtSettingsEditor: View {
    let wallet: Wallet
    let owed: Double
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @EnvironmentObject private var settingsViewModel: SettingsViewModel
    @State private var profile: DebtProfile
    @State private var aprText = ""
    @State private var minimumText = ""
    @State private var originalText = ""
    @State private var statementDay: Int?
    @State private var dueDay: Int?
    @State private var errorMessage: String?
    @State private var showingAutoConfirmation = false

    init(wallet: Wallet, owed: Double) {
        self.wallet = wallet
        self.owed = owed
        var p = wallet.debtProfile ?? DebtProfile()
        if p.originalBalance == nil, owed > 0 { p.originalBalance = max(owed, -wallet.openingBalance) }
        _profile = State(initialValue: p)
        _statementDay = State(initialValue: wallet.statementDay)
        _dueDay = State(initialValue: wallet.dueDay)
    }

    private var input: AmountInput {
        AmountInput(fractionDigits: currencyFractionDigits(for: settingsViewModel.selectedCurrency), locale: locale)
    }
    private var percentInput: AmountInput { AmountInput(fractionDigits: 4, locale: locale) }
    private var valid: Bool {
        (aprText.isEmpty || (percentInput.value(of: aprText).map { (0...1000).contains($0) } ?? false))
        && (minimumText.isEmpty || input.value(of: minimumText) != nil)
        && (originalText.isEmpty || input.value(of: originalText) != nil)
        && (profile.kind != .creditCard || profile.interestMode == .off || !aprText.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Debt") {
                    LabeledContent("Account", value: wallet.name)
                    Picker("Debt type", selection: $profile.kind) {
                        ForEach(DebtKind.allCases) { kind in Text(kind.label).tag(kind) }
                    }
                    LabeledContent("Outstanding balance") {
                        Text(owed, format: .currency(code: settingsViewModel.selectedCurrency))
                    }
                    HStack {
                        Text("Original balance")
                        AmountTextField(placeholder: input.placeholder, raw: $originalText, input: input)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("Annual APR (%)")
                        AmountTextField(placeholder: "Unknown", raw: $aprText, input: percentInput)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("Minimum monthly payment")
                        AmountTextField(placeholder: "Unknown", raw: $minimumText, input: input)
                            .multilineTextAlignment(.trailing)
                    }
                    dayPicker("Statement closing day", value: $statementDay)
                    dayPicker("Payment due day", value: $dueDay)
                }
                if profile.kind == .creditCard {
                    Section {
                        Picker("Statement interest", selection: $profile.interestMode) {
                            ForEach(DebtInterestMode.allCases) { mode in Text(mode.label).tag(mode) }
                        }
                        if profile.interestMode != .off {
                            DatePicker("Track interest from", selection: Binding(
                                get: { profile.interestStartDate ?? Calendar.current.startOfDay(for: .now) },
                                set: { profile.interestStartDate = $0 }
                            ), in: ...Date.now, displayedComponents: .date)
                            Toggle("Assume purchase grace when prior statement paid in full",
                                   isOn: $profile.assumePurchaseGrace)
                        }
                    } footer: {
                        Text("APR/365 × daily outstanding balances. If no closing day is set, use the last day of the month. Only tracked days in completed cycles are included, up to 12 months back. Estimates may differ from your lender's charges (including promo APRs and grace periods). Auto-posting runs when the app opens; reconcile actual statement amounts in Debt Manager.")
                    }
                } else {
                    Section {
                        Text("Loan interest is recorded from actual statements. The payoff planner uses an approximate fixed monthly interest rate.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Configure Debt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if profile.kind == .creditCard && profile.interestMode == .automatic && wallet.debtProfile?.interestMode != .automatic {
                            showingAutoConfirmation = true
                        } else { save() }
                    }.disabled(!valid)
                }
            }
            .onAppear {
                if aprText.isEmpty, let apr = profile.annualAPR { aprText = percentInput.bindingText(for: apr) }
                if minimumText.isEmpty, let min = profile.minimumPayment { minimumText = input.bindingText(for: min) }
                if originalText.isEmpty, let original = profile.originalBalance { originalText = input.bindingText(for: original) }
            }
            .confirmationDialog("Enable automatic estimated interest?", isPresented: $showingAutoConfirmation, titleVisibility: .visible) {
                Button("Enable Auto-posting") { save() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will add estimated charges for eligible completed statements. Review the actual amount on your statement and reconcile each charge. Previously reviewed cycles will not post twice.")
            }
            .alert("Could Not Save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func dayPicker(_ title: String, value: Binding<Int?>) -> some View {
        Picker(title, selection: value) {
            Text("None").tag(Int?.none)
            ForEach(1...31, id: \.self) { day in Text("\(day)").tag(Optional(day)) }
        }
    }

    private func save() {
        var saved = profile
        saved.annualAPR = percentInput.value(of: aprText)
        saved.minimumPayment = input.value(of: minimumText)
        saved.originalBalance = input.value(of: originalText)
        if saved.kind != .creditCard { saved.interestMode = .off }
        if saved.interestMode != .off && saved.interestStartDate == nil {
            saved.interestStartDate = Calendar.current.startOfDay(for: .now)
        }
        do {
            try DebtService.saveProfile(walletID: wallet.id, profile: saved, statementDay: statementDay, dueDay: dueDay)
            if saved.interestMode == .automatic { try DebtService.autoPostDueInterest() }
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

/// An estimate can be confirmed as an estimate or replaced with an actual amount;
/// both use the same stable card/statement identifier.
struct DebtInterestEditor: View {
    let wallet: Wallet
    let cycle: String?
    let fromEstimate: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @EnvironmentObject private var settingsViewModel: SettingsViewModel
    @State private var date: Date
    @State private var amountText = ""
    @State private var errorMessage: String?
    private let initialAmount: Double?

    init(wallet: Wallet, date: Date, amount: Double?, cycle: String?, fromEstimate: Bool) {
        self.wallet = wallet
        self.cycle = cycle
        self.fromEstimate = fromEstimate
        self.initialAmount = amount
        _date = State(initialValue: date)
    }

    private var input: AmountInput {
        AmountInput(fractionDigits: currencyFractionDigits(for: settingsViewModel.selectedCurrency), locale: locale)
    }
    private var amount: Double? {
        input.value(of: amountText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Account", value: wallet.name)
                    if cycle != nil {
                        LabeledContent("Statement") { Text(date, format: .dateTime.day().month().year()) }
                    } else {
                        DatePicker("Statement date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    }
                    HStack {
                        Text("Interest charged")
                        AmountTextField(placeholder: input.placeholder, raw: $amountText, input: input)
                            .multilineTextAlignment(.trailing)
                    }
                    if fromEstimate {
                        Text("The initial value is an estimate, not a lender statement. Replace it with the actual amount (including 0 if none was charged).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("One managed charge per debt account and statement month. Saving updates that charge; 0 confirms no interest and removes any earlier managed charge. Do not also enter the same interest as an ordinary expense.")
                }
                Section {
                    Button("Save Actual Charge") { save(estimated: false) }.disabled(amount == nil)
                    if fromEstimate {
                        Button("Keep as Estimate") { save(estimated: true) }.disabled(amount == nil)
                    }
                }
            }
            .navigationTitle("Statement Interest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear {
                if amountText.isEmpty, let initialAmount { amountText = input.bindingText(for: initialAmount) }
            }
            .alert("Could Not Save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func save(estimated: Bool) {
        guard let amount else { return }
        do {
            try DebtService.recordInterest(walletID: wallet.id, cycle: cycle ?? DebtService.cycleKey(for: date),
                date: date, amount: amount, estimated: estimated)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
