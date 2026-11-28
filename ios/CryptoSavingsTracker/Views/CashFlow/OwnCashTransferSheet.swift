import SwiftData
import SwiftUI

@MainActor
struct OwnCashTransferSheet: View {
    let outgoing: Transaction
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Query(sort: \Goal.name) private var goals: [Goal]
    @State private var incoming: [Transaction] = []
    @State private var receiptID: UUID?
    @State private var destinations: [CashFlowDestination] = [.unallocated]
    @State private var amounts: [CashFlowDestination: String] = [:]
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        CashEditorSheet(title: "Link own transfer", action: "Link transfer", error: error, onSave: {
            Task { await save() }
        }) {
            AdaptiveSummaryRow(label: "Outgoing USDT", value: CashSpendingData.usdt(total))
            Text("Select the matching deposit at another address you track. Enter which allocations moved with it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Picker("Matching deposit", selection: $receiptID) {
                Text("Select a deposit").tag(UUID?.none)
                ForEach(incoming) { movement in
                    Text(receiptLabel(movement)).tag(Optional(movement.id))
                }
            }
            ForEach(destinations, id: \.self) { item in
                CashEditorAmountField(title: destinationName(item), value: Binding(
                    get: { amounts[item, default: "0"] }, set: { amounts[item] = $0 }
                ))
            }
            if saving { ProgressView("Linking transfer…") }
        }
        .onAppear(perform: load)
    }

    private var total: Decimal { CashSpendingData.decimal(abs(outgoing.amount), currency: "USDT") }

    private func load() {
        guard let asset = outgoing.asset else { return }
        do {
            incoming = try CashFlowService(context: context).movements(positive: true)
                .filter { $0.asset?.id != asset.id && $0.date >= outgoing.date
                    && CashSpendingData.decimal($0.amount, currency: "USDT") == total }
            let ledger = try CashFlowLedger(context: context).read()
            destinations = goals.filter { ledger.allocations(for: asset)[$0.id, default: 0] > 0 }
                .map { .goal($0.id) }
            if ledger.reserve(for: asset.id) > 0 { destinations.append(.reserve) }
            destinations.append(.unallocated)
            if destinations.count == 1 { amounts[.unallocated] = total.formatted(.number.locale(locale)) }
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard !saving else { return }
        guard let receipt = incoming.first(where: { $0.id == receiptID }) else {
            error = "Select the deposit that received the transfer."
            return
        }
        var parts: [CashFlowExchangePart] = []
        for item in destinations {
            let result = MoneyInputParser.parse(rawText: amounts[item, default: "0"], currency: "USDT", locale: locale)
            guard let value = result.amount?.value else {
                error = "Enter a valid USDT amount for \(destinationName(item))."
                return
            }
            if value > 0 { parts.append(CashFlowExchangePart(destination: item, amount: value)) }
        }
        guard parts.reduce(0, { $0 + $1.amount }) == total else {
            error = "The shares must add up to \(CashSpendingData.usdt(total))."
            return
        }
        saving = true
        defer { saving = false }
        do {
            _ = try await CashFlowService(context: context).linkOwnTransfer(outgoing: outgoing, incoming: receipt, parts: parts)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func destinationName(_ item: CashFlowDestination) -> String {
        switch item {
        case .goal(let id): (goals.first { $0.id == id }?.name ?? "Goal") + " · USDT"
        case .reserve: "Spending reserve · USDT"
        case .unallocated: "Unallocated · USDT"
        }
    }

    private func receiptLabel(_ movement: Transaction) -> String {
        let address = movement.asset?.address ?? ""
        let name = address.isEmpty ? "Manual" : String(address.prefix(6)) + "…" + String(address.suffix(4))
        let id = movement.asset?.id.uuidString.prefix(6) ?? ""
        return "\(movement.asset?.chainId ?? "USDT") · \(name) · \(id) · \(movement.date.formatted(date: .abbreviated, time: .shortened))"
    }
}
