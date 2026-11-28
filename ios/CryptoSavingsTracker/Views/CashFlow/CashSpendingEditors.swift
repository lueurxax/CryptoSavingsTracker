import SwiftData
import SwiftUI

@MainActor
struct CashEditorSheet<Content: View>: View {
    let title: String
    let action: String
    let error: String?
    let onSave: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content().designSystemCard(.groupedFields)
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(DesignSystemColors.error(scheme))
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    Button(action, action: onSave).buttonStyle(DesignSystemPrimaryButtonStyle())
                }
                .padding(20)
                .frame(maxWidth: 500)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(scheme))
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 330)
        #endif
    }
}

@MainActor
struct CashSpendingSettingsSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var amount = ""
    @State private var through = Date()
    @State private var error: String?
    @State private var base: CashFlowRevision?

    var body: some View {
        CashEditorSheet(title: "Planned spending", action: "Save plan", error: error, onSave: save) {
            DatePicker("Plan through", selection: $through, in: Calendar.current.startOfDay(for: Date())...,
                       displayedComponents: .date)
            CashEditorAmountField(title: "Everyday spending · EUR", value: $amount)
            Text("Enter the amount you still need through this date. Payments set aside for goals are tracked separately.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            do {
                let ledger = try CashFlowLedger(context: context).read()
                base = ledger.entries.first { $0.kind == .plan }
                if let settings = ledger.settings {
                    through = max(Calendar.current.startOfDay(for: Date()), settings.through)
                    amount = settings.spending.formatted(.number.locale(locale))
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let value = MoneyInputParser.parse(rawText: amount, currency: "EUR", locale: locale).amount?.value else {
            error = "Enter a valid spending amount in euros."
            return
        }
        do {
            try CashFlowLedger(context: context).commit(CashFlowRevision(
                kind: .plan, status: .recorded, operationID: base?.operationID ?? UUID(),
                parentRevisionIDs: base.map { [$0.revisionID] } ?? [],
                entryKey: "cash-flow-plan", planSettings: CashFlowPlanSettings(through: through, spending: value)
            ))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
struct CashOnHandSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Query private var assets: [Asset]
    @Query(sort: \Goal.name) private var goals: [Goal]
    @State private var reductions: [UUID: String] = [:]
    @State private var assetID: UUID?
    @State private var amount = ""
    @State private var observed: Decimal?
    @State private var error: String?
    @State private var operationID = UUID()

    private var cash: [Asset] { assets.filter(\.isManualEURCash) }
    private var asset: Asset? { cash.first { $0.id == assetID } }

    var body: some View {
        CashEditorSheet(title: "Check cash on hand", action: "Save cash count", error: error, onSave: save) {
            Picker("Cash asset", selection: $assetID) {
                Text("Select asset").tag(UUID?.none)
                ForEach(cash) { Text("EUR cash · " + String($0.id.uuidString.prefix(8))).tag(Optional($0.id)) }
            }
            CashEditorAmountField(title: "Total cash on hand · EUR", value: $amount)
            Text("Include cash set aside for goals.").font(.footnote).foregroundStyle(.secondary)
            if let observed {
                AdaptiveSummaryRow(label: "Tracked cash", value: CashSpendingData.euros(observed))
                if let count = MoneyInputParser.parse(rawText: amount, currency: "EUR", locale: locale).amount?.value,
                   count != observed {
                    AdaptiveSummaryRow(label: "Difference", value: CashSpendingData.euros(count - observed))
                    if let asset, let ledger = try? CashFlowLedger(context: context).read() {
                        adjustmentFields(asset: asset, count: count, ledger: ledger)
                    }
                }
            }
        }
        .onAppear { if cash.count == 1 { assetID = cash.first?.id } }
        .onChange(of: assetID) { _, _ in
            reductions.removeAll()
            observed = asset.map { CashSpendingData.decimal($0.currentAmount, currency: "EUR") }
            amount = observed?.formatted(.number.locale(locale)) ?? ""
        }
    }

    @ViewBuilder
    private func adjustmentFields(asset: Asset, count: Decimal, ledger: CashFlowLedgerState) -> some View {
        let allocated = ledger.allocations(for: asset)
        let shortfall = allocated.values.reduce(0, +) - count
        if shortfall > 0 {
            Text("Choose which goals to reduce by a total of \(CashSpendingData.euros(shortfall)).")
                .font(.footnote)
            ForEach(goals.filter {
                allocated[$0.id, default: 0] > ledger.protected(for: asset.id, goalID: $0.id)
            }) { goal in
                CashEditorAmountField(title: "Reduce \(goal.name) · EUR", value: Binding(
                    get: { reductions[goal.id, default: "0"] }, set: { reductions[goal.id] = $0 }
                ))
            }
        }
    }

    private func save() {
        guard let asset, let observed,
              let value = MoneyInputParser.parse(rawText: amount, currency: "EUR", locale: locale).amount?.value else {
            error = "Select a cash asset and enter the amount counted."
            return
        }
        let current = CashSpendingData.decimal(asset.currentAmount, currency: "EUR")
        guard observed == current else {
            self.observed = current
            error = "Tracked cash changed. Check the new difference, then confirm again."
            return
        }
        do {
            let store = CashFlowLedger(context: context)
            let ledger = try store.read()
            let assignments = ledger.allocations(for: asset)
            let allocated = assignments.values.reduce(0, +)
            let totalReduction = max(0, allocated - value)
            let now = Date()
            var changes: [CashFlowAllocationDelta] = []
            if totalReduction > 0 {
                for (goalID, input) in reductions {
                    let replaceable = assignments[goalID, default: 0] - ledger.protected(for: asset.id, goalID: goalID)
                    guard let reduction = MoneyInputParser.parse(rawText: input, currency: "EUR", locale: locale).amount?.value,
                          reduction <= replaceable else {
                        error = "Enter reductions within each goal’s cash available after protected payments."
                        return
                    }
                    if reduction > 0 {
                        changes.append(CashFlowAllocationDelta(assetID: asset.id, goalID: goalID, amount: -reduction, date: now))
                    }
                }
                guard -changes.map(\.amount).reduce(0, +) == totalReduction else {
                    error = "The reductions must add up to \(CashSpendingData.euros(totalReduction)). Review protected payments if needed."
                    return
                }
            }
            let token = try store.baseStateToken(for: [asset.id])
            try store.commit(CashFlowRevision(
                kind: .cashCount, status: .recorded, operationID: operationID,
                entryKey: "cash-count:\(operationID)", allocationDeltas: changes, balanceDeltas: [
                    CashFlowBalanceDelta(assetID: asset.id, amount: value - current, date: now)
                ], subjectAssetID: asset.id, cashAmount: value, cashDate: now, baseStateToken: token
            ))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
struct CashPaymentProtectionSheet: View {
    let asset: Asset
    let goal: Goal
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var due = Date()
    @State private var amount = ""
    @State private var cashToProtect = ""
    @State private var base: CashFlowRevision?
    @State private var error: String?

    var body: some View {
        CashEditorSheet(title: "Set aside cash for a payment", action: "Save payment", error: error, onSave: save) {
            Text(goal.name).font(.headline)
            DatePicker("Payment date", selection: $due, displayedComponents: .date)
            CashEditorAmountField(title: "Payment amount · EUR", value: $amount)
            CashEditorAmountField(title: "Cash set aside · EUR", value: $cashToProtect)
            Text("Set aside cash already allocated to this goal. A payment amount of zero removes the payment.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            do {
                let ledger = try CashFlowLedger(context: context).read()
                base = ledger.entries.first { $0.kind == .protection && $0.protection?.assetID == asset.id
                    && $0.protection?.goalID == goal.id }
                due = base?.protection?.due ?? goal.deadline
                if let existing = base?.protection {
                    amount = (existing.paymentAmount ?? existing.amount).formatted(.number.locale(locale))
                    cashToProtect = existing.amount.formatted(.number.locale(locale))
                } else {
                    cashToProtect = ledger.allocations(for: asset)[goal.id, default: 0].formatted(.number.locale(locale))
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let value = MoneyInputParser.parse(rawText: amount, currency: "EUR", locale: locale).amount?.value else {
            error = "Enter the payment amount in euros."
            return
        }
        guard value == 0 || MoneyInputParser.parse(rawText: cashToProtect, currency: "EUR", locale: locale).amount != nil else {
            error = "Enter how much cash is set aside for the payment."
            return
        }
        let cash = value == 0 ? 0 : (MoneyInputParser.parse(rawText: cashToProtect, currency: "EUR", locale: locale).amount?.value ?? 0)
        guard cash <= value else {
            error = "Cash set aside must be within the payment amount."
            return
        }
        do {
            try CashFlowLedger(context: context).commit(CashFlowRevision(
                kind: .protection, status: value > 0 ? .recorded : .cancelled,
                operationID: base?.operationID ?? UUID(), parentRevisionIDs: base.map { [$0.revisionID] } ?? [],
                entryKey: "cash-protection:\(asset.id):\(goal.id)",
                protection: CashFlowProtection(assetID: asset.id, goalID: goal.id, amount: cash, due: due, paymentAmount: value)
            ))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct CashEditorAmountField: View {
    let title: String
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline)
            TextField(title, text: $value, prompt: Text("0.00"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .frame(minHeight: 44)
                .accessibilityLabel(title)
        }
    }
}
