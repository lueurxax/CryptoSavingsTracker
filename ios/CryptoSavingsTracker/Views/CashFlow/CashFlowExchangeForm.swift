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
    let preferredCashCurrency: String?

    enum ReceiptState: String, CaseIterable, Identifiable {
        case received = "Cash received"
        case awaiting = "Awaiting cash"

        var id: Self { self }
    }

    @State private var movements: [Transaction] = []
    @State private var entry: CashFlowRevision?
    @State private var sourceSelection: AssetSelection?
    @State private var cashSelection: AssetSelection?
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
    @State private var feeSelection: AssetSelection?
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
                if let expectedCash = entry?.expectedCash, let cash, entry?.cashAssetID == cash.id {
                    AdaptiveSummaryRow(label: "Expected cash", value: format(expectedCash, cash))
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
        } primaryAction: {
            Button(busy ? "Saving…" : actionTitle) {
                Task { await save(draft: false) }
            }
            .disabled(busy || !canRecord)
            .accessibilityIdentifier("cashFlowRecordExchange")
        } additionalActions: {
            #if os(macOS)
            HStack(spacing: DesignSystemSpacing.row) {
                Spacer()
                exchangeActions
            }
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.vertical, DesignSystemSpacing.compact)
            #elseif os(iOS)
            VStack(spacing: DesignSystemSpacing.compact) {
                exchangeActions
            }
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.vertical, DesignSystemSpacing.compact)
            #else
            exchangeActions
            #endif
        }
        .task { load() }
        .task(id: outgoing?.id) { loadLegacyDuplicates() }
        .task(id: legacyDuplicate?.id) { await loadDuplicateBalance() }
        .onChange(of: principalInput) { _, _ in suggestSplit() }
        .confirmationDialog("Remove exchange record?", isPresented: $showRemove, titleVisibility: .visible) {
            Button("Remove record", role: .destructive) { removeEntry() }
            Button("Keep record", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var exchangeActions: some View {
        if entry == nil || entry?.status == .draft {
            Button("Save draft") { Task { await save(draft: true) } }
                .disabled(busy || !canSaveDraft)
                #if os(macOS)
                .designSystemSecondaryButton()
                #endif
        }
        if entry != nil {
            Button("Remove record", role: .destructive) { showRemove = true }
                .disabled(busy)
                #if os(macOS)
                .designSystemSecondaryButton()
                #endif
        }
    }

    private var actionTitle: String {
        if receiptState == .awaiting { return "Record outgoing crypto" }
        return entry?.status == .recorded ? "Save correction" : "Record exchange"
    }

    private struct AssetSelection: Equatable {
        let id: UUID
        let currency: String

        init(_ asset: Asset) {
            id = asset.id
            currency = asset.currency.uppercased()
        }

        func matches(_ asset: Asset) -> Bool {
            id == asset.id && currency == asset.currency.uppercased()
        }
    }

    private var source: Asset? { assets.first { $0.isCrypto && sourceSelection?.matches($0) == true } }

    private var cash: Asset? { assets.first { $0.isManualFiatCash && cashSelection?.matches($0) == true } }

    private var feeAsset: Asset? { assets.first { feeSelection?.matches($0) == true } }

    private var sourceAssets: [Asset] {
        assets.filter(\.isCrypto).sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var cashAssets: [Asset] {
        assets.filter(\.isManualFiatCash).sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var matchingMovements: [Transaction] {
        movements.filter { sourceSelection == nil || $0.asset?.id == sourceSelection?.id }
    }

    private var receipts: [Transaction] {
        (cash?.transactions ?? []).filter { $0.source == .manual && $0.amount > 0 }
            .sorted { $0.date > $1.date }
    }

    private var feeMovements: [Transaction] {
        (feeAsset?.transactions ?? []).filter { $0.amount < 0 && ($0.source == .manual || $0.isVerifiedOnChainMovement) }
            .sorted { $0.date > $1.date }
    }

    private struct PrincipalInput: Equatable {
        let source: AssetSelection?
        let cash: AssetSelection?
        let amount: String
        let outgoingID: UUID?
        let includesFee: Bool
        let feeAsset: AssetSelection?
        let fee: String
        let feeTransactionID: UUID?
    }

    private var principalInput: PrincipalInput {
        PrincipalInput(
            source: source.map(AssetSelection.init), cash: cash.map(AssetSelection.init),
            amount: sent, outgoingID: outgoing?.id,
            includesFee: includeFee, feeAsset: feeAsset.map(AssetSelection.init),
            fee: fee, feeTransactionID: feeTransaction?.id
        )
    }

    private var debit: Decimal? {
        guard let source else { return nil }
        if let outgoing {
            let total = CashFlowMath.decimal(abs(outgoing.amount))
            if includeFee, feeAsset?.id == source.id, feeTransaction == nil {
                guard let parsedFee else { return nil }
                return total - parsedFee
            }
            return total
        }
        return CashFlowText.amount(sent, currencyCode: source.currency, locale: locale)
    }

    private var credit: Decimal? {
        guard let cash else { return nil }
        return receipt.map { CashFlowMath.decimal($0.amount) }
            ?? CashFlowText.amount(received, currencyCode: cash.currency, locale: locale)
    }

    private var expectedCash: Decimal? {
        guard let cash else { return nil }
        return CashFlowText.amount(expected, currencyCode: cash.currency, locale: locale)
    }

    private var parsedFee: Decimal? {
        guard let feeAsset else { return nil }
        return feeTransaction.map { CashFlowMath.decimal(abs($0.amount)) }
            ?? CashFlowText.amount(fee, currencyCode: feeAsset.currency, locale: locale)
    }

    private var split: [CashFlowExchangePart] {
        guard let source else { return [] }
        return parts.compactMap { key, value in
            guard let amount = CashFlowText.amount(value, currencyCode: source.currency, locale: locale),
                  amount > 0 else { return nil }
            return CashFlowExchangePart(destination: key, amount: amount)
        }
        .sorted { $0.destination.key < $1.destination.key }
    }

    private var splitTotal: Decimal { split.reduce(0) { $0 + $1.amount } }

    private var hasUnavailableLinks: Bool {
        (entry?.feeAssetID != nil && feeAsset == nil)
            || (entry?.linkedMovementID != nil && outgoing == nil)
            || (entry?.linkedReceiptID != nil && receipt == nil)
            || (entry?.feeTransactionID != nil && feeTransaction == nil)
            || (entry?.legacyDuplicateDebitID != nil && legacyDuplicate == nil)
            || (outgoing != nil && outgoing?.asset?.id != source?.id)
            || (receipt != nil && receipt?.asset?.id != cash?.id)
            || (feeTransaction != nil && feeTransaction?.asset?.id != feeAsset?.id)
            || (legacyDuplicate != nil && legacyDuplicate?.asset?.id != source?.id)
    }

    private var canSaveDraft: Bool {
        guard operationID == nil || entry != nil,
              source != nil, cash != nil, let debit, debit > 0,
              !hasUnavailableLinks, !hasInvalidParts,
              !includeFee || (parsedFee ?? 0) > 0 else { return false }
        if receiptState == .awaiting { return expected.isEmpty || (expectedCash ?? 0) > 0 }
        return (received.isEmpty && receipt == nil) || ((credit ?? 0) > 0 && creditDate >= sentAt)
    }

    private var posted: Bool { entry?.status.affectsBalances == true }

    private var creditDate: Date {
        let calendar = Calendar.current
        if let receipt { return receipt.date }
        if calendar.isDate(receivedAt, inSameDayAs: sentAt) { return max(receivedAt, sentAt) }
        return receivedAt
    }

    private var canRecord: Bool {
        guard canSaveDraft, let debit, splitTotal == debit else { return false }
        return receiptState == .awaiting || (credit ?? 0) > 0
    }

    private var hasInvalidParts: Bool {
        guard let source else { return !parts.isEmpty }
        return parts.values.contains {
            !$0.isEmpty && CashFlowText.amount($0, currencyCode: source.currency, locale: locale) == nil
        }
    }
}

private extension CashFlowExchangeForm {
    var debitSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                CashFlowPicker(title: "Crypto source", items: sourceAssets, selectedID: sourceSelection?.id,
                               label: CashFlowText.asset, detail: { _ in nil }, onSelect: chooseSource)
            } label: {
                CashFlowPickerRow(label: "Crypto source", selection: source.map(CashFlowText.asset) ?? "Select asset")
            }
            .accessibilityIdentifier("cashFlowExchangeSource")
            .disabled(outgoing != nil || posted)
            Divider()
            if let outgoing, let source, let debit {
                CashFlowHero(
                    title: "Crypto sent", amount: format(debit, source), icon: .crypto,
                    detail: outgoing.date.formatted(date: .abbreviated, time: .omitted)
                )
            } else {
                CashFlowAmountField(
                    title: "Crypto sent", currencyCode: source?.currency, icon: .crypto, input: $sent, emphasized: true
                )
                .onChange(of: sent) { _, _ in dirty = true }
                .disabled(posted || source == nil || outgoing != nil)
                DatePicker("Date sent", selection: $sentAt, in: ...Date(), displayedComponents: .date)
                    .onChange(of: sentAt) { _, _ in dirty = true }
                    .disabled(posted || source == nil || outgoing != nil)
            }
            Divider()
            NavigationLink {
                CashFlowPicker(title: "Outgoing transaction", items: matchingMovements, selectedID: outgoing?.id,
                               label: CashFlowText.movement, detail: { $0.asset.map(CashFlowText.asset) }) { item in
                    chooseOutgoing(item)
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(label: "Transaction History", selection: outgoing.map(CashFlowText.movement) ?? "Link outgoing crypto")
            }
            .accessibilityIdentifier("cashFlowLinkOutgoing")
            .disabled(posted)
            if outgoing != nil && entry == nil && transactionID == nil {
                Button("Unlink transaction") {
                    outgoing = nil
                    legacyDuplicate = nil
                    clearSplit()
                    dirty = true
                }
            }
        }
        .disabled(busy)
        .designSystemCard(.groupedFields)
    }

    var receiptSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                CashFlowPicker(title: "Cash asset", items: cashAssets, selectedID: cashSelection?.id,
                               label: CashFlowText.asset, detail: { _ in nil }, onSelect: chooseCash)
            } label: {
                CashFlowPickerRow(label: "Cash asset", selection: cash.map(CashFlowText.asset) ?? "Select fiat cash asset")
            }
            .accessibilityIdentifier("cashFlowExchangeCashAsset")
            .disabled(entry?.status == .recorded)
            Divider()
            Picker("Receipt status", selection: $receiptState) {
                ForEach(ReceiptState.allCases) { state in Text(state.rawValue).tag(state) }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .onChange(of: receiptState) { _, _ in dirty = true }
            .disabled(entry?.status == .recorded)

            if receiptState == .awaiting {
                CashFlowAmountField(
                    title: "Expected cash", currencyCode: cash?.currency, icon: .cash, input: $expected, optional: true
                )
                .onChange(of: expected) { _, _ in dirty = true }
                .disabled(cash == nil)
                CashFlowNotice(message: "Cash becomes available when you record the receipt.", symbol: "clock")
            } else if let receipt, let cash, let credit {
                AdaptiveSummaryRow(label: "Cash received", value: format(credit, cash))
                AdaptiveSummaryRow(label: "Date received", value: receipt.date.formatted(date: .abbreviated, time: .omitted))
            } else {
                CashFlowAmountField(
                    title: "Cash received", currencyCode: cash?.currency, icon: .cash, input: $received, emphasized: true
                )
                .onChange(of: received) { _, _ in dirty = true }
                .disabled(cash == nil)
                DatePicker("Date received", selection: $receivedAt, in: ...Date(), displayedComponents: .date)
                    .onChange(of: receivedAt) { _, _ in dirty = true }
                    .disabled(cash == nil)
                if creditDate < sentAt {
                    CashFlowNotice(message: "Choose a date on or after you sent the crypto.",
                                   symbol: "exclamationmark.circle", warning: true)
                }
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

    var duplicateDebitSection: some View {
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
            if let legacyDuplicate, let source, legacyDuplicate.id != entry?.legacyDuplicateDebitID {
                let amount = CashFlowMath.decimal(abs(legacyDuplicate.amount))
                CashFlowNotice(
                    message: "Recording this exchange offsets the manual debit by \(format(amount, source))."
                )
                if let duplicateBalance {
                    AdaptiveSummaryRow(label: "Source balance", value: "\(format(duplicateBalance, source)) → \(format(duplicateBalance + amount, source))")
                }
                Button("Keep separate") {
                    self.legacyDuplicate = nil
                    dirty = true
                }
            }
        }
        .designSystemCard(.groupedFields)
    }

    var feeSection: some View {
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

    var feeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                CashFlowPicker(title: "Fee asset", items: assets, selectedID: feeSelection?.id,
                               label: CashFlowText.asset, detail: { _ in nil }) { item in
                    guard feeSelection?.matches(item) != true else { return }
                    feeSelection = AssetSelection(item)
                    fee = ""
                    feeTransaction = nil
                    feeDestination = .unallocated
                    dirty = true
                }
            } label: {
                CashFlowPickerRow(label: "Fee asset", selection: feeAsset.map(CashFlowText.asset) ?? "Select asset")
            }
            if let feeAsset {
                if feeTransaction != nil, let parsedFee {
                    AdaptiveSummaryRow(label: "Fee amount", value: format(parsedFee, feeAsset))
                } else {
                    CashFlowAmountField(
                        title: "Fee amount", currencyCode: feeAsset.currency,
                        icon: feeAsset.isCrypto ? .crypto : .cash, input: $fee
                    )
                    .onChange(of: fee) { _, _ in dirty = true }
                }
                if !feeMovements.isEmpty {
                    NavigationLink {
                        CashFlowPicker(title: "Fee transaction", items: feeMovements, selectedID: feeTransaction?.id,
                                       label: CashFlowText.movement, detail: { _ in nil }) { item in
                            feeTransaction = item
                            dirty = true
                        }
                    } label: {
                        CashFlowPickerRow(label: "Fee transaction", selection: feeTransaction.map(CashFlowText.movement) ?? "Link existing fee transaction")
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

    var allocationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source, editSplit || !split.isEmpty {
                DisclosureGroup("Split by allocation", isExpanded: $editSplit) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(destinations, id: \.self) { destination in
                            CashFlowAmountField(
                                title: title(destination), currencyCode: source.currency, icon: .crypto,
                                input: partInput(destination), optional: true
                            )
                        }
                        if let debit, splitTotal != debit {
                            CashFlowNotice(message: "The shares must add up to \(format(debit, source)).",
                                           symbol: "exclamationmark.circle", warning: true)
                        }
                    }
                }
                .frame(minHeight: 44)
                if receiptState == .received, let cash, let credit, let debit, debit == splitTotal,
                   let cashSplit = try? CashFlowService(context: context).exchangePreview(
                       parts: split, received: credit, sourceCurrency: source.currency, cashCurrency: cash.currency
                   ) {
                    ForEach(cashSplit) { part in
                        AdaptiveSummaryRow(label: title(part.destination), value: format(part.amount, cash))
                    }
                } else {
                    ForEach(split) { part in
                        AdaptiveSummaryRow(label: title(part.destination), value: format(part.amount, source))
                    }
                }
            } else if debit != nil {
                Button("Enter allocation split") { editSplit = true; manualSplit = true }
            }
        }
        .disabled(busy)
        .modifier(ExchangeAllocationCard(visible: editSplit || debit != nil))
    }

    var destinations: [CashFlowDestination] {
        [.unallocated, .reserve] + goals.filter { $0.lifecycleStatus == .active || parts[.goal($0.id)] != nil }
            .map { .goal($0.id) }
    }

    func title(_ destination: CashFlowDestination) -> String {
        switch destination {
        case .unallocated: "Unallocated"
        case .reserve: "Spending reserve"
        case .goal(let id): goals.first { $0.id == id }?.name ?? "Unavailable goal"
        }
    }

    func partInput(_ destination: CashFlowDestination) -> Binding<String> {
        Binding(get: { parts[destination, default: ""] }, set: { value in
            manualSplit = true
            dirty = true
            parts[destination] = value
        })
    }
}

private extension CashFlowExchangeForm {
    func chooseSource(_ asset: Asset) {
        guard sourceSelection?.matches(asset) != true else { return }
        if let previousSource = sourceSelection, previousSource.id == feeSelection?.id {
            includeFee = false
            feeSelection = nil
            fee = ""
            feeTransaction = nil
            feeDestination = .unallocated
        }
        sourceSelection = AssetSelection(asset)
        sent = ""
        outgoing = nil
        legacyDuplicate = nil
        clearSplit()
        dirty = true
    }

    func chooseCash(_ asset: Asset) {
        guard cashSelection?.matches(asset) != true else { return }
        cashSelection = AssetSelection(asset)
        receipt = nil
        received = ""
        expected = ""
        receivedAt = Date()
        dirty = true
    }

    func chooseOutgoing(_ movement: Transaction) {
        guard let asset = movement.asset, asset.isCrypto else { return }
        if sourceSelection?.matches(asset) != true { chooseSource(asset) }
        outgoing = movement
        sentAt = movement.date
        receivedAt = max(receivedAt, sentAt)
        clearSplit()
        legacyDuplicate = nil
    }

    func clearSplit() {
        parts = [:]
        manualSplit = false
    }

    func loadLegacyDuplicates() {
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

    func loadDuplicateBalance() async {
        duplicateBalance = nil
        guard let source, let legacyDuplicate, legacyDuplicate.id != entry?.legacyDuplicateDebitID else { return }
        let balance = try? await CashFlowService(context: context).currentBalance(asset: source)
        if !Task.isCancelled { duplicateBalance = balance }
    }

    func suggestSplit() {
        guard !manualSplit else { return }
        guard let source, let debit, debit > 0 else {
            parts = [:]
            return
        }
        if let preferredDestination, entry == nil,
           preferredCashCurrency == nil || cash?.currency.uppercased() == preferredCashCurrency {
            parts = inputs([CashFlowExchangePart(destination: preferredDestination, amount: debit)], currency: source.currency)
            error = nil
            return
        }
        do {
            let proposed = try CashFlowService(context: context).exchangeParts(source: source, outgoing: outgoing, amount: debit)
            parts = inputs(proposed, currency: source.currency)
            error = nil
        } catch {
            parts = [:]
            self.error = error.localizedDescription
            editSplit = true
        }
    }

    func load() {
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
            sourceSelection = initialSelection(for: assetID, in: sourceAssets)
            let planCash = cashAssets.filter { $0.currency.uppercased() == preferredCashCurrency }
            cashSelection = initialSelection(for: cashAssetID, in: planCash.isEmpty ? cashAssets : planCash)
            if let transactionID, let movement = movements.first(where: { $0.id == transactionID }) {
                chooseOutgoing(movement)
                dirty = false
                suggestSplit()
            } else if transactionID != nil {
                error = "The outgoing transaction is unavailable. Find it in Transaction History."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func initialSelection(for assetID: UUID?, in choices: [Asset]) -> AssetSelection? {
        if let assetID {
            return choices.first { $0.id == assetID }.map(AssetSelection.init)
        }
        return choices.count == 1 ? choices.first.map(AssetSelection.init) : nil
    }

    func restore(_ value: CashFlowRevision) {
        entry = value
        sourceSelection = sourceAssets.first { $0.id == value.subjectAssetID }.map(AssetSelection.init)
        cashSelection = cashAssets.first { $0.id == value.cashAssetID }.map(AssetSelection.init)
        outgoing = movements.first { $0.id == value.linkedMovementID }
        receipt = receipts.first { $0.id == value.linkedReceiptID }
        legacyDuplicate = source?.transactions?.first { $0.id == value.legacyDuplicateDebitID }
        sentAt = value.movementDate ?? Date()
        receivedAt = value.cashDate ?? Date()
        if let source, let sentAmount = value.movementAmount {
            sent = CashFlowText.input(sentAmount, currencyCode: source.currency, locale: locale)
        }
        if let cash {
            received = value.cashAmount.map { CashFlowText.input($0, currencyCode: cash.currency, locale: locale) } ?? ""
            expected = value.expectedCash.map { CashFlowText.input($0, currencyCode: cash.currency, locale: locale) } ?? ""
        }
        feeSelection = assets.first { $0.id == value.feeAssetID }.map(AssetSelection.init)
        feeDestination = value.feeDestination ?? .unallocated
        if let feeAmount = value.feeAmount, let feeAsset {
            fee = CashFlowText.input(feeAmount, currencyCode: feeAsset.currency, locale: locale)
            feeTransaction = feeMovements.first { $0.id == value.feeTransactionID }
            includeFee = true
        }
        if let source { parts = inputs(value.exchangeParts, currency: source.currency) }
        manualSplit = !parts.isEmpty
        receiptState = value.status == .draft && value.cashAmount == nil && value.expectedCash != nil ? .awaiting : .received
        if source == nil || cash == nil || hasUnavailableLinks {
            error = "Wait for the assets and linked transactions to sync before editing this record."
        }
    }

    func inputs(_ parts: [CashFlowExchangePart], currency: String) -> [CashFlowDestination: String] {
        Dictionary(uniqueKeysWithValues: parts.map {
            ($0.destination, CashFlowText.input($0.amount, currencyCode: currency, locale: locale))
        })
    }

    func save(draft: Bool) async {
        guard draft ? canSaveDraft : canRecord, let source, let cash, let debit else { return }
        busy = true
        error = nil
        defer { busy = false }
        let confirmed = receiptState == .received && credit != nil
        let feeValue: CashFlowFee? = if includeFee, let feeAsset, let parsedFee {
            CashFlowFee(asset: feeAsset, amount: parsedFee, destination: feeDestination, transaction: feeTransaction)
        } else { nil }
        do {
            _ = try await CashFlowService(context: context).recordExchange(
                source: source, cash: cash, outgoing: outgoing, sent: debit, sentAt: sentAt,
                receipt: confirmed ? receipt : nil, received: confirmed ? credit : nil,
                receivedAt: confirmed ? creditDate : nil, expectedCash: expectedCash,
                parts: split, existing: entry, draft: draft, fee: feeValue, legacyDuplicateDebit: legacyDuplicate
            )
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removeEntry() {
        guard let entry else { return }
        do {
            try CashFlowService(context: context).cancel(entry)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func format(_ amount: Decimal, _ asset: Asset) -> String {
        CashFlowText.format(amount, currencyCode: asset.currency, locale: locale)
    }

}

private struct ExchangeAllocationCard: ViewModifier {
    let visible: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if visible { content.designSystemCard(.groupedFields) }
    }
}
