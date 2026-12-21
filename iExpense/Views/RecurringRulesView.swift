//
//  RecurringRulesView.swift
//  iExpense
//

import SwiftUI

/// Lists recurring rules (salary, rent, subscriptions) and edits them.
struct RecurringRulesView: View {
    @ObservedObject var recurringViewModel: RecurringViewModel
    @EnvironmentObject private var settingsViewModel: SettingsViewModel
    @EnvironmentObject private var categoryStore: CategoryStore
    @State private var editingRule: RecurringRule?

    var body: some View {
        List {
            if recurringViewModel.rules.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "repeat")
                            .font(.title)
                            .foregroundColor(.secondary)
                        Text("No recurring transactions")
                            .font(.headline)
                        Text("Add your salary, rent or subscriptions once. When due, they show up on Home for you to confirm.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                }
            }

            ForEach(TransactionType.recurringCases) { type in
                let rules = recurringViewModel.rules.filter { $0.type == type }
                if !rules.isEmpty {
                    Section(type == .income ? "Income" : "Expenses") {
                        ForEach(rules) { rule in
                            Button {
                                editingRule = rule
                            } label: {
                                row(for: rule)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { rules[$0] }.forEach(recurringViewModel.delete)
                        }
                    }
                }
            }
        }
        .navigationTitle("Recurring")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    editingRule = RecurringRule(
                        title: "",
                        amount: 0,
                        type: .income,
                        categoryID: categoryStore.preferredCategoryID(for: nil, kind: .income),
                        dayOfMonth: Calendar.current.component(.day, from: Date()),
                        startDate: Calendar.current.startOfDay(for: Date())
                    )
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            RecurringRuleEditor(
                rule: rule,
                isNew: !recurringViewModel.rules.contains { $0.id == rule.id },
                onSave: { recurringViewModel.save($0) },
                onDelete: { recurringViewModel.delete($0) }
            )
        }
    }

    private func row(for rule: RecurringRule) -> some View {
        let category = categoryStore.category(for: rule.categoryID)
        return HStack(spacing: 12) {
            Image(systemName: category.iconName)
                .font(.subheadline)
                .foregroundStyle(category.color.badgeForeground)
                .frame(width: 28, height: 28)
                .background(category.color)
                .cornerRadius(6)

            VStack(alignment: .leading, spacing: 2) {
                Text(rule.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.primary)
                Text(rule.isActive ? rule.scheduleDescription : "Paused")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Text(rule.amount, format: .currency(code: settingsViewModel.selectedCurrency))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(rule.isActive ? rule.type.amountColor : .secondary)
        }
    }
}

struct RecurringRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @EnvironmentObject private var settingsViewModel: SettingsViewModel
    @EnvironmentObject private var categoryStore: CategoryStore
    @EnvironmentObject private var walletsViewModel: WalletsViewModel

    @State private var rule: RecurringRule
    @State private var amountText: String
    @State private var showingDeleteConfirmation = false
    let originalRule: RecurringRule
    let isNew: Bool
    let onSave: (RecurringRule) -> Void
    let onDelete: (RecurringRule) -> Void

    init(rule: RecurringRule, isNew: Bool, onSave: @escaping (RecurringRule) -> Void, onDelete: @escaping (RecurringRule) -> Void) {
        originalRule = rule
        _rule = State(initialValue: rule)
        _amountText = State(initialValue: "")
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var amountInput: AmountInput {
        AmountInput(fractionDigits: currencyFractionDigits(for: settingsViewModel.selectedCurrency), locale: locale)
    }

    private var amountValue: Double? {
        amountInput.value(of: amountText)
    }

    private var nextDay: Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
    }

    private var scheduleChanged: Bool {
        !isNew && (
            rule.scheduleFrequency != originalRule.scheduleFrequency ||
            rule.dayOfMonth != originalRule.dayOfMonth ||
            rule.secondDay != originalRule.secondDay ||
            rule.intervalDays != originalRule.intervalDays ||
            !Calendar.current.isDate(rule.startDate, inSameDayAs: originalRule.startDate)
        )
    }

    private var canSave: Bool {
        !rule.title.trimmingCharacters(in: .whitespaces).isEmpty &&
            (amountValue ?? 0) > 0 &&
            (rule.scheduleFrequency != .semimonthly || rule.dayOfMonth != rule.secondDay) &&
            (!scheduleChanged || Calendar.current.startOfDay(for: rule.startDate) >= nextDay)
    }

    private var frequencySelection: Binding<RecurringFrequency> {
        Binding(
            get: { rule.scheduleFrequency },
            set: { selected in
                guard selected != rule.scheduleFrequency else { return }
                rule.frequency = selected
                if selected == .semimonthly {
                    rule.dayOfMonth = 1
                    rule.secondDayOfMonth = 15
                }
                if !isNew {
                    rule.startDate = max(rule.startDate, nextDay)
                }
            }
        )
    }

    private var scheduleHelp: String {
        if scheduleChanged {
            return "Select a future start date for the revised schedule so past transactions are not offered again."
        }
        switch rule.scheduleFrequency {
        case .semimonthly:
            return "Choose two different days. If a month is too short, payments use the final available days."
        case .monthly:
            return "In shorter months, the payment falls on the last day. Confirm due items on Home."
        case .weekly, .biweekly, .custom, .yearly:
            return "Starts is the first payment date. Future payments follow this interval. Confirm due items on Home."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $rule.type) {
                        ForEach(TransactionType.recurringCases) { type in
                            Text(type.displayName).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: rule.type) { _, newType in
                        rule.categoryID = categoryStore.preferredCategoryID(for: rule.categoryID, kind: newType.categoryKind)
                    }

                    TextField("Title, e.g. Salary", text: $rule.title)

                    CurrencyFormField(
                        label: "Amount",
                        amount: $amountText,
                        currencySymbol: locale.localizedCurrencySymbol(forCurrencyCode: settingsViewModel.selectedCurrency)
                            ?? settingsViewModel.selectedCurrency,
                        fractionDigits: amountInput.fractionDigits
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

                    WalletPicker(
                        title: "Wallet",
                        selection: Binding(get: { rule.walletID ?? walletsViewModel.defaultWalletID }, set: { rule.walletID = $0 }),
                        wallets: walletsViewModel.wallets,
                        including: rule.walletID
                    )

                    Picker("Category", selection: $rule.categoryID) {
                        ForEach(categoryStore.categoriesForPicker(kind: rule.type.categoryKind, including: rule.categoryID)) { category in
                            Label(category.displayName, systemImage: category.iconName).tag(category.id)
                        }
                    }
                }

                Section {
                    Picker("Frequency", selection: frequencySelection) {
                        ForEach(RecurringFrequency.allCases) { frequency in
                            Text(frequency.label).tag(frequency)
                        }
                    }
                    if rule.scheduleFrequency == .monthly {
                        Stepper("Day \(rule.dayOfMonth) of each month", value: $rule.dayOfMonth, in: 1...31)
                    } else if rule.scheduleFrequency == .semimonthly {
                        Stepper("First day: \(rule.dayOfMonth)", value: $rule.dayOfMonth, in: 1...31)
                        Stepper("Second day: \(rule.secondDay)", value: Binding(
                            get: { rule.secondDay },
                            set: { rule.secondDayOfMonth = $0 }
                        ), in: 1...31)
                    } else if rule.scheduleFrequency == .custom {
                        Stepper("Every \(rule.intervalDays) days", value: Binding(
                            get: { rule.intervalDays },
                            set: { rule.customIntervalDays = $0 }
                        ), in: 1...365)
                    }
                    DatePicker("Starts", selection: $rule.startDate, displayedComponents: .date)
                    Toggle("Active", isOn: $rule.isActive)
                } footer: {
                    Text(scheduleHelp)
                }

                Section("Notes") {
                    TextField("Optional", text: Binding(
                        get: { rule.notes ?? "" },
                        set: { rule.notes = $0.isEmpty ? nil : $0 }
                    ), axis: .vertical)
                }

                if !isNew {
                    Section {
                        Button("Delete Recurring Transaction", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    } footer: {
                        Text("Transactions already added stay in your history.")
                    }
                }
            }
            .navigationTitle(isNew ? "New Recurring" : "Edit Recurring")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = rule
                        saved.title = saved.title.trimmingCharacters(in: .whitespaces)
                        saved.amount = amountValue ?? 0
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("Delete this recurring transaction?", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete(rule)
                    dismiss()
                }
            }
            .onAppear {
                if amountText.isEmpty && rule.amount > 0 {
                    amountText = amountInput.bindingText(for: rule.amount)
                }
            }
        }
    }
}
