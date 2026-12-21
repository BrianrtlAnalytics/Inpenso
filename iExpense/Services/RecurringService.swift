//
//  RecurringService.swift
//  iExpense
//

import Foundation

enum RecurringService {
    private static let rulesKey = "recurringRules"
    /// How far back missed occurrences are offered for review.
    static let maxMonthsBack = 12

    private static var defaults: UserDefaults? {
        StorageService.sharedDefaults
    }

    // MARK: - Rules storage

    static func loadRules() -> [RecurringRule] {
        guard let data = defaults?.data(forKey: rulesKey),
              let rules = try? JSONDecoder().decode([RecurringRule].self, from: data) else {
            return []
        }
        return rules.map { rule in
            var rule = rule
            rule.categoryID = Category.normalizedCategoryID(rule.categoryID, for: rule.type)
            return rule
        }
    }

    static func saveRules(_ rules: [RecurringRule]) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults?.set(data, forKey: rulesKey)
    }

    // MARK: - Due occurrences

    static func monthKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// Occurrences whose due date has passed and that are neither posted nor skipped,
    /// oldest first. Covers at most `maxMonthsBack` months before `now`.
    static func dueOccurrences(
        rules: [RecurringRule],
        postedIDs: Set<UUID>,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RecurringOccurrence] {
        guard let earliest = calendar.date(byAdding: .month, value: -maxMonthsBack, to: now) else { return [] }
        let firstDay = calendar.startOfDay(for: earliest)
        var result: [RecurringOccurrence] = []

        for rule in rules where rule.isActive {
            let anchor = calendar.startOfDay(for: rule.startDate)
            let first = max(anchor, firstDay)

            func offer(_ due: Date, key: String) {
                guard due >= anchor, due <= now, !rule.skippedMonths.contains(key) else { return }
                let occurrence = RecurringOccurrence(rule: rule, dueDate: due, monthKey: key)
                if !postedIDs.contains(occurrence.id) {
                    result.append(occurrence)
                }
            }

            switch rule.scheduleFrequency {
            case .monthly, .semimonthly, .yearly:
                guard var month = calendar.date(from: calendar.dateComponents([.year, .month], from: first)) else { continue }
                while month <= now {
                    let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
                    if count > 0 {
                        let days: [Int]
                        switch rule.scheduleFrequency {
                        case .monthly:
                            days = [rule.dayOfMonth]
                        case .semimonthly:
                            days = [rule.dayOfMonth, rule.secondDay]
                        case .yearly:
                            days = calendar.component(.month, from: month) == calendar.component(.month, from: anchor)
                                ? [calendar.component(.day, from: anchor)] : []
                        default:
                            days = []
                        }
                        // Keep two distinct days in short months.
                        var clamped = Set(days.map { min(count, max(1, $0)) })
                        if rule.scheduleFrequency == .semimonthly, days.count == 2,
                           clamped.count == 1, count > 1, let day = clamped.first {
                            clamped.insert(day == 1 ? 2 : day - 1)
                        }
                        for day in clamped.sorted() {
                            guard let due = calendar.date(byAdding: .day, value: day - 1, to: month) else { continue }
                            let key = rule.scheduleFrequency == .monthly
                                ? monthKey(for: due, calendar: calendar)
                                : dayKey(for: due, calendar: calendar)
                            // Monthly rules keep the previous whole-month lookback behavior.
                            if rule.scheduleFrequency == .monthly || due >= firstDay {
                                offer(due, key: key)
                            }
                        }
                    }
                    guard let next = calendar.date(byAdding: .month, value: 1, to: month), next > month else { break }
                    month = next
                }

            case .weekly, .biweekly, .custom:
                let interval = rule.scheduleFrequency == .weekly ? 7
                    : rule.scheduleFrequency == .biweekly ? 14 : rule.intervalDays
                // Anchor to the chosen payday rather than the current month. Calendar days
                // (not fixed seconds) keep paydays aligned across daylight saving changes.
                let elapsed = max(0, calendar.dateComponents([.day], from: anchor, to: first).day ?? 0)
                let offset = ((elapsed + interval - 1) / interval) * interval
                guard var due = calendar.date(byAdding: .day, value: offset, to: anchor) else { continue }
                while due <= now {
                    if due >= firstDay {
                        offer(due, key: dayKey(for: due, calendar: calendar))
                    }
                    guard let next = calendar.date(byAdding: .day, value: interval, to: due), next > due else { break }
                    due = next
                }
            }
        }
        return result.sorted { $0.dueDate < $1.dueDate }
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - Actions

    /// Adds the occurrences as transactions. Already-posted ones are ignored.
    /// A rule whose wallet was archived or deleted posts to the default wallet instead.
    static func post(_ occurrences: [RecurringOccurrence]) throws {
        try StorageService.updateLedger { ledger in
            let existing = Set(ledger.transactions.map(\.id))
            let activeWallets = Set(ledger.wallets.filter { !$0.isArchived }.map(\.id))
            for occurrence in occurrences where !existing.contains(occurrence.id) {
                let rule = occurrence.rule
                let walletID = rule.walletID.flatMap { activeWallets.contains($0) ? $0 : nil } ?? ledger.defaultWalletID
                ledger.transactions.append(Expense(
                    id: occurrence.id,
                    title: rule.title,
                    price: rule.amount,
                    date: occurrence.dueDate,
                    category: Category.category(from: rule.categoryID) ?? .others,
                    type: rule.type,
                    categoryID: rule.categoryID,
                    notes: rule.notes,
                    walletID: walletID
                ))
            }
        }
        NotificationCenter.default.post(name: .inpensoDataDidChange, object: nil)
    }

    static func skip(_ occurrence: RecurringOccurrence) {
        var rules = loadRules()
        guard let index = rules.firstIndex(where: { $0.id == occurrence.rule.id }) else { return }
        rules[index].skippedMonths.insert(occurrence.monthKey)
        saveRules(rules)
    }
}
