import SwiftData
import SwiftUI

struct CashFlowReplacementForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme

    let goalID: UUID?
    let cashAssetID: UUID?
    let suggestedAmount: Decimal?
    let fromPlan: Bool
    let sourceAssetID: UUID?
    let cashShortfall: Decimal?
    let planCurrency: String?

    private struct CashSelection: Equatable {
        let goalID: UUID?
        let assetID: UUID?
        let useReserve: Bool
        let refreshID: UUID
    }

    private struct PairSelection: Equatable {
        let cash: CashSelection
        let sourceID: UUID?
    }

    private enum SourceBalance {
        case known(Decimal)
        case unknown
    }

    private enum RefreshTarget: Equatable {
        case sources(CashSelection)
        case pair(PairSelection)
    }

    @State private var goals: [Goal] = []
    @State private var assets: [Asset] = []
    @State private var cashAllocations: [UUID: [UUID: Decimal]] = [:]
    @State private var goal: Goal?
    @State private var cash: Asset?
    @State private var source: Asset?
    @State private var useReserve = false
    @State private var input = ""
    @State private var editedAmount = false
    @State private var quote: CashReplacementQuote?
    @State private var previousQuote: CashReplacementQuote?
    @State private var previousAmount: Decimal?
    @State private var quotedSelection: PairSelection?
    @State private var protectedAmount: Decimal = 0
    @State private var sourceBalances: [UUID: SourceBalance] = [:]
    @State private var loadError: String?
    @State private var quoteError: String?
    @State private var suggestedSourceError: String?
    @State private var dirty = false
    @State private var busy = false
    @State private var waiting = false
    @State private var initialized = false
    @State private var refreshID = UUID()
    @State private var refreshTarget: RefreshTarget?
    @AccessibilityFocusState private var focusSource: Bool

    var body: some View {
        CashFlowForm(title: "Replace goal cash", dirty: dirty, busy: busy) {
            if let goal {
                Text(goal.name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            if let cash {
                CashFlowAmountField(
                    title: "Cash this frees up", currencyCode: cash.currency, icon: .cash,
                    input: Binding(get: { input }, set: {
                        input = $0
                        editedAmount = true
                        dirty = true
                    }),
                    emphasized: true
                )
                .designSystemCard(.featured)
            }
            selection
            if waiting {
                ProgressView("Checking balance and rate…").frame(maxWidth: .infinity)
            }
            if let quote, quotedSelection == pairSelection { assessment(quote) }
            if let error = loadError ?? quoteError ?? suggestedSourceError {
                CashFlowNotice(message: error, symbol: "exclamationmark.circle", warning: true)
                if loadError == nil, cash != nil, !cryptoAssets.isEmpty {
                    Button(source == nil ? "Refresh balances and rate" : "Refresh balance and rate") {
                        refreshID = UUID()
                        refreshTarget = source == nil ? .sources(cashSelection) : .pair(pairSelection)
                    }
                }
            }
            if let cash, let planCurrency, cash.currency.uppercased() != planCurrency {
                CashFlowNotice(message: "Only \(planCurrency) cash reduces this plan’s shortfall.")
            }
        } footer: {
            Button(busy ? "Checking…" : previousQuote == nil ? "Confirm replacement" : "Confirm new amount") {
                Task { await save() }
            }
            .buttonStyle(DesignSystemPrimaryButtonStyle())
            .disabled(busy || waiting || !isValidAmount)
            .accessibilityIdentifier("cashFlowConfirmReplacement")
        }
        .task { populateChoices() }
        .task(id: cashSelection) { await inspectSources() }
        .task(id: pairSelection) { await updateQuote() }
    }

    private var cryptoAssets: [Asset] {
        assets.filter(\.isCrypto).sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var availableGoals: [Goal] {
        goals.filter { $0.lifecycleStatus == .active && !cashAssets(for: $0).isEmpty }
    }

    private func cashAssets(for goal: Goal) -> [Asset] {
        assets.filter { cashAllocations[$0.id]?[goal.id] != nil }
            .sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var cashSelection: CashSelection {
        CashSelection(goalID: goal?.id, assetID: cash?.id,
                      useReserve: matchesPlanCurrency && useReserve, refreshID: refreshID)
    }

    private var pairSelection: PairSelection { PairSelection(cash: cashSelection, sourceID: source?.id) }

    private var matchesPlanCurrency: Bool {
        guard fromPlan, let planCurrency, let cash else { return false }
        return cash.currency.uppercased() == planCurrency
    }

    private var amount: Decimal? {
        guard let cash else { return nil }
        return MoneyInputParser.parse(rawText: input, currency: cash.currency, locale: locale).amount?.value
    }

    private var isValidAmount: Bool {
        guard let amount, let quote, quotedSelection == pairSelection else { return false }
        return amount > 0 && amount <= quote.maximumCash
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if goalID == nil {
                NavigationLink {
                    CashFlowPicker(title: "Choose a goal", items: availableGoals, selectedID: goal?.id,
                                   label: { $0.name }, detail: { _ in nil }) { setGoal($0) }
                } label: {
                    CashFlowPickerRow(label: "Goal", selection: goal?.name ?? "Select goal")
                }
                Divider()
            }
            if let goal {
                cashSelectionRow(for: goal)
                if let cash, protectedAmount > 0 {
                    AdaptiveSummaryRow(label: "Set aside for a payment", value: format(protectedAmount, cash.currency))
                }
                Divider()
            }
            sourceSelectionRow
            if matchesPlanCurrency, source != nil {
                Toggle("Use spending reserve", isOn: $useReserve)
                    .tint(DesignSystemColors.link(scheme))
                    .frame(minHeight: 44)
                    .onChange(of: useReserve) { _, _ in clearQuote() }
            }
        }
        .disabled(busy)
        .designSystemCard(.groupedFields)
    }

    @ViewBuilder
    private func cashSelectionRow(for goal: Goal) -> some View {
        let choices = cashAssets(for: goal)
        if choices.count > 1 {
            NavigationLink {
                CashFlowPicker(title: "Cash asset", items: choices, selectedID: cash?.id,
                               label: CashFlowText.asset, detail: { asset in
                    cashAllocations[asset.id]?[goal.id].map { format($0, asset.currency) }
                }) { setCash($0) }
            } label: {
                CashFlowPickerRow(label: "Cash asset", selection: cash.map(CashFlowText.asset) ?? "Select cash asset")
            }
            .accessibilityIdentifier("cashFlowReplacementCashAsset")
        } else if let cash {
            AdaptiveSummaryRow(label: "Cash asset", value: CashFlowText.asset(cash))
                .accessibilityIdentifier("cashFlowReplacementCashAsset")
        }
    }

    @ViewBuilder
    private var sourceSelectionRow: some View {
        if initialized, cryptoAssets.isEmpty, loadError == nil {
            CashFlowNotice(message: "Add a crypto asset to replace cash in this goal.", symbol: "tray")
        } else {
            NavigationLink {
                CashFlowPicker(title: "Crypto source", items: cryptoAssets, selectedID: source?.id,
                               label: CashFlowText.asset, detail: sourceDetail) { selected in
                    if source?.id != selected.id {
                        clearQuote()
                        source = selected
                    }
                    focusSource = true
                }
            } label: {
                CashFlowPickerRow(
                    label: "Crypto source", selection: source.map(CashFlowText.asset) ?? "Select crypto asset",
                    icon: .crypto
                )
            }
            .accessibilityFocused($focusSource)
            .accessibilityIdentifier("cashFlowReplacementSource")
        }
    }

    private func sourceDetail(_ asset: Asset) -> String? {
        switch sourceBalances[asset.id] {
        case .known(let balance):
            let label = cashSelection.useReserve ? "Available for replacement" : "Unallocated"
            return "\(label) · \(format(balance, asset.currency))"
        case .unknown:
            return "Balance unknown"
        case nil:
            return cash == nil ? "Choose a cash asset to check availability" : "Checking balance…"
        }
    }

    @ViewBuilder
    private func assessment(_ quote: CashReplacementQuote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let opening = previousQuote, let amount = previousAmount ?? self.amount {
                let oldCash = format(amount, opening.cashCurrency)
                let oldCrypto = format(opening.requiredSource(for: amount), opening.sourceCurrency)
                CashFlowNotice(
                    message: "The rate or available balance changed. The previous estimate was \(oldCash) for \(oldCrypto). Review the updated amounts and confirm again.",
                    symbol: "arrow.clockwise",
                    warning: true
                )
            }
            if quote.maximumCash <= 0 {
                CashFlowNotice(
                    message: quote.availableSource == 0
                        ? "No unallocated \(quote.sourceCurrency) is available for this replacement."
                        : "This source cannot free up the smallest amount in \(quote.cashCurrency).",
                    symbol: "exclamationmark.circle", warning: true
                )
            } else if let amount, amount > quote.maximumCash {
                CashFlowNotice(
                    message: "The most this source can free up is \(format(quote.maximumCash, quote.cashCurrency)).",
                    symbol: "exclamationmark.circle", warning: true
                )
                AdaptiveSummaryRow(
                    label: "\(quote.sourceCurrency) needed for the maximum",
                    value: format(quote.requiredSource(for: quote.maximumCash), quote.sourceCurrency)
                )
                Button("Use this amount") {
                    input = CashFlowText.input(quote.maximumCash, currencyCode: quote.cashCurrency, locale: locale)
                    editedAmount = true
                    dirty = true
                }
            }
            if let source, cashSelection.useReserve,
               let reserve = try? CashFlowService(context: context).reserve(asset: source), reserve > 0 {
                AdaptiveSummaryRow(label: "Spending reserve", value: format(reserve, source.currency))
            }
            if isValidAmount, let amount {
                AdaptiveSummaryRow(label: "\(quote.sourceCurrency) going to the goal",
                                   value: format(quote.requiredSource(for: amount), quote.sourceCurrency))
            }
            let rate = quote.rate.formatted(.number.precision(.significantDigits(2...8)).locale(locale))
            AdaptiveSummaryRow(label: "Estimated rate", value: "\(rate) \(quote.cashCurrency) per \(quote.sourceCurrency)")
            Text("Checked \(quote.observedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .designSystemCard(.groupedFields)

        if matchesPlanCurrency, let amount, isValidAmount, let cashShortfall {
            let remaining = max(0, cashShortfall - amount)
            if remaining == 0 {
                CashFlowNotice(message: "Cash covers planned spending", symbol: "checkmark.circle")
            } else {
                AdaptiveSummaryRow(label: "Still needed from exchange", value: format(remaining, quote.cashCurrency))
            }
        }
    }

}

extension CashFlowReplacementForm {
    private func setGoal(_ value: Goal) {
        goal = value
        let choices = cashAssets(for: value)
        let matching = choices.filter { $0.currency.uppercased() == planCurrency }
        let defaultCash = choices.first(where: { $0.id == cashAssetID })
            ?? (matching.count == 1 ? matching.first : nil)
            ?? (choices.count == 1 ? choices.first : nil)
        setCash(defaultCash)
    }

    private func setCash(_ asset: Asset?) {
        let previousCurrency = cash?.currency.uppercased() ?? planCurrency
        if previousCurrency != asset?.currency.uppercased(), asset != nil {
            input = ""
            editedAmount = false
        }
        cash = asset
        protectedAmount = 0
        sourceBalances = [:]
        clearQuote()
    }

    private func clearQuote() {
        quote = nil
        previousQuote = nil
        previousAmount = nil
        quotedSelection = nil
        quoteError = nil
        suggestedSourceError = nil
    }

    private func populateChoices() {
        guard !initialized else { return }
        initialized = true
        useReserve = fromPlan
        if let suggestedAmount, let planCurrency {
            input = CashFlowText.input(suggestedAmount, currencyCode: planCurrency, locale: locale)
        }
        do {
            goals = try context.fetch(FetchDescriptor<Goal>(sortBy: [SortDescriptor(\.name)]))
            assets = try context.fetch(FetchDescriptor<Asset>())
            let ledger = try CashFlowLedger(context: context).read()
            for asset in assets where asset.isOrdinaryCashFlowFiat {
                cashAllocations[asset.id] = ledger.allocations(for: asset)
            }
            if let goalID {
                guard let selected = goals.first(where: { $0.id == goalID }) else {
                    loadError = "This goal is unavailable. Reopen the goal and try again."
                    return
                }
                setGoal(selected)
                if selected.lifecycleStatus != .active {
                    loadError = "Cash can only be replaced in an active goal."
                } else if cashAssets(for: selected).isEmpty {
                    loadError = "No cash remains allocated to this goal."
                }
            } else if availableGoals.count == 1, let selected = availableGoals.first {
                setGoal(selected)
            } else if availableGoals.isEmpty {
                loadError = "No active goal has cash allocated."
            }
            source = cryptoAssets.first { $0.id == sourceAssetID }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func inspectSources() async {
        guard let goal, goal.lifecycleStatus == .active, let cash else { return }
        let request = cashSelection
        let service = CashFlowService(context: context)
        sourceBalances = [:]
        suggestedSourceError = nil
        let isRefresh = refreshTarget == .sources(request)
        if isRefresh { refreshTarget = nil }
        let candidates = cryptoAssets
        let fetchUncached = isRefresh || (source == nil && candidates.count == 1)
        var funded: [Asset] = []
        for candidate in candidates {
            do {
                try Task.checkCancellation()
                let balance = try await service.availableCrypto(
                    asset: candidate, useReserve: request.useReserve,
                    fetchUncachedBalance: fetchUncached
                )
                guard !Task.isCancelled, cashSelection == request else { return }
                sourceBalances[candidate.id] = .known(balance)
                if balance > 0 { funded.append(candidate) }
            } catch {
                guard !Task.isCancelled, cashSelection == request else { return }
                sourceBalances[candidate.id] = .unknown
            }
        }
        guard source == nil, quoteError == nil, funded.count == 1, let candidate = funded.first else {
            if source == nil, funded.isEmpty, !sourceBalances.isEmpty {
                let hasUnknown = sourceBalances.values.contains {
                    if case .unknown = $0 { return true }
                    return false
                }
                suggestedSourceError = hasUnknown
                    ? "Some crypto balances are unknown. Select a source or refresh the balances."
                    : "No unallocated crypto is available for this replacement."
            }
            return
        }
        do {
            let check = try await service.quote(
                source: candidate, cash: cash, goal: goal,
                useReserve: request.useReserve, refresh: isRefresh
            )
            guard !Task.isCancelled, cashSelection == request, source == nil else { return }
            if check.maximumCash > 0 {
                source = candidate
                applyQuote(check, for: pairSelection)
            } else {
                suggestedSourceError = "This crypto balance cannot free up the smallest cash amount."
            }
        } catch {
            guard !Task.isCancelled, cashSelection == request, source == nil else { return }
            suggestedSourceError = error.localizedDescription
        }
    }

    private func updateQuote() async {
        let request = pairSelection
        let isRefresh = refreshTarget == .pair(request)
        if isRefresh { refreshTarget = nil }
        let previous = quote
        if quotedSelection == request, quote != nil {
            waiting = false
            return
        }
        clearQuote()
        waiting = false
        guard let goal, goal.lifecycleStatus == .active, let cash else { return }
        let service = CashFlowService(context: context)
        do {
            let ledger = try service.ledger.read()
            protectedAmount = ledger.protected(for: cash.id, goalID: goal.id)
            guard try service.replacementCashCapacity(asset: cash, goal: goal, state: ledger) > 0 else {
                quoteError = protectedAmount > 0
                    ? "The available cash in this goal is set aside for a payment."
                    : "No available cash backs this goal’s allocation."
                return
            }
            guard let source else { return }
            waiting = true
            defer { if !Task.isCancelled, pairSelection == request { waiting = false } }
            let check = try await service.quote(
                source: source, cash: cash, goal: goal,
                useReserve: request.cash.useReserve, refresh: isRefresh
            )
            guard !Task.isCancelled, pairSelection == request else { return }
            applyQuote(check, for: request)
            if let previous, previous.rate != check.rate || previous.maximumCash != check.maximumCash {
                previousQuote = previous
            }
        } catch {
            guard !Task.isCancelled, pairSelection == request else { return }
            quoteError = error.localizedDescription
        }
    }

    private func applyQuote(_ check: CashReplacementQuote, for request: PairSelection) {
        quote = check
        quotedSelection = request
        if let source { sourceBalances[source.id] = .known(check.availableSource) }
        if !editedAmount, check.maximumCash > 0, input.isEmpty || (amount ?? 0) > check.maximumCash {
            input = CashFlowText.input(check.maximumCash, currencyCode: check.cashCurrency, locale: locale)
        }
    }

    private func save() async {
        guard let source, let cash, let goal, let amount, let quote, quotedSelection == pairSelection else { return }
        busy = true
        quoteError = nil
        defer { busy = false }
        do {
            try await CashFlowService(context: context).replaceCash(
                source: source, cash: cash, goal: goal, amount: amount,
                useReserve: cashSelection.useReserve, quote: quote
            )
            dismiss()
        } catch CashFlowServiceError.quoteChanged(let revised) {
            previousQuote = quote
            previousAmount = amount
            self.quote = revised
        } catch {
            quoteError = error.localizedDescription
            self.quote = nil
        }
    }

    private func format(_ amount: Decimal, _ currencyCode: String) -> String {
        CashFlowText.format(amount, currencyCode: currencyCode, locale: locale)
    }
}
