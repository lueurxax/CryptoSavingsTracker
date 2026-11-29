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
    @State private var hoveredTransactionId: UUID? = nil
    @State private var showingAddTransaction = false
    @State private var showingAllocationView = false
    @State private var exchangeRates: [String: Double] = [:]
    @State private var mutationRetryState = PersistenceMutationRetryPresentationState<MutationAction>()
    
    #if REVOLUT_SANDBOX
    @ObservedObject private var revolut = RevolutSandboxClient.shared
    @State private var showingBalanceSource = false
    @State private var initialRevolutAllocateAll: UUID?
    #endif

    private var canAllocateAll: Bool {
        #if REVOLUT_SANDBOX
        if revolut.isEnrolled(asset) {
            return revolut.canWrite && goal?.currency == asset.currency &&
                (revolut.state(for: asset)?.projection?.free.units ?? 0) > 0
        }
        #endif
        return unallocatedAmountForAllocationUI > 0.0000001
    }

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
                    #if REVOLUT_SANDBOX
                    if asset.isManualFiatCash && RevolutWireMoney.supports(asset.currency) {
                        Button { showingBalanceSource = true } label: { Label("Balance source", systemImage: "building.columns") }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("asset.balanceSource")
                            .padding(.horizontal)
                    }
                    #endif
                    // Action Buttons
                    #if os(macOS)
                    desktopAssetActions
                    #else
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            // Add Transaction Button
                            Button(action: {
                                showingAddTransaction = true
                            }) {
                                VStack(spacing: 4) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.title3)
                                        .foregroundColor(.blue)
                                    Text("Add")
                                        .font(.caption2)
                                        .foregroundColor(.primary)
                                }
                                .frame(width: 60, height: 50)
                                .background(Color.blue.opacity(0.1))
                                .cornerRadius(10)
                            }
                            .accessibilityIdentifier("addTransactionButton")
                            .buttonStyle(PlainButtonStyle())
                            
                            // Manage Allocations Button
                            Button(action: {
                                showingAllocationView = true
                            }) {
                                VStack(spacing: 4) {
                                    Image(systemName: "chart.pie.fill")
                                        .font(.title3)
                                        .foregroundColor(.purple)
                                    Text("Allocate")
                                        .font(.caption2)
                                        .foregroundColor(.primary)
                                }
                                .frame(width: 60, height: 50)
                                .background(Color.purple.opacity(0.1))
                                .cornerRadius(10)
                            }
                            .accessibilityIdentifier("manageAllocationButton")
                            .buttonStyle(PlainButtonStyle())

                            if let goal, canAllocateAll {
                                Button(action: {
                                    allocateAllUnallocated(to: goal)
                                }) {
                                    VStack(spacing: 4) {
                                        Image(systemName: "arrow.down.right.circle.fill")
                                            .font(.title3)
                                            .foregroundColor(.mint)
                                        Text("All")
                                            .font(.caption2)
                                            .foregroundColor(.primary)
                                    }
                                    .frame(width: 60, height: 50)
                                    .background(Color.mint.opacity(0.12))
                                    .cornerRadius(10)
                                }
                                .accessibilityIdentifier("allocateAllUnallocatedButton")
                                .buttonStyle(PlainButtonStyle())
                            }
                            
                            if hasOnChainAddress {
                                // Update Transactions Button
                                Button(action: {
                                    Task {
                                        await fetchOnChainTransactions(
                                            address: safeAssetAddress!,
                                            chainId: safeAssetChainId!,
                                            forceRefresh: true
                                        )
                                    }
                                }) {
                                    VStack(spacing: 4) {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .font(.title3)
                                            .foregroundColor(.orange)
                                        Text("Refresh")
                                            .font(.caption2)
                                            .foregroundColor(.primary)
                                    }
                                    .frame(width: 60, height: 50)
                                    .background(AccessibleColors.warning.opacity(0.1))
                                    .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                            
                            Spacer()
                            
                            if let onDelete = onDelete {
                                // Delete Button
                                Button(action: onDelete) {
                                    VStack(spacing: 4) {
                                        Image(systemName: "trash.fill")
                                            .font(.title3)
                                            .foregroundColor(.red)
                                        Text("Delete")
                                            .font(.caption2)
                                            .foregroundColor(.primary)
                                    }
                                    .frame(width: 60, height: 50)
                                    .background(AccessibleColors.error.opacity(0.1))
                                    .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    #endif
                    
                    Divider()
                    
                    // Transactions List
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent Transactions")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)

                        if let transactionSyncError {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Transaction history could not be updated. Retained history is still shown.")
                                    .font(.caption)
                                    .foregroundStyle(AccessibleColors.error)
                                Text(transactionSyncError)
                                    .font(.caption2)
                                    .foregroundStyle(AccessibleColors.secondaryText)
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
                                .foregroundColor(.secondary)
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
                                                        .foregroundColor(transaction.amount >= 0 ? .green : .red)
                                                    
                                                    Text("Manual")
                                                        .font(.caption2)
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(Color.blue.opacity(0.1))
                                                        .foregroundColor(.blue)
                                                        .cornerRadius(4)
                                                }
                                                
                                                Text(transaction.date, format: .dateTime.day().month().year())
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                                
                                                if let comment = transaction.comment, !comment.isEmpty {
                                                    Text(comment)
                                                        .font(.caption2)
                                                        .foregroundColor(.secondary)
                                                        .italic()
                                                        .lineLimit(1)
                                                }
                                            }
                                            
                                            Spacer()
                                            
                                            Button(action: {
                                                deleteTransaction(transaction)
                                            }) {
                                                Image(systemName: "trash")
                                                    .font(.caption)
                                                    .foregroundColor(.red.opacity(0.7))
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                            .onHover { hovering in
                                                hoveredTransactionId = hovering ? transaction.id : nil
                                            }
                                            .opacity(hoveredTransactionId == transaction.id ? 1 : 0.5)
                                        }
                                        .padding(.horizontal)
                                        .padding(.vertical, 4)
                                        .background(Color.gray.opacity(0.02))
                                        .cornerRadius(6)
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
                                        .foregroundColor(.orange)
                                        .padding(.horizontal)
                                        .padding(.top, 4)
                                    
                                    ForEach(onChainTransactions.prefix(3), id: \.movementIdentity) { tx in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack {
                                                    let amount = Double(tx.amount ?? "0") ?? 0
                                                    Text("\(amount >= 0 ? "+" : "")\(amount, specifier: "%.6f")")
                                                        .font(.system(.caption, design: .monospaced))
                                                        .foregroundColor(amount >= 0 ? .green : .red)
                                                    
                                                    Text("On-chain")
                                                        .font(.caption2)
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(AccessibleColors.warning.opacity(0.1))
                                                        .foregroundColor(.orange)
                                                        .cornerRadius(4)
                                                }
                                                
                                                Text(tx.date, format: .dateTime.day().month().year())
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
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
                .background(Color.gray.opacity(0.02))
                .cornerRadius(8)
                .padding(.top, 4)
            }
        }
        .task {
            await loadInitialData()
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingAddTransaction) {
            AddTransactionView(asset: asset, suggestedGoalID: goal?.id)
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingAllocationView, onDismiss: {
            #if REVOLUT_SANDBOX
            initialRevolutAllocateAll = nil
            #endif
        }) {
            #if REVOLUT_SANDBOX
            allocationEditor
            #else
            AssetSharingView(asset: asset, currentGoalId: goal?.id)
            #endif
        }
        #if REVOLUT_SANDBOX
        .sheet(isPresented: $showingBalanceSource) { RevolutBalanceSourceView(asset: asset) }
        #endif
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

    #if os(macOS)
    private var desktopAssetActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { showingAddTransaction = true } label: {
                    Label("Add Transaction", systemImage: "plus")
                }
                .accessibilityIdentifier("addTransactionButton")

                Button { showingAllocationView = true } label: {
                    Label("Allocate", systemImage: "chart.pie")
                }
                .accessibilityIdentifier("manageAllocationButton")

                if let goal, canAllocateAll {
                    Button { allocateAllUnallocated(to: goal) } label: {
                        Label("Allocate All", systemImage: "arrow.down.right")
                    }
                    .accessibilityIdentifier("allocateAllUnallocatedButton")
                }

                if let address = safeAssetAddress, let chainID = safeAssetChainId {
                    Button {
                        Task {
                            await fetchOnChainTransactions(address: address, chainId: chainID, forceRefresh: true)
                        }
                    } label: {
                        Label("Refresh History", systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoadingTransactions || isRefreshing)
                }

                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.vertical, 2)
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }
    #endif

    #if REVOLUT_SANDBOX
    private var allocationEditor: some View {
        var editor = AssetSharingView(asset: asset, currentGoalId: goal?.id)
        editor.initialRevolutAllocateAll = initialRevolutAllocateAll
        return editor
    }
    #endif

    private func allocateAllUnallocated(to goal: Goal) {
        #if REVOLUT_SANDBOX
        if revolut.isEnrolled(asset) {
            initialRevolutAllocateAll = goal.id
            showingAllocationView = true
            return
        }
        #endif
        performMutation(.allocateAll(goal))
    }
    
    private func loadInitialData() async {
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
            _ = await retryState.retryAdmittedAfterDismissal { action in
                try executeMutation(action)
            }
            mutationRetryState = retryState
        }
    }

    private func performMutation(_ action: MutationAction) {
        Task { @MainActor in
            var retryState = mutationRetryState
            _ = await retryState.performAdmitted(action) { try executeMutation(action) }
            mutationRetryState = retryState
        }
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

            if hasOnChainAddress {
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

    @ViewBuilder
    func balanceSummary(alignment: HorizontalAlignment) -> some View {
        #if REVOLUT_SANDBOX
        if revolut.isEnrolled(asset) {
            VStack(alignment: alignment, spacing: 2) {
                if let p = revolut.state(for: asset)?.projection {
                    let amount = goal.map { p.funded[$0.id.revolutKey] ?? RevolutWireMoney(0, asset.currency) } ?? p.balance
                    Text(amount.label).font(.headline.monospacedDigit())
                    Text("\(p.free.label) free").font(.footnote.monospacedDigit())
                } else { Text("Current funding unknown").font(.footnote) }
            }
        } else { ordinaryBalanceSummary(alignment: alignment) }
        #else
        ordinaryBalanceSummary(alignment: alignment)
        #endif
    }

    func ordinaryBalanceSummary(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            if isLoadingBalance && lastBalanceUpdate == nil {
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
