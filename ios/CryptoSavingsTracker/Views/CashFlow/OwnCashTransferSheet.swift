import SwiftData
import SwiftUI

@MainActor
struct OwnCashTransferSheet: View {
    let outgoing: Transaction
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Query(sort: \Goal.name) private var goals: [Goal]
    @State private var incoming: [Transaction] = []
    @State private var receiptID: UUID?
    @State private var destinations: [CashFlowDestination] = [.unallocated]
    @State private var amounts: [CashFlowDestination: String] = [:]
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        CashEditorSheet(title: "Link own transfer", action: "Link transfer", error: error, isSaving: saving, onSave: {
            Task { await save() }
        }) {
            if let currency {
                CashFlowValue(
                    title: "Outgoing transfer",
                    amount: format(total, currency: currency),
                    icon: .crypto,
                    amountFont: .title2.weight(.semibold)
                )
                Text("Select the matching deposit in another asset you track. Enter which allocations moved with it.")
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(scheme))
                Picker("Matching deposit", selection: $receiptID) {
                    Text("Select a deposit").tag(UUID?.none)
                    ForEach(incoming) { movement in
                        Text(receiptLabel(movement)).tag(Optional(movement.id))
                    }
                }
                ForEach(destinations, id: \.self) { item in
                    CashFlowAmountField(
                        title: destinationName(item), currencyCode: currency, icon: .crypto,
                        input: Binding(get: { amounts[item, default: "0"] }, set: { amounts[item] = $0 })
                    )
                }
                if saving { ProgressView("Linking transfer…") }
            }
        }
        .onAppear(perform: load)
    }

    private var currency: String? { outgoing.asset?.currency.uppercased() }
    private var total: Decimal {
        guard let currency else { return 0 }
        return CashSpendingData.decimal(abs(outgoing.amount), currency: currency)
    }

    private func load() {
        guard let asset = outgoing.asset, let currency, asset.isCrypto else {
            error = "Choose a confirmed outgoing crypto transaction."
            return
        }
        do {
            incoming = try CashFlowService(context: context).movements(positive: true).filter {
                $0.asset?.id != asset.id && $0.asset?.currency.uppercased() == currency
                    && $0.date >= outgoing.date && CashSpendingData.decimal($0.amount, currency: currency) == total
            }
            let ledger = try CashFlowLedger(context: context).read()
            destinations = goals.filter { ledger.allocations(for: asset)[$0.id, default: 0] > 0 }
                .map { .goal($0.id) }
            if ledger.reserve(for: asset.id) > 0 { destinations.append(.reserve) }
            destinations.append(.unallocated)
            if destinations.count == 1 {
                amounts[.unallocated] = CashFlowText.input(total, currencyCode: currency, locale: locale)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard !saving, let currency else { return }
        guard let receipt = incoming.first(where: { $0.id == receiptID }) else {
            error = "Select the deposit that received the transfer."
            return
        }
        var parts: [CashFlowExchangePart] = []
        for item in destinations {
            let result = MoneyInputParser.parse(rawText: amounts[item, default: "0"], currency: currency, locale: locale)
            guard let value = result.amount?.value else {
                error = "Enter a valid \(currency) amount for \(destinationName(item))."
                return
            }
            if value > 0 { parts.append(CashFlowExchangePart(destination: item, amount: value)) }
        }
        guard parts.reduce(0, { $0 + $1.amount }) == total else {
            error = "The shares must add up to \(format(total, currency: currency))."
            return
        }
        saving = true
        defer { saving = false }
        do {
            _ = try await CashFlowService(context: context).linkOwnTransfer(outgoing: outgoing, incoming: receipt, parts: parts)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func destinationName(_ item: CashFlowDestination) -> String {
        switch item {
        case .goal(let id): goals.first { $0.id == id }?.name ?? "Goal"
        case .reserve: "Spending reserve"
        case .unallocated: "Unallocated"
        }
    }

    private func format(_ value: Decimal, currency: String) -> String {
        CashFlowText.format(value, currencyCode: currency, locale: locale)
    }

    private func receiptLabel(_ movement: Transaction) -> String {
        let date = movement.date.formatted(date: .abbreviated, time: .shortened)
        if let asset = movement.asset { return "\(CashFlowText.asset(asset)) · \(date)" }
        return date
    }
}
