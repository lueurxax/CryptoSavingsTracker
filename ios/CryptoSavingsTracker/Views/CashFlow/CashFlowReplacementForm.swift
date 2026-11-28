import SwiftData
import SwiftUI

struct CashFlowReplacementForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale

    let goalID: UUID?
    let cashAssetID: UUID?
    let suggestedAmount: Decimal?
    let fromPlan: Bool
    let sourceAssetID: UUID?
    let cashShortfall: Decimal?

    @State private var goals: [Goal] = []
    @State private var assets: [Asset] = []
    @State private var cashAllocations: [UUID: [UUID: Decimal]] = [:]
    @State private var goal: Goal?
    @State private var cash: Asset?
    @State private var source: Asset?
    @State private var useReserve = false
    @State private var input = ""
    @State private var quote: CashReplacementQuote?
    @State private var previousQuote: CashReplacementQuote?
    @State private var previousAmount: Decimal?
    @State private var quotedSelection: String?
    @State private var protectedAmount: Decimal = 0
    @State private var balances: [UUID: Decimal] = [:]
    @State private var checkedSources: Set<UUID> = []
    @State private var error: String?
    @State private var dirty = false
    @State private var busy = false
    @State private var waiting = false
    @State private var initialized = false
    @State private var refreshID = UUID()
    @AccessibilityFocusState private var focusSource: Bool

    var body: some View {
        CashFlowForm(title: "Replace goal cash with USDT", dirty: dirty, busy: busy) {
            if let goal {
                Text(goal.name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            CashFlowAmountField(
                title: "Cash this frees up", currency: .eur,
                input: Binding(get: { input }, set: { input = $0; dirty = true }),
                emphasized: true
            )
                .cashFlowCard(emphasized: true)
            selection
            if waiting {
                ProgressView("Checking balances and rate…").frame(maxWidth: .infinity)
            }
            if let quote, quotedSelection == selectionID { assessment(quote) }
            if let error {
                CashFlowNotice(message: error, symbol: "exclamationmark.circle", warning: true)
                if source != nil {
                    Button("Refresh rate and balance") { refreshID = UUID() }
                }
            }
        } footer: {
            Button(busy ? "Checking…" : previousQuote == nil ? "Confirm replacement" : "Confirm new amount") {
                Task { await save() }
            }
            .buttonStyle(CashFlowPrimaryButtonStyle())
            .disabled(busy || waiting || quote == nil || !isValidAmount)
            .accessibilityIdentifier("cashFlowConfirmReplacement")
        }
        .task { populateChoices() }
        .task(id: selectionID) { await updateQuote() }
    }

    private var usdtAssets: [Asset] {
        assets.filter { $0.currency.caseInsensitiveCompare("USDT") == .orderedSame }
            .sorted { CashFlowText.asset($0) < CashFlowText.asset($1) }
    }

    private var availableGoals: [Goal] {
        goals.filter { $0.lifecycleStatus == .active && !cashAssets(for: $0).isEmpty }
    }

    private func cashAssets(for goal: Goal) -> [Asset] {
        assets.filter { cashAllocations[$0.id]?[goal.id] != nil }
    }

    private var selectionID: String {
        [goal?.id.uuidString ?? "", cash?.id.uuidString ?? "", source?.id.uuidString ?? "", String(useReserve),
         refreshID.uuidString].joined(separator: "|")
    }
    private var amount: Decimal? { CashFlowText.amount(input, as: .eur, locale: locale) }
    private var isValidAmount: Bool {
        guard let amount, let quote, quotedSelection == selectionID else { return false }
        return amount > 0 && amount <= quote.maximumCash
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if goalID == nil {
                NavigationLink {
                    CashFlowPicker(title: "Choose a goal", items: availableGoals, selectedID: goal?.id,
                                   label: { $0.name }, detail: { _ in nil }) { newGoal in
                        setGoal(newGoal)
                    }
                } label: {
                    CashFlowPickerRow(label: "Goal", selection: goal?.name ?? "Select goal")
                }
                Divider()
            }
            if let goal {
                if cashAssetID != nil, let cash {
                    AdaptiveSummaryRow(label: "Cash asset", value: CashFlowText.asset(cash))
                } else {
                    NavigationLink {
                        CashFlowPicker(title: "Cash asset", items: cashAssets(for: goal), selectedID: cash?.id,
                                       label: CashFlowText.asset, detail: {
                            format(cashAllocations[$0.id]?[goal.id] ?? 0, .eur)
                        }) { newCash in
                            cash = newCash
                            quote = nil
                        }
                    } label: {
                        CashFlowPickerRow(label: "Cash asset", selection: cash.map(CashFlowText.asset) ?? "Select asset")
                    }
                }
                if protectedAmount > 0 {
                    AdaptiveSummaryRow(label: "Set aside for a payment", value: format(protectedAmount, .eur))
                }
                Divider()
            }
            NavigationLink {
                CashFlowPicker(title: "USDT source", items: usdtAssets, selectedID: source?.id,
                               label: CashFlowText.asset, detail: sourceDetail) { selection in
                    source = selection
                    quote = nil
                    focusSource = true
                }
            } label: {
                CashFlowPickerRow(
                    label: "USDT source", selection: source.map(CashFlowText.asset) ?? "Select asset",
                    currency: .usdt
                )
            }
            .accessibilityFocused($focusSource)
            .accessibilityIdentifier("cashFlowReplacementSource")
            if fromPlan {
                Toggle("Use spending reserve", isOn: $useReserve)
                    .tint(CashFlowTheme.amber)
                    .frame(minHeight: 44)
                    .onChange(of: useReserve) { _, _ in quote = nil }
            }
        }
        .disabled(busy)
        .cashFlowCard()
    }

    private func sourceDetail(_ asset: Asset) -> String? {
        if let balance = balances[asset.id] {
            return "\(useReserve ? "Available for replacement" : "Unallocated") · \(CashFlowText.format(balance, as: .usdt, locale: locale))"
        }
        return checkedSources.contains(asset.id) ? "Balance unknown" : nil
    }

    @ViewBuilder
    private func assessment(_ quote: CashReplacementQuote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let opening = previousQuote, let amount = previousAmount ?? self.amount {
                let oldPair = "\(format(amount, .eur)) for \(format(requiredUSDT(amount, rate: opening.rate), .usdt))"
                CashFlowNotice(
                    message: "The rate or available balance changed. Review the previous estimate of \(oldPair) and confirm again.",
                    symbol: "arrow.clockwise",
                    warning: true
                )
            }
            if let amount, amount > quote.maximumCash {
                CashFlowNotice(
                    message: "The most this source can free up is \(format(quote.maximumCash, .eur)).",
                    symbol: "exclamationmark.circle",
                    warning: true
                )
                if quote.maximumCash > 0 {
                    AdaptiveSummaryRow(
                        label: "USDT needed for the maximum",
                        value: format(requiredUSDT(quote.maximumCash, rate: quote.rate), .usdt)
                    )
                    Button("Use this amount") {
                        input = CashFlowText.input(quote.maximumCash, as: .eur, locale: locale)
                        dirty = true
                    }
                }
            }
            if let source, useReserve,
               let reserve = try? CashFlowService(context: context).reserve(asset: source), reserve > 0 {
                AdaptiveSummaryRow(label: "Spending reserve · USDT", value: format(reserve, .usdt))
            }
            if isValidAmount, let amount {
                AdaptiveSummaryRow(label: "USDT going to the goal", value: format(requiredUSDT(amount, rate: quote.rate), .usdt))
            }
            let rate = quote.rate.formatted(.currency(code: "EUR").precision(.fractionLength(2...6)).locale(locale))
            AdaptiveSummaryRow(label: "Estimated rate", value: "\(rate) per USDT")
            Text("Checked \(quote.observedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .cashFlowCard()

        if let amount, isValidAmount, let cashShortfall {
            let remaining = max(0, cashShortfall - amount)
            if remaining == 0 {
                CashFlowNotice(message: "Cash covers planned spending", symbol: "checkmark.circle")
            } else {
                AdaptiveSummaryRow(label: "Still needed from exchange", value: format(remaining, .eur))
            }
        }
    }

    private func setGoal(_ value: Goal) {
        goal = value
        quote = nil
        protectedAmount = 0
        let available = cashAssets(for: value)
        cash = available.first(where: { $0.id == cashAssetID })
            ?? (cashAssetID == nil && available.count == 1 ? available.first : nil)
    }

    private func populateChoices() {
        guard !initialized else { return }
        initialized = true
        useReserve = fromPlan
        if let suggestedAmount { input = CashFlowText.input(suggestedAmount, as: .eur, locale: locale) }
        do {
            goals = try context.fetch(FetchDescriptor<Goal>(sortBy: [SortDescriptor(\.name)]))
            assets = try context.fetch(FetchDescriptor<Asset>())
            let ledger = try CashFlowLedger(context: context).read()
            for asset in assets where asset.isManualEURCash {
                cashAllocations[asset.id] = ledger.allocations(for: asset)
            }
            if let goalID {
                guard let selected = goals.first(where: { $0.id == goalID }) else {
                    error = "This goal is unavailable. Reopen the goal and try again."
                    return
                }
                setGoal(selected)
                if selected.lifecycleStatus != .active {
                    error = "Cash can only be replaced in an active goal."
                } else if cashAssets(for: selected).isEmpty || (cashAssetID != nil && cash == nil) {
                    error = "No cash remains allocated to this goal from this cash asset."
                }
            } else if availableGoals.count == 1, let selected = availableGoals.first {
                setGoal(selected)
            }
            source = usdtAssets.first { $0.id == sourceAssetID }
        } catch {
            self.error = error.localizedDescription
        }
        dirty = false
    }

    private func updateQuote() async {
        guard let goal, goal.lifecycleStatus == .active, let cash else { return }
        let service = CashFlowService(context: context)
        let requestID = selectionID
        let previous = quote
        quote = nil
        previousQuote = nil
        previousAmount = nil
        error = nil
        waiting = true
        defer { if !Task.isCancelled { waiting = false } }
        do {
            let ledger = try service.ledger.read()
            protectedAmount = ledger.protected(for: cash.id, goalID: goal.id)
            guard try service.replacementCashCapacity(asset: cash, goal: goal, state: ledger) > 0 else {
                error = protectedAmount > 0
                    ? "The available cash in this goal is set aside for a payment."
                    : "No available cash backs this goal’s allocation."
                return
            }
            let selected: Asset
            if let source {
                selected = source
            } else {
                var available: [UUID: Decimal] = [:]
                var eligible: [Asset] = []
                for candidate in usdtAssets {
                    try Task.checkCancellation()
                    guard let check = try? await service.quote(source: candidate, cash: cash, goal: goal, useReserve: useReserve) else {
                        continue
                    }
                    available[candidate.id] = check.availableUSDT
                    if check.maximumCash > 0 { eligible.append(candidate) }
                }
                try Task.checkCancellation()
                balances = available
                checkedSources = Set(usdtAssets.map(\.id))
                if eligible.count == 1, let first = eligible.first {
                    source = first
                }
                return
            }

            let check = try await service.quote(source: selected, cash: cash, goal: goal, useReserve: useReserve)
            try Task.checkCancellation()
            quote = check
            quotedSelection = requestID
            if let previous, previous.rate != check.rate || previous.maximumCash != check.maximumCash {
                previousQuote = previous
            }
            balances[selected.id] = check.availableUSDT
            checkedSources.insert(selected.id)
            if !dirty, check.maximumCash > 0,
               input.isEmpty || (amount ?? 0) > check.maximumCash {
                input = CashFlowText.input(check.maximumCash, as: .eur, locale: locale)
                dirty = false
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let source, let cash, let goal, let amount, let quote, quotedSelection == selectionID else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await CashFlowService(context: context).replaceCash(
                source: source, cash: cash, goal: goal, amount: amount, useReserve: useReserve, quote: quote
            )
            dismiss()
        } catch {
            receiveSaveError(error, old: quote, amount: amount)
        }
    }

    private func receiveSaveError(_ error: Error, old: CashReplacementQuote, amount: Decimal) {
        if case CashFlowServiceError.quoteChanged(let revised) = error {
            previousQuote = old
            previousAmount = amount
            quote = revised
        } else {
            self.error = error.localizedDescription
            quote = nil
        }
    }

    private func format(_ amount: Decimal, _ currency: CashFlowCurrency) -> String {
        CashFlowText.format(amount, as: currency, locale: locale)
    }

    private func requiredUSDT(_ amount: Decimal, rate: Decimal) -> Decimal {
        guard rate > 0 else { return 0 }
        return MoneyQuantizer.normalize(amount / rate, currency: "USDT", mode: .up).value
    }
}
