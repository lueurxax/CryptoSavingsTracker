import SwiftData
import SwiftUI

@MainActor
struct DashboardCashSpendingCard: View {
    @Environment(\.modelContext) private var context
    @Query private var assets: [Asset]
    @Query private var revisions: [CashFlowRevisionRecord]
    @State private var showsPlan = false

    var body: some View {
        let ledger = CashFlowLedger.projected(in: context)
        let cash = CashSpendingData(assets: assets, ledger: ledger).cashAvailable
        if !revisions.isEmpty || assets.contains(where: {
            CashSpendingData.isCash($0) || $0.currency.uppercased() == "USDT"
        }) {
            CashFlowHero(
                title: "Cash available to spend",
                amount: cash.map(CashSpendingData.euros) ?? "Balance unknown",
                currency: .eur
            )
            Button("View cash plan") { showsPlan = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("dashboardCashPlan")
                .sheet(isPresented: $showsPlan) { CashSpendingSheet() }
        }
    }
}

@MainActor
struct CashSpendingSheet: View {
    @Environment(\.modelContext) private var context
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
    @State private var rate: Decimal?
    @State private var refreshing = false
    @State private var refreshID = UUID()

    var body: some View {
        let ledger = CashFlowLedger.projected(in: context)
        let data = CashSpendingData(assets: assets, ledger: ledger)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let settings = ledger.settings, let cash = data.cashAvailable,
                       Calendar.current.compare(settings.through, to: Date(), toGranularity: .day) != .orderedAscending {
                        let forecast = CashSpendingForecast.calculate(
                            spending: settings.spending,
                            cashAvailable: cash,
                            reserveValue: data.reserveValue(rate: rate, verified: reserveBalances, through: settings.through),
                            payments: data.payments(goals: goals, rate: rate, verified: reserveBalances),
                            through: settings.through
                        )
                        forecastCard(forecast, settings: settings, data: data, ledger: ledger)
                    } else {
                        CashFlowHero(
                            title: "Cash available to spend",
                            amount: data.cashAvailable.map(CashSpendingData.euros) ?? "Balance unknown",
                            currency: .eur
                        )
                        if !ledger.conflicts.isEmpty {
                            primaryButton("Review cash operations") { showsEntries = true }
                        } else if !ledger.unavailable {
                            primaryButton("Enter planned spending") { showsSettings = true }
                        }
                    }
                    if !ledger.conflicts.isEmpty {
                        Label("Some cash operations need review.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(VisualComponentTokens.statusWarning)
                    }
                    if data.cashAssets.isEmpty {
                        Text("Add a manual EUR cash asset to track cash on hand.")
                            .foregroundStyle(.secondary)
                    }
                    managementActions(data: data)
                }
                .padding(20)
                .frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }
            .background(CashFlowTheme.canvas(scheme))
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
        ledger: CashFlowLedgerState
    ) -> some View {
        if let funding = forecast.fundingShortfall, funding > 0 {
            CashFlowHero(title: "Funding shortfall", amount: CashSpendingData.euros(funding))
        } else if forecast.cashShortfall > 0 {
            CashFlowHero(title: "Cash shortfall", amount: CashSpendingData.euros(forecast.cashShortfall), currency: .eur)
        } else {
            CashFlowHero(title: "Cash covers planned spending", amount: CashSpendingData.euros(forecast.cashAvailable), currency: .eur)
        }
        VStack(spacing: 12) {
            AdaptiveSummaryRow(label: "Plan through", value: settings.through.formatted(date: .abbreviated, time: .omitted))
            AdaptiveSummaryRow(label: "Planned spending", value: CashSpendingData.euros(forecast.spending))
            if forecast.cashShortfall > 0 {
                AdaptiveSummaryRow(label: "Cash available to spend", value: CashSpendingData.euros(forecast.cashAvailable))
                ProgressView(value: NSDecimalNumber(decimal: forecast.cashAvailable).doubleValue,
                             total: NSDecimalNumber(decimal: forecast.spending).doubleValue)
                    .tint(CashFlowTheme.amber)
                    .accessibilityHidden(true)
            }
            AdaptiveSummaryRow(label: "Spending reserve · USDT", value: CashSpendingData.usdt(data.reserve))
            if forecast.cashShortfall > 0, forecast.fundingShortfall == nil {
                Label("Refresh balances and the exchange rate to check funding.", systemImage: "arrow.clockwise")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .cashFlowCard()
        nextAction(forecast, data: data, ledger: ledger)
    }

    @ViewBuilder
    private func nextAction(_ forecast: CashSpendingForecast, data: CashSpendingData, ledger: CashFlowLedgerState) -> some View {
        if !ledger.conflicts.isEmpty || ledger.entries.contains(where: { $0.kind == .exchange && $0.status == .awaitingCash }) {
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
                shortfall: forecast.cashShortfall, rate: rate, verified: reserveBalances, goals: goals
            ) {
                primaryButton("Replace goal cash with USDT") { route = suggestion }
            } else {
                primaryButton("Record exchange") {
                    route = data.exchange(through: ledger.settings?.through ?? Date(), rate: rate,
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
            Button("Check cash on hand") { showsCount = true }.disabled(data.cashAssets.isEmpty)
            Button("Cash operation history") { showsEntries = true }
            Button("Record exchange") { route = .exchange() }
        }
        .platformTouchTarget()
        .accessibilityIdentifier("cashPlanOptions")
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(CashFlowPrimaryButtonStyle())
    }

    private func refreshEvidence(data: CashSpendingData) async {
        let id = UUID()
        refreshID = id
        refreshing = true
        rate = nil
        reserveBalances = [:]
        defer { if refreshID == id { refreshing = false } }
        let candidates = data.cryptoAssets.filter {
            data.ledger.reserve(for: $0.id) > 0 || data.ledger.allocations(for: $0).values.contains(where: { $0 > 0 })
        }
        guard !candidates.isEmpty else { return }
        let service = CashFlowService(context: context)
        let rates = DIContainer.shared.exchangeRateService
        _ = try? await rates.fetchRate(from: "USDT", to: "EUR")
        if let evidence = rates.rateSnapshotEvidence(from: "USDT", to: "EUR") {
            let value = Double(bitPattern: evidence.rate)
            if let timestamp = evidence.timestamp,
               abs(Date(timeIntervalSinceReferenceDate: Double(bitPattern: timestamp)).timeIntervalSinceNow) < 300,
               value.isFinite, value > 0, !Task.isCancelled, refreshID == id {
                rate = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX"))
            }
        }
        for asset in candidates where !Task.isCancelled {
            if let amount = try? await service.currentBalance(asset: asset, refresh: true),
               !Task.isCancelled, refreshID == id {
                reserveBalances[asset.id] = amount
            }
        }
    }
}

@MainActor
struct CashSpendingData {
    let assets: [Asset]
    let ledger: CashFlowLedgerState

    static func isCash(_ asset: Asset) -> Bool {
        asset.currency.uppercased() == "EUR" && (asset.address ?? "").isEmpty && (asset.chainId ?? "").isEmpty
    }

    var cashAssets: [Asset] { assets.filter(Self.isCash) }
    var cryptoAssets: [Asset] { assets.filter { $0.currency.uppercased() == "USDT" } }
    var reserve: Decimal { cryptoAssets.reduce(0) { $0 + ledger.reserve(for: $1.id) } }

    var cashAvailable: Decimal? {
        guard !cashAssets.isEmpty, !ledger.unavailable,
              cashAssets.allSatisfy({ !ledger.blockedAssetIDs.contains($0.id) }) else { return nil }
        return cashAssets.reduce(0) { total, asset in
            let allocated = ledger.allocations(for: asset).values.reduce(0, +)
            return total + max(0, Self.decimal(asset.currentAmount, currency: "EUR") - allocated)
        }
    }

    func reserveValue(rate: Decimal?, verified: [UUID: Decimal], through: Date) -> Decimal? {
        let dueGoals = Set(ledger.protections.filter {
            ($0.paymentAmount ?? $0.amount) > $0.amount
                && Calendar.current.compare($0.due, to: through, toGranularity: .day) != .orderedDescending
        }.map(\.goalID))
        let goalSources = cryptoAssets.filter { asset in
            !dueGoals.isDisjoint(with: ledger.allocations(for: asset).keys)
        }
        guard reserve > 0 || !goalSources.isEmpty else { return 0 }
        guard let rate, goalSources.allSatisfy({ verified[$0.id] != nil }) else { return nil }
        var total: Decimal = 0
        for asset in cryptoAssets where ledger.reserve(for: asset.id) > 0 {
            guard let balance = verified[asset.id] else { return nil }
            let assigned = ledger.allocations(for: asset).values.reduce(0, +)
            total += min(ledger.reserve(for: asset.id), max(0, balance - assigned))
        }
        return Self.floorEUR(total * rate)
    }

    func payments(goals: [Goal], rate: Decimal?, verified: [UUID: Decimal]) -> [CashSpendingForecast.Payment] {
        let liveGoals = Set(goals.filter { $0.lifecycleStatus == .active }.map(\.id))
        var cashByAsset = Dictionary(cashAssets.map { ($0.id, Self.decimal($0.currentAmount, currency: "EUR")) },
                                     uniquingKeysWith: { first, _ in first })
        var goalCrypto: [UUID: Decimal] = [:]
        if let rate {
            for asset in cryptoAssets {
                let amounts = ledger.allocations(for: asset)
                guard let balance = verified[asset.id], balance >= amounts.values.reduce(0, +) else { continue }
                for (goal, amount) in amounts {
                    goalCrypto[goal, default: 0] += Self.floorEUR(amount * rate)
                }
            }
        }
        let cashByID = Dictionary(cashAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ledger.protections.sorted {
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

    func replacement(shortfall: Decimal, rate: Decimal?, verified: [UUID: Decimal], goals: [Goal]) -> CashFlowRoute? {
        guard let rate else { return nil }
        let active = Set(goals.filter { $0.lifecycleStatus == .active }.map(\.id))
        let options = cryptoAssets.compactMap { source -> (UUID, Decimal)? in
            let reserved = ledger.reserve(for: source.id)
            let assigned = ledger.allocations(for: source).values.reduce(0, +)
            let available = min(reserved, max(0, (verified[source.id] ?? 0) - assigned))
            let value = Self.floorEUR(available * rate)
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
                            cashShortfall: shortfall)
    }

    func exchange(through: Date, rate: Decimal?, shortfall: Decimal, verified: [UUID: Decimal]) -> CashFlowRoute {
        let payment = ledger.protections
            .filter { ($0.paymentAmount ?? $0.amount) > $0.amount
                && Calendar.current.compare($0.due, to: through, toGranularity: .day) != .orderedDescending }
            .sorted { $0.due < $1.due }
            .first { payment in cryptoAssets.contains { ledger.allocations(for: $0)[payment.goalID, default: 0] > 0 } }
        let destination: CashFlowDestination = payment.map { .goal($0.goalID) } ?? .reserve
        let available = cryptoAssets.compactMap { source -> (id: UUID, amount: Decimal)? in
            guard let balance = verified[source.id] else { return nil }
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
            return amount > 0 ? (source.id, amount) : nil
        }
        let need = payment.map { ($0.paymentAmount ?? $0.amount) - $0.amount } ?? shortfall
        let sufficient = rate.map { rate in available.filter { Self.floorEUR($0.amount * rate) >= need } } ?? []
        let source = sufficient.count == 1 ? sufficient.first : (available.count == 1 ? available.first : nil)
        return .exchange(assetID: source?.id, preferredDestination: available.isEmpty ? nil : destination,
                         cashAssetID: payment?.assetID)
    }

    static func decimal(_ value: Double, currency: String) -> Decimal {
        guard value.isFinite else { return 0 }
        return MoneyQuantizer.normalize(Decimal(value), currency: currency, mode: .halfUp).value
    }

    static func floorEUR(_ amount: Decimal) -> Decimal {
        var amount = amount
        var output = Decimal.zero
        NSDecimalRound(&output, &amount, 2, .down)
        return output
    }

    static func euros(_ value: Decimal) -> String { value.formatted(.currency(code: "EUR")) }
    static func usdt(_ value: Decimal) -> String { value.formatted() + " USDT" }
}
