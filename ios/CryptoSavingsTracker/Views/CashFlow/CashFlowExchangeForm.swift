import SwiftData
import SwiftUI

struct CashFlowExchangeForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Query(sort: \Goal.name) private var goals: [Goal]
    @Query private var assets: [Asset]

    let assetID: UUID?
    let transactionID: UUID?
    let operationID: UUID?
    let preferredDestination: CashFlowDestination?
    let cashAssetID: UUID?

    enum ReceiptState: String, CaseIterable, Identifiable {
        case received = "Cash received"
        case awaiting = "Awaiting cash"

        var id: Self { self }
    }

    @State private var movements: [Transaction] = []
    @State private var entry: CashFlowRevision?
    @State private var source: Asset?
    @State private var cash: Asset?
    @State private var outgoing: Transaction?
    @State private var receipt: Transaction?
    @State private var sent = ""
    @State private var received = ""
    @State private var expected = ""
    @State private var sentAt = Date()
    @State private var receivedAt = Date()
    @State private var receiptState = ReceiptState.received
    @State private var parts: [CashFlowDestination: String] = [:]
    @State private var editSplit = false
    @State private var manualSplit = false
    @State private var showFee = false
    @State private var includeFee = false
    @State private var feeAsset: Asset?
    @State private var feeDestination = CashFlowDestination.unallocated
    @State private var fee = ""
    @State private var feeTransaction: Transaction?
    @State private var legacyDuplicates: [Transaction] = []
    @State private var legacyDuplicate: Transaction?
    @State private var duplicateBalance: Decimal?
    @State private var error: String?
    @State private var busy = false
    @State private var dirty = false
    @State private var showRemove = false
    @State private var initialized = false

    var body: some View {
        CashFlowForm(title: "Record exchange", dirty: dirty, busy: busy) {
            if entry?.status == .awaitingCash {
                CashFlowNotice(message: "Awaiting cash", symbol: "clock")
                if let expectedCash = entry?.expectedCash {
                    AdaptiveSummaryRow(label: "Expected cash", value: format(expectedCash, .eur))
                }
            }
            debitSection
            if !legacyDuplicates.isEmpty { duplicateDebitSection }
            receiptSection
            feeSection
            allocationSection
            if let error {
                CashFlowNotice(message: error, symbol: "exclamationmark.circle", warning: true)
            }
        } footer: {
            Button(busy ? "Saving…" : actionTitle) {
                Task { await save(draft: false) }
            }
            .buttonStyle(DesignSystemPrimaryButtonStyle())
            .disabled(busy || !canRecord)
            .accessibilityIdentifier("cashFlowRecordExchange")

            if entry == nil || entry?.status == .draft {
                Button("Save draft") { Task { await save(draft: true) } }
                    .disabled(busy || !canSaveDraft)
            }
            if entry != nil {
                Button("Remove record", role: .destructive) { showRemove = true }
                    .disabled(busy)
            }
        }
        .task { load() }
        .task(id: outgoing?.id) { loadLegacyDuplicates() }
        .task(id: legacyDuplicate?.id) { await loadDuplicateBalance() }
        .onChange(of: principalKey) { _, _ in suggestSplit() }
        .confirmationDialog("Remove exchange record?", isPresented: $showRemove, titleVisibility: .visible) {
            Button("Remove record", role: .destructive) { removeEntry() }
            Button("Keep record", role: .cancel) {}
        }
    }

    private var actionTitle: String {
        if receiptState == .awaiting { return "Record outgoing USDT" }
        return entry?.status == .recorded ? "Save correction" : "Record exchange"
    }

    private var sourceAssets: [Asset] {
        assets.filter { $0.currency.uppercased() == "USDT" }.sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var cashAssets: [Asset] {
        assets.filter(\.isManualEURCash)
            .sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var matchingMovements: [Transaction] {
        movements.filter { source == nil || $0.asset?.id == source?.id }
    }

    private var receipts: [Transaction] {
        (cash?.transactions ?? []).filter { $0.source == .manual && $0.amount > 0 }
            .sorted { $0.date > $1.date }
    }

    private var feeMovements: [Transaction] {
        (feeAsset?.transactions ?? []).filter { $0.amount < 0 && ($0.source == .manual || $0.isVerifiedOnChainMovement) }
            .sorted { $0.date > $1.date }
    }

    private var principalKey: String {
        [
            source?.id.uuidString ?? "", outgoing?.id.uuidString ?? "", sent,
            includeFee ? fee : "", feeTransaction?.id.uuidString ?? "", feeAsset?.id.uuidString ?? ""
        ].joined(separator: "|")
    }

    private var debit: Decimal? {
        if let outgoing {
            let total = CashFlowMath.decimal(abs(outgoing.amount))
            if includeFee, feeAsset?.id == source?.id, feeTransaction == nil {
                guard let parsedFee else { return nil }
                return total - parsedFee
            }
            return total
        }
        return CashFlowText.amount(sent, as: .usdt, locale: locale)
    }

    private var credit: Decimal? {
        receipt.map { CashFlowMath.decimal($0.amount) } ?? CashFlowText.amount(received, as: .eur, locale: locale)
    }

    private var parsedFee: Decimal? {
        guard let feeAsset else { return nil }
        return feeTransaction.map { CashFlowMath.decimal(abs($0.amount)) }
            ?? MoneyInputParser.parse(rawText: fee, currency: feeAsset.currency, locale: locale).amount?.value
    }

    private var split: [CashFlowExchangePart] {
        parts.compactMap { key, value in
            guard let amount = CashFlowText.amount(value, as: .usdt, locale: locale), amount > 0 else { return nil }
            return CashFlowExchangePart(destination: key, amount: amount)
        }
        .sorted { $0.destination.key < $1.destination.key }
    }

    private var splitTotal: Decimal { split.reduce(0) { $0 + $1.amount } }

    private var hasUnavailableLinks: Bool {
        (entry?.linkedMovementID != nil && outgoing == nil)
            || (entry?.linkedReceiptID != nil && receipt == nil)
            || (entry?.feeTransactionID != nil && feeTransaction == nil)
            || (entry?.legacyDuplicateDebitID != nil && legacyDuplicate == nil)
    }

    private var canSaveDraft: Bool {
        (operationID == nil || entry != nil)
            && source != nil && cash != nil && (debit ?? 0) > 0 && !hasUnavailableLinks
    }

    private var posted: Bool { entry?.status.affectsBalances == true }

    private var creditDate: Date {
        let calendar = Calendar.current
        if let receipt { return receipt.date }
        if calendar.isDate(receivedAt, inSameDayAs: sentAt) { return max(receivedAt, sentAt) }
        return receivedAt
    }

    private var canRecord: Bool {
        guard canSaveDraft, let debit, debit > 0,
              !hasInvalidParts, splitTotal == debit,
              !includeFee || (parsedFee ?? 0) > 0 else { return false }
        if receiptState == .awaiting {
            return expected.isEmpty || (CashFlowText.amount(expected, as: .eur, locale: locale) ?? 0) > 0
        }
        return (credit ?? 0) > 0 && creditDate >= sentAt
    }

    private var hasInvalidParts: Bool {
        parts.values.contains { !$0.isEmpty && CashFlowText.amount($0, as: .usdt, locale: locale) == nil }
    }

    private var debitSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let outgoing, let debit {
                CashFlowHero(
                    title: "USDT sent", amount: format(debit, .usdt), currency: .usdt,
                    detail: outgoing.date.formatted(date: .abbreviated, time: .omitted)
                )
            } else {
                CashFlowAmountField(title: "USDT sent", currency: .usdt, input: $sent, emphasized: true)
                    .onChange(of: sent) { _, _ in dirty = true }
                    .disabled(posted)
                DatePicker("Date sent", selection: $sentAt, in: ...Date(), displayedComponents: .date)
                    .onChange(of: sentAt) { _, _ in dirty = true }
                    .disabled(posted)
            }

            NavigationLink {
                CashFlowPicker(title: "USDT source", items: sourceAssets, selectedID: source?.id,
                               label: CashFlowText.asset, detail: { _ in nil }) { item in
                    if source?.id != item.id { outgoing = nil; manualSplit = false; parts = [:] }
                    source = item
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(label: "USDT source", selection: source.map(CashFlowText.asset) ?? "Select asset")
            }
            .disabled(outgoing != nil || posted)
            Divider()
            NavigationLink {
                CashFlowPicker(title: "Outgoing transaction", items: matchingMovements, selectedID: outgoing?.id,
                               label: CashFlowText.movement, detail: { $0.asset.map(CashFlowText.asset) }) { item in
                    chooseOutgoing(item)
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(label: "Transaction History", selection: outgoing.map(CashFlowText.movement) ?? "Link outgoing USDT")
            }
            .accessibilityIdentifier("cashFlowLinkOutgoing")
            .disabled(posted)
            if outgoing != nil && entry == nil && transactionID == nil {
                Button("Unlink transaction") { outgoing = nil; manualSplit = false; parts = [:]; dirty = true }
            }
        }
        .disabled(busy)
        .designSystemCard(.groupedFields)
    }

    private var receiptSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Receipt status", selection: $receiptState) {
                ForEach(ReceiptState.allCases) { state in Text(state.rawValue).tag(state) }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .onChange(of: receiptState) { _, _ in dirty = true }

            if receiptState == .awaiting {
                CashFlowAmountField(title: "Expected cash", currency: .eur, input: $expected, optional: true)
                    .onChange(of: expected) { _, _ in dirty = true }
                CashFlowNotice(message: "Cash becomes available when you record the receipt.", symbol: "clock")
            } else if let receipt, let credit {
                AdaptiveSummaryRow(label: "Cash received", value: format(credit, .eur))
                AdaptiveSummaryRow(label: "Date received", value: receipt.date.formatted(date: .abbreviated, time: .omitted))
            } else {
                CashFlowAmountField(title: "Cash received", currency: .eur, input: $received, emphasized: true)
                    .onChange(of: received) { _, _ in dirty = true }
                DatePicker("Date received", selection: $receivedAt, in: ...Date(), displayedComponents: .date)
                    .onChange(of: receivedAt) { _, _ in dirty = true }
                if creditDate < sentAt {
                    CashFlowNotice(message: "Choose a date on or after the USDT was sent.", symbol: "exclamationmark.circle", warning: true)
                }
            }

            Divider()
            NavigationLink {
                CashFlowPicker(title: "Cash asset", items: cashAssets, selectedID: cash?.id,
                               label: CashFlowText.asset, detail: { _ in nil }) { item in
                    if cash?.id != item.id { receipt = nil }
                    cash = item
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(label: "Cash asset", selection: cash.map(CashFlowText.asset) ?? "Select EUR cash asset")
            }
            if receiptState == .received, !receipts.isEmpty {
                Divider()
                NavigationLink {
                    CashFlowPicker(title: "Cash receipt", items: receipts, selectedID: receipt?.id,
                                   label: CashFlowText.movement, detail: { _ in nil }) { item in
                        receipt = item
                        receivedAt = item.date
                        dirty = true
                    }
                } label: {
                    CashFlowPickerRow(label: "Cash receipt", selection: receipt.map(CashFlowText.movement) ?? "Link existing receipt")
                }
                if receipt != nil && entry?.linkedReceiptID == nil {
                    Button("Unlink receipt") { receipt = nil; dirty = true }
                }
            }
        }
        .disabled(busy)
        .designSystemCard(.groupedFields)
    }

    private var duplicateDebitSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                CashFlowPicker(
                    title: "Duplicate manual debit", items: legacyDuplicates, selectedID: legacyDuplicate?.id,
                    label: CashFlowText.movement, detail: { _ in "Manually entered" }
                ) { item in
                    legacyDuplicate = item
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(
                    label: "Duplicate manual debit",
                    selection: legacyDuplicate.map(CashFlowText.movement) ?? "Link a debit already entered manually"
                )
            }
            if let legacyDuplicate, legacyDuplicate.id != entry?.legacyDuplicateDebitID {
                let amount = CashFlowMath.decimal(abs(legacyDuplicate.amount))
                CashFlowNotice(
                    message: "Recording this exchange offsets the manual debit by \(format(amount, .usdt))."
                )
                if let duplicateBalance {
                    AdaptiveSummaryRow(label: "Source balance", value: "\(format(duplicateBalance, .usdt)) → \(format(duplicateBalance + amount, .usdt))")
                }
                Button("Keep separate") {
                    self.legacyDuplicate = nil
                    dirty = true
                }
            }
        }
        .designSystemCard(.groupedFields)
    }

    private var feeSection: some View {
        DisclosureGroup("Network fee", isExpanded: $showFee) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Record a confirmed fee", isOn: $includeFee)
                    .frame(minHeight: 44)
                    .onChange(of: includeFee) { _, _ in dirty = true }
                if includeFee { feeFields }
            }
        }
        .disabled(busy)
        .designSystemCard(.groupedFields)
    }

    private var feeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
                NavigationLink {
                    CashFlowPicker(title: "Fee asset", items: assets, selectedID: feeAsset?.id,
                                   label: CashFlowText.asset, detail: { _ in nil }) { item in
                        feeAsset = item
                        feeTransaction = nil
                        feeDestination = .unallocated
                        dirty = true
                    }
                } label: {
                    CashFlowPickerRow(label: "Fee asset", selection: feeAsset.map(CashFlowText.asset) ?? "Select asset")
                }
                if let feeAsset {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Fee amount · \(feeAsset.currency)").font(.subheadline)
                        TextField("Fee amount", text: $fee, prompt: Text("0"))
                            .textFieldStyle(.roundedBorder)
                            .designSystemDecimalKeyboard()
                            .frame(minHeight: 44)
                            .monospacedDigit()
                            .disabled(feeTransaction != nil)
                            .onChange(of: fee) { _, _ in dirty = true }
                    }
                    if !feeMovements.isEmpty {
                        NavigationLink {
                            CashFlowPicker(title: "Fee transaction", items: feeMovements, selectedID: feeTransaction?.id,
                                           label: { feeMovementLabel($0) }, detail: { _ in nil }) { item in
                                feeTransaction = item
                                dirty = true
                            }
                        } label: {
                            CashFlowPickerRow(label: "Fee transaction", selection: feeTransaction.map(feeMovementLabel) ?? "Link existing fee transaction")
                        }
                        if feeTransaction != nil && entry?.feeTransactionID == nil {
                            Button("Unlink fee transaction") { feeTransaction = nil; dirty = true }
                        }
                    }
                    Picker("Fee paid from", selection: $feeDestination) {
                        Text("Unallocated").tag(CashFlowDestination.unallocated)
                        if feeAsset.id == source?.id {
                            Text("Spending reserve").tag(CashFlowDestination.reserve)
                        }
                        ForEach(feeAsset.allocatedGoals, id: \.id) { goal in
                            Text(goal.name).tag(CashFlowDestination.goal(goal.id))
                        }
                    }
                    .onChange(of: feeDestination) { _, _ in dirty = true }
                }
        }
    }

    private var allocationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editSplit || !split.isEmpty {
                DisclosureGroup("Split by allocation", isExpanded: $editSplit) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(destinations, id: \.self) { destination in
                            CashFlowAmountField(
                                title: title(destination), currency: .usdt, input: partInput(destination), optional: true
                            )
                        }
                        if let debit, splitTotal != debit {
                            CashFlowNotice(message: "The shares must add up to \(format(debit, .usdt)).",
                                           symbol: "exclamationmark.circle", warning: true)
                        }
                    }
                }
                .frame(minHeight: 44)
                if receiptState == .received, let credit, let debit, debit == splitTotal,
                   let euroSplit = try? CashFlowService(context: context).exchangePreview(parts: split, received: credit) {
                    ForEach(euroSplit) { part in
                        AdaptiveSummaryRow(label: title(part.destination), value: format(part.amount, .eur))
                    }
                } else {
                    ForEach(split) { part in
                        AdaptiveSummaryRow(label: title(part.destination), value: format(part.amount, .usdt))
                    }
                }
            } else if debit != nil {
                Button("Enter allocation split") { editSplit = true; manualSplit = true }
            }
        }
        .disabled(busy)
        .modifier(ExchangeAllocationCard(visible: editSplit || debit != nil))
    }

    private var destinations: [CashFlowDestination] {
        [.unallocated, .reserve] + goals.filter { $0.lifecycleStatus == .active || parts[.goal($0.id)] != nil }
            .map { .goal($0.id) }
    }

    private func title(_ destination: CashFlowDestination) -> String {
        switch destination {
        case .unallocated: "Unallocated"
        case .reserve: "Spending reserve"
        case .goal(let id): goals.first { $0.id == id }?.name ?? "Unavailable goal"
        }
    }

    private func partInput(_ destination: CashFlowDestination) -> Binding<String> {
        Binding(get: { parts[destination, default: ""] }, set: { value in
            manualSplit = true
            dirty = true
            parts[destination] = value
        })
    }

    private func chooseOutgoing(_ movement: Transaction) {
        outgoing = movement
        source = movement.asset
        sentAt = movement.date
        receivedAt = max(receivedAt, sentAt)
        parts = [:]
        manualSplit = false
        legacyDuplicate = nil
    }

    private func loadLegacyDuplicates() {
        guard let outgoing else {
            legacyDuplicates = []
            return
        }
        do {
            legacyDuplicates = try CashFlowService(context: context).matchingLegacyDebits(outgoing: outgoing)
            if let id = entry?.legacyDuplicateDebitID,
               let selected = source?.transactions?.first(where: { $0.id == id }) {
                legacyDuplicate = selected
                if !legacyDuplicates.contains(where: { $0.id == id }) { legacyDuplicates.append(selected) }
            }
        } catch {
            legacyDuplicates = []
            self.error = error.localizedDescription
        }
    }

    private func loadDuplicateBalance() async {
        duplicateBalance = nil
        guard let source, let legacyDuplicate, legacyDuplicate.id != entry?.legacyDuplicateDebitID else { return }
        let balance = try? await CashFlowService(context: context).currentBalance(asset: source)
        if !Task.isCancelled { duplicateBalance = balance }
    }

    private func suggestSplit() {
        guard !manualSplit else { return }
        guard let source, let debit, debit > 0 else {
            parts = [:]
            return
        }
        if let preferredDestination, entry == nil {
            parts = inputs([CashFlowExchangePart(destination: preferredDestination, amount: debit)])
            error = nil
            return
        }
        do {
            let proposed = try CashFlowService(context: context).exchangeParts(source: source, outgoing: outgoing, amount: debit)
            parts = inputs(proposed)
            error = nil
        } catch {
            self.error = error.localizedDescription
            editSplit = true
        }
    }

    private func load() {
        guard !initialized else { return }
        initialized = true
        do {
            let service = CashFlowService(context: context)
            movements = try service.movements(positive: false)
            let entries = try service.exchanges()
            if let existing = entries.first(where: { candidate in
                candidate.operationID == operationID
                    || (transactionID.map(candidate.referencedTransactionIDs.contains) ?? false)
            }) {
                restore(existing)
                return
            }
            if operationID != nil {
                error = "This exchange is unavailable. Review its sync status."
                return
            }
            source = sourceAssets.first { $0.id == assetID } ?? (sourceAssets.count == 1 ? sourceAssets.first : nil)
            cash = cashAssets.first(where: { $0.id == cashAssetID }) ?? (cashAssets.count == 1 ? cashAssets.first : nil)
            if let transactionID, let movement = movements.first(where: { $0.id == transactionID }) {
                chooseOutgoing(movement)
                suggestSplit()
            } else if transactionID != nil {
                error = "The outgoing transaction is unavailable. Find it in Transaction History."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func restore(_ value: CashFlowRevision) {
        entry = value
        source = sourceAssets.first { $0.id == value.subjectAssetID }
        cash = cashAssets.first { $0.id == value.cashAssetID }
        outgoing = movements.first { $0.id == value.linkedMovementID }
        receipt = receipts.first { $0.id == value.linkedReceiptID }
        legacyDuplicate = source?.transactions?.first { $0.id == value.legacyDuplicateDebitID }
        sentAt = value.movementDate ?? Date()
        receivedAt = value.cashDate ?? Date()
        sent = value.movementAmount.map { CashFlowText.input($0, as: .usdt, locale: locale) } ?? ""
        received = value.cashAmount.map { CashFlowText.input($0, as: .eur, locale: locale) } ?? ""
        expected = value.expectedCash.map { CashFlowText.input($0, as: .eur, locale: locale) } ?? ""
        feeAsset = assets.first { $0.id == value.feeAssetID }
        feeDestination = value.feeDestination ?? .unallocated
        if let feeAmount = value.feeAmount, let feeAsset {
            fee = feeAmount.formatted(.number.precision(.fractionLength(0...MoneyQuantizer.minorUnits(for: feeAsset.currency))).locale(locale))
            feeTransaction = feeMovements.first { $0.id == value.feeTransactionID }
            includeFee = true
        }
        parts = inputs(value.exchangeParts)
        manualSplit = !parts.isEmpty
        receiptState = value.status == .draft && value.cashAmount == nil && value.expectedCash != nil ? .awaiting : .received
        if hasUnavailableLinks {
            error = "Wait for the linked transactions to sync before editing this record."
        }
    }

    private func inputs(_ parts: [CashFlowExchangePart]) -> [CashFlowDestination: String] {
        Dictionary(uniqueKeysWithValues: parts.map { ($0.destination, CashFlowText.input($0.amount, as: .usdt, locale: locale)) })
    }

    private func save(draft: Bool) async {
        guard let source, let cash else { return }
        busy = true
        error = nil
        defer { busy = false }
        let confirmed = receiptState == .received && credit != nil
        let feeValue: CashFlowFee? = if includeFee, let feeAsset, let parsedFee {
            CashFlowFee(asset: feeAsset, amount: parsedFee, destination: feeDestination, transaction: feeTransaction)
        } else { nil }
        do {
            _ = try await CashFlowService(context: context).recordExchange(
                source: source, cash: cash, outgoing: outgoing, sent: debit ?? 0, sentAt: sentAt,
                receipt: confirmed ? receipt : nil, received: confirmed ? credit : nil,
                receivedAt: confirmed ? creditDate : nil, expectedCash: CashFlowText.amount(expected, as: .eur, locale: locale),
                parts: split, existing: entry, draft: draft, fee: feeValue, legacyDuplicateDebit: legacyDuplicate
            )
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func removeEntry() {
        guard let entry else { return }
        do {
            try CashFlowService(context: context).cancel(entry)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func format(_ amount: Decimal, _ currency: CashFlowCurrency) -> String {
        CashFlowText.format(amount, as: currency, locale: locale)
    }

    private func feeMovementLabel(_ movement: Transaction) -> String {
        let currency = movement.asset?.currency ?? ""
        let amount = CashFlowMath.decimal(abs(movement.amount))
        let formatted = amount.formatted(
            .number.precision(.fractionLength(0...MoneyQuantizer.minorUnits(for: currency))).locale(locale)
        )
        return "\(formatted) \(currency) · \(movement.date.formatted(date: .abbreviated, time: .omitted))"
    }
}

private struct ExchangeAllocationCard: ViewModifier {
    let visible: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if visible { content.designSystemCard(.groupedFields) }
    }
}
