import SwiftUI

struct PaymentMethodBreakdownView: View {
    let breakdown: PaymentMethodBreakdown
    let currencyCode: String
    private var totalPositive: Double { breakdown.methods.reduce(0) { $0 + max(0, $1.amount) } }
    private var visible: [PaymentMethodTotal] { breakdown.methods.filter { $0.amount != 0 } }
    @State private var showWallets = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Spending by Payment Method").font(.headline)
            if visible.isEmpty {
                Text("No recorded spending this month.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(visible) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label(item.method.label, systemImage: icon(item.method))
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(item.amount, format: .currency(code: currencyCode))
                                .font(.subheadline.monospacedDigit())
                        }
                        if totalPositive > 0 && item.amount > 0 {
                            ProgressView(value: min(1, item.amount / totalPositive))
                                .tint(color(item.method))
                        }
                    }
                }
                DisclosureGroup("By wallet", isExpanded: $showWallets) {
                    ForEach(breakdown.wallets) { wallet in
                        LabeledContent(wallet.name) {
                            Text(wallet.amount, format: .currency(code: currencyCode)).monospacedDigit()
                        }.font(.subheadline)
                    }
                }
            }
            Text("Net expenses and refunds by recorded wallet. Bank includes debit and bank payments; bill-payment transfers are excluded.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func icon(_ method: PaymentMethod) -> String {
        switch method {
        case .credit: return "creditcard"
        case .bank: return "building.columns"
        case .cash: return "banknote"
        case .digital: return "iphone"
        case .loan: return "chart.line.downtrend.xyaxis"
        case .other: return "wallet.pass"
        }
    }

    private func color(_ method: PaymentMethod) -> Color {
        switch method {
        case .credit: return .blue
        case .bank: return .orange
        case .cash: return .green
        case .digital: return .purple
        case .loan: return .pink
        case .other: return .gray
        }
    }
}