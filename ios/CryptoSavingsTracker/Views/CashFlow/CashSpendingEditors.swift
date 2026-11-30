import SwiftData
import SwiftUI

@MainActor
struct CashEditorSheet<Content: View>: View {
    let title: String
    let action: String
    let error: String?
    var isSaving = false
    let onSave: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystemSpacing.section) {
                    VStack(alignment: .leading, spacing: DesignSystemSpacing.row, content: content)
                        .designSystemCard(.groupedFields)
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(DesignSystemColors.error(scheme))
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    #if !os(iOS) && !os(macOS)
                    saveButton
                        .buttonStyle(DesignSystemPrimaryButtonStyle())
                    #endif
                }
                .padding(DesignSystemLayout.contentInset)
                .frame(maxWidth: 500)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(scheme))
            .navigationTitle(title)
            #if os(iOS) || os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                DesignSystemSheetActions(allowsDefaultAction: false) {
                    cancelButton
                } primary: {
                    saveButton
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
            }
            #endif
        }
        #if os(iOS)
        .presentationCornerRadius(DesignSystemLayout.sheetCornerRadius)
        #elseif os(macOS)
        .frame(minWidth: 440, minHeight: 330)
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel") { dismiss() }
    }

    private var saveButton: some View {
        Button(action, action: onSave)
            .disabled(isSaving)
    }
}

@MainActor
struct CashSpendingSettingsSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Query private var assets: [Asset]
    @State private var currency: String?
    @State private var amount = ""
    @State private var through = Date()
    @State private var error: String?
    @State private var base: CashFlowRevision?

    private var availableCurrencies: [String] {
        var codes = Set(assets.filter(\.isManualFiatCash).map { $0.currency.uppercased() })
        if let existingCode = base?.planSettings?.currency { codes.insert(existingCode) }
        return codes.sorted()
    }

    private var currencyBinding: Binding<String?> {
        Binding(get: { currency }, set: { selected in
            guard selected != currency else { return }
            currency = selected
            amount = ""
            error = nil
        })
    }

    var body: some View {
        CashEditorSheet(title: "Planned spending", action: "Save plan", error: error, onSave: save) {
            DatePicker("Plan through", selection: $through, in: Calendar.current.startOfDay(for: Date())...,
                       displayedComponents: .date)
            Picker("Cash currency", selection: currencyBinding) {
                Text("Select currency").tag(String?.none)
                ForEach(availableCurrencies, id: \.self) { code in Text(code).tag(Optional(code)) }
            }
            .accessibilityIdentifier("cashPlanCurrency")
            CashEditorAmountField(title: "Everyday spending", currency: currency, value: $amount)
                .disabled(currency == nil)
            Text("Enter what you still need through this date. Goal payments are tracked separately.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            do {
                let ledger = try CashFlowLedger(context: context).read()
                base = ledger.entries.first { $0.kind == .plan }
                if let settings = ledger.settings {
                    through = max(Calendar.current.startOfDay(for: Date()), settings.through)
                    currency = settings.currency
                    amount = CashFlowText.input(settings.spending, currencyCode: settings.currency, locale: locale)
                } else if availableCurrencies.count == 1 {
                    currency = availableCurrencies.first
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let currency, availableCurrencies.contains(currency), Asset.isFiatCurrency(currency) else {
            error = "Select a cash currency for this plan."
            return
        }
        guard let value = CashFlowText.amount(amount, currencyCode: currency, locale: locale) else {
            error = "Enter a valid amount in \(currency)."
            return
        }
        do {
            try CashFlowLedger(context: context).commit(CashFlowRevision(
                kind: .plan, status: .recorded, operationID: base?.operationID ?? UUID(),
                parentRevisionIDs: base.map { [$0.revisionID] } ?? [],
                entryKey: "cash-flow-plan",
                planSettings: CashFlowPlanSettings(through: through, spending: value, currencyCode: currency)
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
    private struct CashObservation {
        let amount: Decimal
        let currency: String
        let baseStateToken: String
    }

    @State private var observed: CashObservation?
    @State private var error: String?
    @State private var operationID = UUID()

    private var cash: [Asset] {
        assets.filter(\.isManualFiatCash).sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }
    private var asset: Asset? { cash.first { $0.id == assetID } }

    var body: some View {
        CashEditorSheet(title: "Check cash on hand", action: "Save cash count", error: error, onSave: save) {
            Picker("Cash asset", selection: $assetID) {
                Text("Select asset").tag(UUID?.none)
                ForEach(cash) { Text(CashFlowText.asset($0)).tag(Optional($0.id)) }
            }
            CashEditorAmountField(title: "Total cash on hand", currency: asset?.currency, value: $amount)
                .disabled(observed == nil)
            Text("Include cash set aside for goals.").font(.footnote).foregroundStyle(.secondary)
            if let observed, let asset, asset.currency == observed.currency {
                AdaptiveSummaryRow(label: "Tracked cash", value: format(observed.amount, currency: observed.currency))
                if let count = CashFlowText.amount(amount, currencyCode: observed.currency, locale: locale),
                   count != observed.amount {
                    AdaptiveSummaryRow(
                        label: "Difference", value: format(count - observed.amount, currency: observed.currency)
                    )
                    if let ledger = try? CashFlowLedger(context: context).read() {
                        adjustmentFields(asset: asset, count: count, ledger: ledger)
                    }
                }
            }
        }
        .onAppear { if cash.count == 1 { assetID = cash.first?.id } }
        .onChange(of: assetID) { _, _ in selectAsset() }
        .onChange(of: asset?.currency) { _, _ in selectAsset() }
    }

    private func selectAsset() {
        reductions.removeAll()
        amount = ""
        observed = nil
        error = nil
        guard let asset else { return }
        do {
            let store = CashFlowLedger(context: context)
            let cash = try observation(for: asset, store: store)
            observed = cash
            amount = CashFlowText.input(cash.amount, currencyCode: cash.currency, locale: locale)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func observation(for asset: Asset, store: CashFlowLedger) throws -> CashObservation {
        let ledger = try store.read()
        guard !ledger.unavailable, !ledger.blockedAssetIDs.contains(asset.id),
              asset.storedManualBalance.isFinite else { throw CashFlowLedgerError.unavailable }
        let exact = CashFlowMath.decimal(asset.storedManualBalance) + ledger.balanceDelta(for: asset.id)
        let normalized = MoneyQuantizer.normalize(exact, currency: asset.currency, mode: .halfUp).value
        return CashObservation(amount: normalized, currency: asset.currency,
                               baseStateToken: try store.baseStateToken(for: [asset.id]))
    }

    private func format(_ amount: Decimal, currency: String) -> String {
        CashFlowText.format(amount, currencyCode: currency, locale: locale)
    }

    @ViewBuilder
    private func adjustmentFields(asset: Asset, count: Decimal, ledger: CashFlowLedgerState) -> some View {
        let allocated = ledger.allocations(for: asset)
        let shortfall = allocated.values.reduce(0, +) - count
        if shortfall > 0 {
            Text("Choose which goals to reduce by a total of \(format(shortfall, currency: asset.currency)).")
                .font(.footnote)
            ForEach(goals.filter {
                allocated[$0.id, default: 0] > ledger.protected(for: asset.id, goalID: $0.id)
            }) { goal in
                CashEditorAmountField(title: "Reduce \(goal.name)", currency: asset.currency, value: Binding(
                    get: { reductions[goal.id, default: "0"] }, set: { reductions[goal.id] = $0 }
                ))
            }
        }
    }

    private func save() {
        guard let asset, let observed, asset.currency == observed.currency,
              let value = CashFlowText.amount(amount, currencyCode: observed.currency, locale: locale) else {
            error = "Select a cash asset and enter the amount counted."
            return
        }
        do {
            let store = CashFlowLedger(context: context)
            let current = try observation(for: asset, store: store)
            guard observed.baseStateToken == current.baseStateToken else {
                self.observed = current
                error = "Tracked cash changed. Check the new difference, then confirm again."
                return
            }
            let ledger = try store.read()
            let assignments = ledger.allocations(for: asset)
            let allocated = assignments.values.reduce(0, +)
            let totalReduction = max(0, allocated - value)
            let now = Date()
            var changes: [CashFlowAllocationDelta] = []
            if totalReduction > 0 {
                for (goalID, input) in reductions {
                    let replaceable = assignments[goalID, default: 0] - ledger.protected(for: asset.id, goalID: goalID)
                    guard let reduction = CashFlowText.amount(input, currencyCode: current.currency, locale: locale),
                          reduction <= replaceable else {
                        error = "Enter reductions within each goal’s cash available after protected payments."
                        return
                    }
                    if reduction > 0 {
                        changes.append(CashFlowAllocationDelta(
                            assetID: asset.id, goalID: goalID, amount: -reduction, date: now
                        ))
                    }
                }
                guard -changes.map(\.amount).reduce(0, +) == totalReduction else {
                    let total = format(totalReduction, currency: current.currency)
                    error = "The reductions must add up to \(total). Review protected payments if needed."
                    return
                }
            }
            try store.commit(CashFlowRevision(
                kind: .cashCount, status: .recorded, operationID: operationID,
                entryKey: "cash-count:\(operationID)", allocationDeltas: changes, balanceDeltas: [
                    CashFlowBalanceDelta(assetID: asset.id, amount: value - current.amount, date: now)
                ], subjectAssetID: asset.id, cashAmount: value, cashDate: now, baseStateToken: current.baseStateToken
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
    @State private var currency: String?
    @State private var base: CashFlowRevision?
    @State private var error: String?

    var body: some View {
        CashEditorSheet(title: "Set aside cash for a payment", action: "Save payment", error: error, onSave: save) {
            Text(goal.name).font(.headline)
            DatePicker("Payment date", selection: $due, displayedComponents: .date)
            CashEditorAmountField(title: "Payment amount", currency: currency, value: $amount)
            CashEditorAmountField(title: "Cash set aside", currency: currency, value: $cashToProtect)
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
                currency = asset.currency
                if let existing = base?.protection {
                    amount = CashFlowText.input(
                        existing.paymentAmount ?? existing.amount, currencyCode: asset.currency, locale: locale
                    )
                    cashToProtect = CashFlowText.input(existing.amount, currencyCode: asset.currency, locale: locale)
                } else {
                    let available = ledger.allocations(for: asset)[goal.id, default: 0]
                    cashToProtect = CashFlowText.input(available, currencyCode: asset.currency, locale: locale)
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let currency, asset.currency == currency, asset.isManualFiatCash else {
            error = "The cash asset changed. Reopen the payment to review it."
            return
        }
        guard let value = CashFlowText.amount(amount, currencyCode: currency, locale: locale) else {
            error = "Enter the payment amount in \(currency)."
            return
        }
        let protected = CashFlowText.amount(cashToProtect, currencyCode: currency, locale: locale)
        guard value == 0 || protected != nil else {
            error = "Enter how much cash is set aside for the payment."
            return
        }
        let cash = value == 0 ? 0 : protected ?? 0
        guard cash <= value else {
            error = "Cash set aside must be within the payment amount."
            return
        }
        do {
            try CashFlowLedger(context: context).commit(CashFlowRevision(
                kind: .protection, status: value > 0 ? .recorded : .cancelled,
                operationID: base?.operationID ?? UUID(), parentRevisionIDs: base.map { [$0.revisionID] } ?? [],
                entryKey: "cash-protection:\(asset.id):\(goal.id)",
                protection: CashFlowProtection(
                    assetID: asset.id, goalID: goal.id, amount: cash, due: due, paymentAmount: value
                )
            ))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct CashEditorAmountField: View {
    let title: String
    let currency: String?
    @Binding var value: String

    private var label: String { currency.map { "\(title) · \($0.uppercased())" } ?? title }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).accessibilityHidden(true)
            TextField(label, text: $value, prompt: Text("0"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .frame(minHeight: 44)
                .accessibilityLabel(label)
        }
    }
}
