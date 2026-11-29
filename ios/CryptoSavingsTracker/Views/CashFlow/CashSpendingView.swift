import SwiftData
import SwiftUI

@MainActor
struct DashboardCashSpendingCard: View {
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Query private var assets: [Asset]
    @Query private var revisions: [CashFlowRevisionRecord]
    @State private var showsPlan = false

    var body: some View {
        let ledger = CashFlowLedger.projected(in: context)
        let data = CashSpendingData(assets: assets, ledger: ledger)
        if !revisions.isEmpty || assets.contains(where: { $0.isOrdinaryCashFlowFiat || $0.isCrypto }) {
            VStack(alignment: .leading, spacing: 12) {
                CashFlowValue(
                    title: "Cash available to spend",
                    amount: data.availableText(locale: locale),
                    icon: .cash,
                    amountFont: .title2.bold()
                )
                .accessibilityElement(children: .combine)

                Button("View cash plan") { showsPlan = true }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("dashboardCashPlan")
            }
            .designSystemCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("portfolioCashCard")
            // NAV-MOD: MOD-01
            .sheet(isPresented: $showsPlan) { CashSpendingSheet() }
        }
    }
}

@MainActor
struct CashSpendingSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Query private var assets: [Asset]
    @Query private var goals: [Goal]
    @Query private var revisions: [CashFlowRevisionRecord]
    @State private var route: CashFlowRoute?
    @State private var showsSettings = false
    @State private var showsCount = false
    @State private var showsEntries = false
    @State private var reserveBalances: [UUID: Decimal] = [:]
    @State private var rateEvidence: [String: ExchangeRateSnapshotEvidence] = [:]
    @State private var refreshing = false
    @State private var refreshID = UUID()

    var body: some View {
        let ledger = CashFlowLedger.projected(in: context)
        let data = CashSpendingData(assets: assets, ledger: ledger)
        let rates = currentRates(cashCurrency: data.spendingCurrency)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let settings = ledger.settings, let cash = data.cashAvailable,
                       Calendar.current.compare(settings.through, to: Date(), toGranularity: .day) != .orderedAscending {
                        let forecast = CashSpendingForecast.calculate(
                            spending: settings.spending,
                            cashAvailable: cash,
                            reserveValue: data.reserveValue(rates: rates, verified: reserveBalances, through: settings.through),
                            payments: data.payments(goals: goals, rates: rates, verified: reserveBalances),
                            through: settings.through
                        )
                        forecastCard(forecast, settings: settings, data: data, rates: rates)
                    } else {
                        CashFlowHero(
                            title: "Cash available to spend",
                            amount: data.availableText(locale: locale),
                            icon: .cash
                        )
                        if !ledger.conflicts.isEmpty {
                            primaryButton("Review cash operations") { showsEntries = true }
                        } else if !ledger.unavailable {
                            primaryButton("Enter planned spending") { showsSettings = true }
                        }
                    }
                    if !ledger.conflicts.isEmpty {
                        Label("Some cash operations need review.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(DesignSystemColors.warning(scheme))
                    }
                    if data.manualFiatAssets.isEmpty {
                        Text("Add a manually tracked cash asset to track cash on hand.")
                            .foregroundStyle(.secondary)
                    }
                    managementActions(data: data)
                }
                .padding(20)
                .frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(scheme))
            .navigationTitle("Cash plan")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $route) { CashFlowSheet(route: $0) }
            .sheet(isPresented: $showsSettings) { CashSpendingSettingsSheet() }
            .sheet(isPresented: $showsCount) { CashOnHandSheet() }
            .sheet(isPresented: $showsEntries) { CashOperationHistorySheet() }
            .task(id: revisions.map(\.persistentModelID)) {
                await refreshEvidence(data: data)
            }
            .refreshable { await refreshEvidence(data: data) }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 580, minHeight: 480, idealHeight: 640)
        #endif
    }

    @ViewBuilder
    private func forecastCard(
        _ forecast: CashSpendingForecast,
        settings: CashFlowPlanSettings,
        data: CashSpendingData,
        rates: [String: Decimal]
    ) -> some View {
        if let funding = forecast.fundingShortfall, funding > 0 {
            CashFlowHero(title: "Funding shortfall", amount: CashFlowText.format(funding, currencyCode: settings.currency, locale: locale))
        } else if forecast.cashShortfall > 0 {
            CashFlowHero(title: "Cash shortfall", amount: CashFlowText.format(forecast.cashShortfall, currencyCode: settings.currency, locale: locale), icon: .cash)
        } else {
            CashFlowHero(title: "Cash covers planned spending", amount: CashFlowText.format(forecast.cashAvailable, currencyCode: settings.currency, locale: locale), icon: .cash)
        }
        VStack(spacing: 12) {
            AdaptiveSummaryRow(label: "Plan through", value: settings.through.formatted(date: .abbreviated, time: .omitted))
            AdaptiveSummaryRow(label: "Planned spending", value: CashFlowText.format(forecast.spending, currencyCode: settings.currency, locale: locale))
            if forecast.cashShortfall > 0 {
                AdaptiveSummaryRow(label: "Cash available to spend", value: CashFlowText.format(forecast.cashAvailable, currencyCode: settings.currency, locale: locale))
                ProgressView(value: NSDecimalNumber(decimal: forecast.cashAvailable).doubleValue,
                             total: NSDecimalNumber(decimal: forecast.spending).doubleValue)
                    .tint(DesignSystemColors.emphasis(scheme))
                    .accessibilityHidden(true)
            }
            ForEach(data.reserveByCurrency.keys.sorted(), id: \.self) { currency in
                AdaptiveSummaryRow(
                    label: "Spending reserve",
                    value: CashFlowText.format(data.reserveByCurrency[currency, default: 0],
                                               currencyCode: currency, locale: locale)
                )
            }
            if forecast.cashShortfall > 0, forecast.fundingShortfall == nil {
                Label("Refresh balances and the exchange rate to check funding.", systemImage: "arrow.clockwise")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .designSystemCard(.groupedFields)
        nextAction(forecast, data: data, rates: rates)
    }

    @ViewBuilder
    private func nextAction(
        _ forecast: CashSpendingForecast, data: CashSpendingData, rates: [String: Decimal]
    ) -> some View {
        if !data.ledger.conflicts.isEmpty || data.awaitsPlannedCash {
            primaryButton("Review cash operations") { showsEntries = true }
        } else if forecast.cashShortfall > 0 {
            if forecast.fundingShortfall == nil {
                primaryButton(refreshing ? "Refreshing…" : "Refresh balances and rate") {
                    Task { await refreshEvidence(data: data) }
                }
                .disabled(refreshing)
            } else if let funding = forecast.fundingShortfall, funding > 0 {
                primaryButton("Review plan") { showsSettings = true }
            } else if let suggestion = data.replacement(
                shortfall: forecast.cashShortfall, rates: rates, verified: reserveBalances, goals: goals
            ) {
                primaryButton("Replace goal cash") { route = suggestion }
            } else {
                primaryButton("Record exchange") {
                    route = data.exchange(through: data.ledger.settings?.through ?? Date(), rates: rates,
                                          shortfall: forecast.cashShortfall, verified: reserveBalances)
                }
            }
        }
    }

    private func managementActions(data: CashSpendingData) -> some View {
        Menu("Cash options", systemImage: "ellipsis.circle") {
            if !data.cryptoAssets.isEmpty {
                Button("Allocate salary") { route = .salary() }
            }
            Button("Edit planned spending") { showsSettings = true }
            Button("Check cash on hand") { showsCount = true }.disabled(data.manualFiatAssets.isEmpty)
            Button("Cash operation history") { showsEntries = true }
            Button("Record exchange") { route = .exchange() }
        }
        .platformTouchTarget()
        .accessibilityIdentifier("cashPlanOptions")
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(DesignSystemPrimaryButtonStyle())
    }

    private func currentRates(cashCurrency: String?) -> [String: Decimal] {
        guard let cashCurrency else { return [:] }
        return rateEvidence.compactMapValues { evidence in
            guard evidence.to == cashCurrency, let timestamp = evidence.timestamp,
                  abs(Date(timeIntervalSinceReferenceDate: Double(bitPattern: timestamp)).timeIntervalSinceNow) < 300
            else { return nil }
            let rate = CashFlowMath.decimal(Double(bitPattern: evidence.rate))
            return !rate.isNaN && rate > 0 ? rate : nil
        }
    }

    private func refreshEvidence(data: CashSpendingData) async {
        let id = UUID()
        refreshID = id
        refreshing = true
        rateEvidence = [:]
        reserveBalances = [:]
        defer { if refreshID == id { refreshing = false } }
        guard let currency = data.spendingCurrency, let through = data.ledger.settings?.through else { return }
        let candidates = data.fundingSources(through: through)
        let service = CashFlowService(context: context)
        let rateService = ExchangeRateService.shared
        let codes = Set(candidates.map { $0.currency.uppercased() })
        for code in codes.sorted() {
            let evidence = try? await rateService.cashReplacementRate(from: code, to: currency, refresh: false)
            guard !Task.isCancelled, refreshID == id else { return }
            rateEvidence[code] = evidence
        }
        for asset in candidates {
            let amount = try? await service.currentBalance(asset: asset, refresh: true)
            guard !Task.isCancelled, refreshID == id else { return }
            reserveBalances[asset.id] = amount
        }
    }
}

@MainActor
struct CashSpendingData {
    let assets: [Asset]
    let ledger: CashFlowLedgerState

    var manualFiatAssets: [Asset] { assets.filter(\.isOrdinaryCashFlowFiat) }
    var cryptoAssets: [Asset] { assets.filter(\.isCrypto) }

    var spendingCurrency: String? {
        if let settings = ledger.settings { return settings.currency }
        let codes = Set(manualFiatAssets.map { $0.currency.uppercased() })
        return codes.count == 1 ? codes.first : nil
    }

    var cashAssets: [Asset] { manualFiatAssets.filter { $0.currency.uppercased() == spendingCurrency } }

    var reserveByCurrency: [String: Decimal] {
        cryptoAssets.reduce(into: [:]) { totals, asset in
            let amount = ledger.reserve(for: asset.id)
            if amount > 0 { totals[asset.currency.uppercased(), default: 0] += amount }
        }
    }

    var cashAvailable: Decimal? {
        guard !cashAssets.isEmpty, !ledger.unavailable,
              cashAssets.allSatisfy({ !ledger.blockedAssetIDs.contains($0.id) && $0.currentAmount.isFinite }) else {
            return nil
        }
        return cashAssets.reduce(0) { total, asset in
            let allocated = ledger.allocations(for: asset).values.reduce(0, +)
            return total + max(0, Self.decimal(asset.currentAmount, currency: asset.currency) - allocated)
        }
    }

    var awaitsPlannedCash: Bool {
        let ids = Set(cashAssets.map(\.id))
        return ledger.entries.contains {
            $0.kind == .exchange && $0.status == .awaitingCash && $0.cashAssetID.map(ids.contains) == true
        }
    }

    func availableText(locale: Locale) -> String {
        guard let spendingCurrency else { return "Choose a spending currency" }
        guard let cashAvailable else { return "Balance unknown" }
        return CashFlowText.format(cashAvailable, currencyCode: spendingCurrency, locale: locale)
    }

    private var planProtections: [CashFlowProtection] {
        let ids = Set(cashAssets.map(\.id))
        return ledger.protections.filter { ids.contains($0.assetID) }
    }

    private func underfundedPayments(through: Date) -> [CashFlowProtection] {
        planProtections.filter {
            ($0.paymentAmount ?? $0.amount) > $0.amount
                && Calendar.current.compare($0.due, to: through, toGranularity: .day) != .orderedDescending
        }
    }

    func fundingSources(through: Date) -> [Asset] {
        let goalIDs = Set(underfundedPayments(through: through).map(\.goalID))
        return cryptoAssets.filter {
            ledger.reserve(for: $0.id) > 0 || !goalIDs.isDisjoint(with: ledger.allocations(for: $0).keys)
        }
    }

    func reserveValue(rates: [String: Decimal], verified: [UUID: Decimal], through: Date) -> Decimal? {
        let sources = fundingSources(through: through)
        var total: Decimal = 0
        for asset in sources {
            guard let balance = verified[asset.id], let rate = rates[asset.currency.uppercased()] else { return nil }
            let assigned = ledger.allocations(for: asset).values.reduce(0, +)
            let backed = min(ledger.reserve(for: asset.id), max(0, balance - assigned))
            total += cashValue(backed, rate: rate)
        }
        return total
    }

    func payments(goals: [Goal], rates: [String: Decimal], verified: [UUID: Decimal]) -> [CashSpendingForecast.Payment] {
        let liveGoals = Set(goals.filter { $0.lifecycleStatus == .active }.map(\.id))
        var cashByAsset = Dictionary(cashAssets.map { ($0.id, Self.decimal($0.currentAmount, currency: $0.currency)) },
                                     uniquingKeysWith: { first, _ in first })
        var goalCrypto: [UUID: Decimal] = [:]
        for asset in cryptoAssets {
            let amounts = ledger.allocations(for: asset)
            guard let rate = rates[asset.currency.uppercased()],
                  let balance = verified[asset.id], balance >= amounts.values.reduce(0, +) else { continue }
            for (goal, amount) in amounts {
                goalCrypto[goal, default: 0] += cashValue(amount, rate: rate)
            }
        }
        let cashByID = Dictionary(cashAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return planProtections.sorted {
            if $0.due == $1.due { return $0.assetID.uuidString < $1.assetID.uuidString }
            return $0.due < $1.due
        }.compactMap { protection in
            guard liveGoals.contains(protection.goalID), let cash = cashByID[protection.assetID] else { return nil }
            let protectedCash = ledger.protected(for: cash.id, goalID: protection.goalID)
            let usable = min(protectedCash, ledger.allocations(for: cash)[protection.goalID, default: 0],
                             max(0, cashByAsset[cash.id, default: 0]))
            cashByAsset[cash.id, default: 0] -= usable
            let payment = protection.paymentAmount ?? protection.amount
            let crypto = min(max(0, payment - usable), goalCrypto[protection.goalID, default: 0])
            goalCrypto[protection.goalID, default: 0] -= crypto
            return CashSpendingForecast.Payment(due: protection.due, amount: payment,
                                                cashCoverage: usable, cryptoCoverage: crypto)
        }
    }

    func replacement(shortfall: Decimal, rates: [String: Decimal], verified: [UUID: Decimal], goals: [Goal]) -> CashFlowRoute? {
        let active = Set(goals.filter { $0.lifecycleStatus == .active }.map(\.id))
        let options = cryptoAssets.compactMap { source -> (UUID, Decimal)? in
            guard let rate = rates[source.currency.uppercased()] else { return nil }
            let reserved = ledger.reserve(for: source.id)
            let assigned = ledger.allocations(for: source).values.reduce(0, +)
            let available = min(reserved, max(0, (verified[source.id] ?? 0) - assigned))
            let value = cashValue(available, rate: rate)
            return value > 0 ? (source.id, value) : nil
        }
        guard let maximum = options.map(\.1).max() else { return nil }
        let eligible = cashAssets.flatMap { asset in
            ledger.allocations(for: asset).compactMap { goal, amount -> (assetID: UUID, goalID: UUID, amount: Decimal)? in
                let unused = amount - ledger.protected(for: asset.id, goalID: goal)
                guard active.contains(goal), unused > 0 else { return nil }
                return (asset.id, goal, min(unused, maximum, shortfall))
            }
        }
        guard let amount = eligible.map(\.amount).max() else { return nil }
        let single = eligible.count == 1 ? eligible.first : nil
        return .replacement(goalID: single?.goalID, cashAssetID: single?.assetID, amount: amount,
                            fromPlan: true, sourceAssetID: options.count == 1 ? options.first?.0 : nil,
                            cashShortfall: shortfall, planCurrency: spendingCurrency)
    }

    func exchange(through: Date, rates: [String: Decimal], shortfall: Decimal, verified: [UUID: Decimal]) -> CashFlowRoute {
        let payment = underfundedPayments(through: through)
            .sorted { $0.due < $1.due }
            .first { payment in cryptoAssets.contains { ledger.allocations(for: $0)[payment.goalID, default: 0] > 0 } }
        let destination: CashFlowDestination = payment.map { .goal($0.goalID) } ?? .reserve
        let available = cryptoAssets.compactMap { source -> (id: UUID, value: Decimal)? in
            guard let balance = verified[source.id], let rate = rates[source.currency.uppercased()] else { return nil }
            let allocations = ledger.allocations(for: source)
            let reserve = ledger.reserve(for: source.id)
            let amount: Decimal
            switch destination {
            case .goal(let goal):
                guard balance >= allocations.values.reduce(reserve, +) else { return nil }
                amount = allocations[goal, default: 0]
            case .reserve:
                amount = min(reserve, max(0, balance - allocations.values.reduce(0, +)))
            case .unallocated:
                return nil
            }
            return amount > 0 ? (source.id, cashValue(amount, rate: rate)) : nil
        }
        let need = payment.map { ($0.paymentAmount ?? $0.amount) - $0.amount } ?? shortfall
        let sufficient = available.filter { $0.value >= need }
        let source = sufficient.count == 1 ? sufficient.first : (available.count == 1 ? available.first : nil)
        return .exchange(assetID: source?.id, preferredDestination: available.isEmpty ? nil : destination,
                         cashAssetID: payment?.assetID ?? (cashAssets.count == 1 ? cashAssets.first?.id : nil),
                         preferredCashCurrency: spendingCurrency)
    }

    static func decimal(_ value: Double, currency: String) -> Decimal {
        guard value.isFinite else { return 0 }
        return MoneyQuantizer.normalize(Decimal(value), currency: currency, mode: .halfUp).value
    }

    private func cashValue(_ amount: Decimal, rate: Decimal) -> Decimal {
        guard let spendingCurrency else { return 0 }
        return CashFlowMath.rounded(amount * rate, scale: MoneyQuantizer.minorUnits(for: spendingCurrency), mode: .down)
    }
}
