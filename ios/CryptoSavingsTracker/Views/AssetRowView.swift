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

    private var goalAllocationPercentage: Double {
        guard totalBalance > 0 else { return 0 }
        return goalAllocationAmount / totalBalance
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

    private var allocationTint: Color {
        #if os(macOS)
        .secondary
        #else
        .purple
        #endif
    }

    private var assetHeaderFill: Color {
        #if os(macOS)
        AccessibleColors.surfaceSubtle
        #else
        Color.gray.opacity(0.05)
        #endif
    }

    @ViewBuilder
    private var balanceLabels: some View {
        if goal != nil {
            Text("\(allocatedBalance, specifier: "%.6f") \(safeAssetCurrency)")
                .font(.system(.body, design: .monospaced))
                .fontWeight(.medium)
                #if !os(macOS)
                .foregroundColor(.purple)
                #endif
            Text("of \(totalBalance, specifier: "%.4f") total")
                .font(.caption2)
                .foregroundColor(.secondary)
        } else {
            Text("\(totalBalance, specifier: "%.6f") \(safeAssetCurrency)")
                .font(.system(.body, design: .monospaced))
                .fontWeight(.medium)

            if hasOnChainAddress && manualBalance != 0 {
                HStack(spacing: 4) {
                    Text("Chain: \(onChainBalance, specifier: "%.4f")")
                        .font(.caption2)
                        .foregroundColor(.blue)
                    Text("•")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("Manual: \(manualBalance, specifier: "%.4f")")
                        .font(.caption2)
                        .foregroundColor(.green)
                }
            }
        }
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
            // Main Header
            Button(action: onToggleExpanded) {
                HStack(spacing: 12) {
                    // Currency and address info
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(safeAssetCurrency)
                                .font(.headline)
                                .fontWeight(.semibold)
                            
                            if hasMultipleGoalAllocations {
                                Image(systemName: "chart.pie.fill")
                                    .font(.caption)
                                    .foregroundColor(allocationTint)
                            }
                        }
                        
                        if let address = safeAssetAddress {
                            Text("\(String(address.prefix(8)))...\(String(address.suffix(6)))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .monospaced()
                        }

                        if let publicCryptoTrackingStatus {
                            Label(publicCryptoTrackingStatus.title, systemImage: publicCryptoTrackingStatus.systemImage)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        
                        if goal != nil {
                            HStack(spacing: 4) {
                                Image(systemName: "chart.pie.fill")
                                    .font(.caption2)
                                    .foregroundColor(allocationTint)
                                Text("\(Int(goalAllocationPercentage * 100))%")
                                    .font(.caption2)
                                    .fontWeight(.medium)
                                    .foregroundColor(allocationTint)
                                Text("•")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Text("\(allocatedBalance, specifier: "%.4f") \(safeAssetCurrency)")
                                    .font(.caption2)
                                    .foregroundColor(allocationTint)
                            }
                        }
                    }
                    
                    Spacer()
                    
                    // Balance and refresh
                    HStack(spacing: 8) {
                        if hasOnChainAddress {
                            Button(action: {
                                Task {
                                    await refreshBalances()
                                }
                            }) {
                                #if os(macOS)
                                Group {
                                    if isRefreshing || isLoadingBalance {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .frame(width: 20, height: 20)
                                #else
                                Image(systemName: isRefreshing ? "arrow.clockwise.circle.fill" : "arrow.clockwise.circle")
                                    .foregroundColor(isRefreshing ? .gray : .blue)
                                    .imageScale(.medium)
                                #endif
                            }
                            .buttonStyle(PlainButtonStyle())
                            #if os(macOS)
                            .accessibilityLabel("Refresh asset balance")
                            .disabled(isRefreshing || isLoadingBalance)
                            #else
                            .disabled(isRefreshing)
                            #endif
                        }
                        
                        VStack(alignment: .trailing, spacing: 2) {
                            #if os(macOS)
                            if isLoadingBalance && lastBalanceUpdate == nil {
                                Text("—")
                                    .font(.system(.body, design: .monospaced))
                                if goal != nil {
                                    Text("Updating total")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            } else {
                                balanceLabels
                            }
                            #else
                            if isLoadingBalance {
                                ProgressView()
                                    .scaleEffect(0.6)
                            } else {
                                balanceLabels
                            }
                            #endif
                        }
                        
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .foregroundColor(.secondary)
                        .imageScale(.small)
                }
                // Make the entire card hit-testable (background + padding), not just the visible text.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            // Prevent identifier duplication across child nodes in XCTest snapshots.
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("assetRow-\(safeAssetCurrency)")
            .buttonStyle(PlainButtonStyle())
            .padding()
            .background(assetHeaderFill)
            .cornerRadius(12)
        }
            
            // Expanded Content
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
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

                            if let goal, unallocatedAmountForAllocationUI > 0.0000001 {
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
        .sheet(isPresented: $showingAllocationView) {
            AssetSharingView(asset: asset, currentGoalId: goal?.id)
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

                if let goal, unallocatedAmountForAllocationUI > 0.0000001 {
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

    private func allocateAllUnallocated(to goal: Goal) {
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
