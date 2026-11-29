//
//  AssetRowView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 04/08/2025.
//

import SwiftUI
import SwiftData

@MainActor
enum AssetRowTransactionRefreshCoordinator {
    static func fetchAndImport(
        asset: Asset,
        address: String,
        chainId: String,
        forceRefresh: Bool,
        transactionService: TransactionServiceProtocol,
        modelContext: ModelContext
    ) async throws -> OnChainTransactionImportResult {
        let batch = try await transactionService.fetchTransactionHistoryBatch(
            chainId: chainId,
            address: address,
            currency: asset.currency,
            limit: 10,
            forceRefresh: forceRefresh
        )
        let outcome = try batch.commitIfCurrent {
            let importResult = try OnChainTransactionImportService(
                modelContext: modelContext
            )
                .upsertWithResult(
                    transactions: batch.transactions,
                    for: asset
                )
            transactionService.commitImportedTransactionHistory(
                importResult.acceptedTransactions,
                chainId: chainId,
                address: address,
                currency: asset.currency
            )
            return importResult
        }
        switch outcome {
        case .committed(let importResult):
            return importResult
        case .superseded:
            return .superseded
        }
    }
}

struct AssetRowView: View {
    private enum MutationAction {
        case allocateAll(Goal)
        case deleteTransaction(Transaction)
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Query private var allTransactions: [Transaction]
    
    let asset: Asset
    let goal: Goal? // Optional goal context to show allocation for specific goal
    let cashFlow: CashFlowLedgerState
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    var onDelete: (() -> Void)? = nil
    
    @State private var isLoadingBalance = false
    @State private var onChainBalance: Double = 0
    @State private var balanceState: BalanceState = .loading
    @State private var lastBalanceUpdate: Date? = nil
    @State private var isLoadingTransactions = false
    @State private var onChainTransactions: [TatumTransaction] = []
    @State private var transactionSyncError: String?
    @State private var isRefreshing = false
    @State private var showingAddTransaction = false
    @State private var showingAllocationView = false
    @State private var prefillRemaining = false
    @State private var showingEditAsset = false
    @State private var bankRefreshError: String?
    @State private var exchangeRates: [String: Double] = [:]
    @State private var mutationRetryState = PersistenceMutationRetryPresentationState<MutationAction>()
    
    private var safeAssetAddress: String? {
        guard let address = asset.address else { return nil }
        return address.isEmpty ? nil : address
    }
    
    private var safeAssetCurrency: String {
        asset.currency.isEmpty ? "Unknown" : asset.currency
    }
    
    private var safeAssetChainId: String? {
        guard let chainId = asset.chainId else { return nil }
        return chainId.isEmpty ? nil : chainId
    }
    
    private var hasOnChainAddress: Bool {
        safeAssetAddress != nil && safeAssetChainId != nil
    }

    private var publicCryptoTrackingStatus: BalanceState.CryptoTrackingStatus? {
        guard hasOnChainAddress else { return nil }
        return balanceState.publicCryptoTrackingStatus(
            isRefreshing: isRefreshing || isLoadingBalance,
            hasRetainedValue: lastBalanceUpdate != nil
                || onChainBalance > 0
                || asset.fallbackOnChainBalance > 0
        )
    }
    
    private var assetTransactions: [Transaction] {
        allTransactions.filter { $0.asset?.id == asset.id }
    }
    
    private var totalBalance: Double {
        onChainBalance + manualBalance
    }
    
    private var manualBalance: Double {
        let recorded = assetTransactions
            .filter { $0.source == .manual }
            .reduce(0) { $0 + $1.amount }
        return recorded + NSDecimalNumber(decimal: cashFlow.balanceDelta(for: asset.id)).doubleValue
    }
    
    private var hasMultipleGoalAllocations: Bool {
        cashFlow.allocations(for: asset).count > 1
    }

    /// Allocation amount for this goal (in asset currency).
    private var goalAllocationAmount: Double {
        guard let goal else { return totalBalance }
        return NSDecimalNumber(decimal: cashFlow.allocations(for: asset)[goal.id, default: 0]).doubleValue
    }

    private var allocatedBalance: Double {
        if goal != nil {
            return min(goalAllocationAmount, totalBalance)
        }
        return totalBalance
    }

    private var unallocatedAmountForAllocationUI: Double {
        asset.unallocatedAmount
    }

    init(
        asset: Asset, goal: Goal? = nil, cashFlow: CashFlowLedgerState, isExpanded: Bool,
        onToggleExpanded: @escaping () -> Void, onDelete: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.goal = goal
        self.cashFlow = cashFlow
        self.isExpanded = isExpanded
        self.onToggleExpanded = onToggleExpanded
        self.onDelete = onDelete
        let assetId = asset.id
        self._allTransactions = Query(filter: #Predicate<Transaction> { transaction in
            transaction.asset?.id == assetId
        }, sort: \Transaction.date, order: .reverse)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            assetHeader

            // Expanded Content
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    assetActions

                    if asset.isRevolutBacked {
                        if let bankRefreshError {
                            Text(bankRefreshError).font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                        }
                    } else {
                    Divider()
                    
                    // Transactions List
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent Transactions")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .padding(.horizontal)

                        if let transactionSyncError {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Transaction history could not be updated. Retained history is still shown.")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.error(colorScheme))
                                Text(transactionSyncError)
                                    .font(.caption2)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    .lineLimit(2)
                                Button("Retry") {
                                    guard
                                        let address = safeAssetAddress,
                                        let chainId = safeAssetChainId
                                    else { return }
                                    Task {
                                        await fetchOnChainTransactions(
                                            address: address,
                                            chainId: chainId,
                                            forceRefresh: true
                                        )
                                    }
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal)
                            .accessibilityIdentifier("transactionHistorySyncError")
                        }
                        
                        if assetTransactions.isEmpty && onChainTransactions.isEmpty {
                            Text("No transactions yet")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                .italic()
                                .padding()
                                .frame(maxWidth: .infinity)
                        } else {
                            // Manual Transactions
                            if !assetTransactions.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(assetTransactions.prefix(5)) { transaction in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack {
                                                    Text("\(transaction.amount >= 0 ? "+" : "")\(transaction.amount, specifier: "%.6f")")
                                                        .font(.system(.caption, design: .monospaced))
                                                        .foregroundStyle(transaction.amount >= 0
                                                            ? DesignSystemColors.success(colorScheme)
                                                            : DesignSystemColors.error(colorScheme))
                                                    
                                                    Text("Manual")
                                                        .font(.caption2)
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(DesignSystemColors.info(colorScheme).opacity(0.1))
                                                        .foregroundStyle(DesignSystemColors.info(colorScheme))
                                                        .cornerRadius(4)
                                                }
                                                
                                                Text(transaction.date, format: .dateTime.day().month().year())
                                                    .font(.caption2)
                                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                                
                                                if let comment = transaction.comment, !comment.isEmpty {
                                                    Text(comment)
                                                        .font(.caption2)
                                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                                        .italic()
                                                        .lineLimit(1)
                                                }
                                            }
                                            
                                            Spacer()
                                            
                                            Button(role: .destructive) {
                                                deleteTransaction(transaction)
                                            } label: {
                                                Label("Delete transaction", systemImage: "trash")
                                                    .labelStyle(.iconOnly)
                                                    .font(.caption)
                                            }
                                            .buttonStyle(.borderless)
                                            .tint(DesignSystemColors.error(colorScheme))
                                            .platformTouchTarget()
                                        }
                                        .padding(.horizontal)
                                        .padding(.vertical, 4)
                                        .background(
                                            DesignSystemColors.elevatedSurface(colorScheme),
                                            in: RoundedRectangle(cornerRadius: 6)
                                        )
                                    }
                                }
                                .padding(.horizontal, 8)
                            }
                            
                            // On-chain Transactions
                            if !onChainTransactions.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("On-chain")
                                        .font(.caption2)
                                        .fontWeight(.medium)
                                        .foregroundStyle(DesignSystemColors.info(colorScheme))
                                        .padding(.horizontal)
                                        .padding(.top, 4)
                                    
                                    ForEach(onChainTransactions.prefix(3), id: \.movementIdentity) { tx in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack {
                                                    let amount = Double(tx.amount ?? "0") ?? 0
                                                    Text("\(amount >= 0 ? "+" : "")\(amount, specifier: "%.6f")")
                                                        .font(.system(.caption, design: .monospaced))
                                                        .foregroundStyle(amount >= 0
                                                            ? DesignSystemColors.success(colorScheme)
                                                            : DesignSystemColors.error(colorScheme))
                                                    
                                                    Text("On-chain")
                                                        .font(.caption2)
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(DesignSystemColors.info(colorScheme).opacity(0.1))
                                                        .foregroundStyle(DesignSystemColors.info(colorScheme))
                                                        .cornerRadius(4)
                                                }
                                                
                                                Text(tx.date, format: .dateTime.day().month().year())
                                                    .font(.caption2)
                                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                            }
                                            
                                            Spacer()
                                        }
                                        .padding(.horizontal)
                                        .padding(.vertical, 4)
                                    }
                                }
                                .padding(.horizontal, 8)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                    }
                }
                .designSystemCard(.groupedFields)
                .padding(.top, DesignSystemSpacing.compact)
            }
        }
        .task(id: asset.isRevolutBacked) {
            await loadInitialData()
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingAddTransaction) {
            AddTransactionView(asset: asset, suggestedGoalID: goal?.id)
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingAllocationView) {
            AssetSharingView(asset: asset, currentGoalId: goal?.id, prefillRemaining: prefillRemaining)
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingEditAsset) {
            if let goal { AddAssetView(goal: goal, existingAsset: asset) }
        }
        .alert(
            "Change Not Saved",
            isPresented: Binding(
                get: { mutationRetryState.isPresented },
                set: { isPresented in
                    if !isPresented {
                        mutationRetryState.presentationDismissed()
                    }
                }
            )
        ) {
            Button("Retry") {
                retryFailedMutation()
            }
            Button("Cancel", role: .cancel) {
                mutationRetryState.cancel()
            }
        } message: {
            Text(mutationRetryState.errorMessage ?? "Please try again.")
        }
    }
}

extension AssetRowView {
    private var assetActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !asset.isRevolutBacked {
                Button { showingAddTransaction = true } label: {
                    #if os(macOS)
                    Label("Add Transaction", systemImage: "plus")
                    #else
                    Label("Add", systemImage: "plus")
                    #endif
                }
                .designSystemSecondaryButton()
                .accessibilityLabel("Add Transaction")
                .accessibilityIdentifier("addTransactionButton")
                }

                Button {
                    prefillRemaining = false
                    showingAllocationView = true
                } label: {
                    Label {
                        Text("Allocate")
                    } icon: {
                        Image(systemName: "chart.pie")
                    }
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("manageAllocationButton")

                if goal != nil, RevolutAssetLink.supports(currency: asset.currency, isManuallyTracked: asset.isManuallyTracked) {
                    Button { showingEditAsset = true } label: {
                        Label("Edit Asset", systemImage: "pencil")
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("editAssetButton")
                }

                if let goal, unallocatedAmountForAllocationUI > 0.0000001 {
                    Button {
                        if asset.isRevolutBacked {
                            prefillRemaining = true
                            showingAllocationView = true
                        } else {
                            allocateAllUnallocated(to: goal)
                        }
                    } label: {
                        #if os(macOS)
                        Label("Allocate All", systemImage: "arrow.down.right")
                        #else
                        Label("All", systemImage: "arrow.down.right")
                        #endif
                    }
                    .designSystemSecondaryButton()
                    .accessibilityLabel("Allocate All")
                    .accessibilityIdentifier("allocateAllUnallocatedButton")
                }

                if let address = safeAssetAddress, let chainID = safeAssetChainId {
                    Button {
                        Task {
                            await fetchOnChainTransactions(address: address, chainId: chainID, forceRefresh: true)
                        }
                    } label: {
                        #if os(macOS)
                        Label("Refresh History", systemImage: "arrow.clockwise")
                        #else
                        Label("Refresh", systemImage: "arrow.clockwise")
                        #endif
                    }
                    .designSystemSecondaryButton()
                    .accessibilityLabel("Refresh History")
                    #if os(macOS)
                    .disabled(isLoadingTransactions || isRefreshing)
                    #endif
                }

                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(DesignSystemColors.error(colorScheme))
                    .platformTouchTarget()
                }
            }
            #if os(macOS)
            .controlSize(.small)
            #endif
            .padding(.vertical, 2)
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func allocateAllUnallocated(to goal: Goal) {
        performMutation(.allocateAll(goal))
    }
    
    private func loadInitialData() async {
        if asset.isRevolutBacked {
            await RevolutAssetBalances.shared.reload(assetID: asset.id)
            return
        }
        // Load balance
        if hasOnChainAddress {
            await fetchOnChainBalance(
                address: safeAssetAddress!,
                chainId: safeAssetChainId!,
                forceRefresh: false
            )
            // Also load recent on-chain transactions so history is available on open
            await fetchOnChainTransactions(
                address: safeAssetAddress!,
                chainId: safeAssetChainId!,
                forceRefresh: false
            )
        }
    }
    
    private func deleteTransaction(_ transaction: Transaction) {
        performMutation(.deleteTransaction(transaction))
    }

    private func retryFailedMutation() {
        Task { @MainActor in
            var retryState = mutationRetryState
            _ = await retryState.retryAfterDismissal { action in
                try executeMutation(action)
            }
            mutationRetryState = retryState
        }
    }

    private func performMutation(_ action: MutationAction) {
        var retryState = mutationRetryState
        _ = retryState.perform(action) {
            try executeMutation(action)
        }
        mutationRetryState = retryState
    }

    private func executeMutation(_ action: MutationAction) throws {
        switch action {
        case .allocateAll(let goal):
            try DIContainer.shared.makeAssetMutationService(modelContext: modelContext)
                .allocateAllUnallocated(
                    of: asset,
                    to: goal,
                    bestKnownBalance: asset.currentAmount
                )
        case .deleteTransaction(let transaction):
            try DIContainer.shared.makeTransactionMutationService(modelContext: modelContext)
                .deleteTransaction(transaction)
        }
    }
    
    @MainActor
    private func refreshBalances() async {
        if asset.isRevolutBacked {
            guard !isRefreshing else { return }
            isRefreshing = true
            defer { isRefreshing = false }
            let flow = RevolutAssetBalanceFlow(assetID: asset.id)
            flow.load()
            await flow.reloadCloud()
            if flow.canReadBank { await flow.refresh() }
            bankRefreshError = flow.problem
            await RevolutAssetBalances.shared.reload(assetID: asset.id)
            return
        }
        guard let address = safeAssetAddress, let chainId = safeAssetChainId else { return }
        
        isRefreshing = true
        await fetchOnChainBalance(address: address, chainId: chainId, forceRefresh: true)
        await fetchOnChainTransactions(address: address, chainId: chainId, forceRefresh: true)
        isRefreshing = false
    }
    
    private func fetchOnChainBalance(address: String, chainId: String, forceRefresh: Bool) async {
        isLoadingBalance = true
        
        let balanceService = DIContainer.shared.balanceService
        
        do {
            let balance = try await balanceService.fetchBalance(
                chainId: chainId,
                address: address,
                symbol: asset.currency,
                forceRefresh: forceRefresh
            )
            
            await MainActor.run {
                onChainBalance = balance
                balanceState = .loaded(balance: balance, isCached: false, lastUpdated: Date())
                lastBalanceUpdate = Date()
                isLoadingBalance = false
            }
        } catch {
            await MainActor.run {
                // Silent failure - cached balance will be used
                balanceState = .error(
                    message: error.localizedDescription,
                    cachedBalance: onChainBalance > 0 ? onChainBalance : nil,
                    lastUpdated: lastBalanceUpdate
                )
                isLoadingBalance = false
            }
        }
    }
    
    private func fetchOnChainTransactions(address: String, chainId: String, forceRefresh: Bool) async {
        guard hasOnChainAddress else { return }
        
        isLoadingTransactions = true
        
        let transactionService = DIContainer.shared.transactionService
        
        do {
            let importResult = try await AssetRowTransactionRefreshCoordinator.fetchAndImport(
                asset: asset,
                address: address,
                chainId: chainId,
                forceRefresh: forceRefresh,
                transactionService: transactionService,
                modelContext: modelContext
            )

            guard importResult.wasPublished else {
                await MainActor.run {
                    isLoadingTransactions = false
                }
                return
            }

            if importResult.mutationCount > 0 {
                NotificationCenter.default.post(name: .goalProgressRefreshed, object: nil)
                let affectedGoalIDs = (asset.allocations ?? []).compactMap { $0.goal?.id }
                if !affectedGoalIDs.isEmpty {
                    NotificationCenter.default.post(
                        name: .sharedGoalDataDidChange,
                        object: nil,
                        userInfo: [
                            "affectedGoalIDs": affectedGoalIDs,
                            "reason": "transactionMutation"
                        ]
                    )
                }
            }

            await MainActor.run {
                onChainTransactions = importResult.acceptedTransactions
                transactionSyncError = nil
                isLoadingTransactions = false
            }
        } catch {
            await MainActor.run {
                transactionSyncError = error.localizedDescription
                isLoadingTransactions = false
            }
        }
    }
}

private extension AssetRowView {
    var assetHeader: some View {
        HStack(spacing: 8) {
            Button(action: onToggleExpanded) {
                HStack(spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            assetIdentity.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            balanceSummary(alignment: .trailing)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            assetIdentity
                            balanceSummary(alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityHidden(true)
                }
                .platformTouchTarget()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("assetRow-\(safeAssetCurrency)")

            if hasOnChainAddress || asset.isRevolutBacked {
                assetRefreshButton
            }
        }
    }

    var assetIdentity: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(safeAssetCurrency)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                if hasMultipleGoalAllocations {
                    Image(systemName: "chart.pie.fill")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityLabel("Shared across goals")
                }
            }

            if asset.isRevolutBacked {
                Text("Revolut").font(.caption).foregroundStyle(.secondary)
            }
            if let address = safeAssetAddress {
                Text("\(String(address.prefix(8)))…\(String(address.suffix(6)))")
                    .font(.caption.monospaced())
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            if let publicCryptoTrackingStatus {
                Label(publicCryptoTrackingStatus.title, systemImage: publicCryptoTrackingStatus.systemImage)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
    }

    func balanceSummary(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            if asset.isRevolutBacked {
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    bankBalanceSummary
                }
            } else if isLoadingBalance && lastBalanceUpdate == nil {
                Text("Updating balance…")
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                let balance = assetNumber(allocatedBalance)
                let total = assetNumber(totalBalance)
                let assigned = assetNumber(goalAllocationAmount)
                Text(balance)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                if goal != nil, assigned != total, goalAllocationAmount > totalBalance {
                    Text("\(assigned) assigned")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(DesignSystemColors.warning(colorScheme))
                } else if goal != nil, balance != total {
                    Text("\(total) total")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                } else if goal == nil, hasOnChainAddress, manualBalance != 0 {
                    Text("Chain: \(assetNumber(onChainBalance))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text("Manual: \(assetNumber(manualBalance))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
        }
    }

    @ViewBuilder
    var bankBalanceSummary: some View {
        if let total = asset.confirmedBalanceAmount {
            Text(assetNumber(total)).font(.headline.monospacedDigit())
            if let goal {
                if let projection = asset.revolutFundingProjection {
                    let funded = RevolutCurrency.amount(projection.funded[goal.id] ?? 0, currency: asset.currency.uppercased())
                    Text("\(assetNumber(funded)) for this goal").font(.footnote.monospacedDigit())
                } else {
                    Text("Goal allocation unavailable").font(.footnote)
                }
            }
        } else if let last = RevolutAssetBalances.shared.lastAmount(for: asset.id, currency: asset.currency),
                  let readAt = RevolutAssetBalances.shared.observedAt(for: asset.id, currency: asset.currency) {
            Text("Balance needs refresh").font(.headline)
            Text("Last read \(assetNumber(NSDecimalNumber(decimal: last).doubleValue)) · \(readAt.formatted())")
                .font(.footnote.monospacedDigit())
        } else {
            Text("Balance unavailable").font(.headline)
        }
    }

    var assetRefreshButton: some View {
        Button {
            Task { await refreshBalances() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .foregroundStyle(DesignSystemColors.link(colorScheme))
                .platformTouchTarget()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh asset balance")
        .disabled(isRefreshing || isLoadingBalance)
    }

    func assetNumber(_ amount: Double) -> String {
        CurrencyFormatter.assetNumber(CashFlowMath.decimal(amount), currency: safeAssetCurrency, locale: locale)
    }
}
