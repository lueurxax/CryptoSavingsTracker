//
//  TransactionHistoryView.swift
//  CryptoSavingsTracker
//
//  Created by Assistant on 11/08/2025.
//

import SwiftUI
import SwiftData

struct TransactionHistoryView: View {
    private enum MutationAction {
        case delete(Transaction)
    }

    let asset: Asset
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .dateDescending
    @State private var filterType: FilterType = .all
    @State private var showingAddTransaction = false
    @State private var cashRoute: CashFlowRoute?
    @State private var transferSource: Transaction?
    @State private var mutationRetryState = PersistenceMutationRetryPresentationState<MutationAction>()
    
    enum SortOrder: String, CaseIterable {
        case dateDescending = "Newest First"
        case dateAscending = "Oldest First"
        case amountDescending = "Largest First"
        case amountAscending = "Smallest First"
    }
    
    enum FilterType: String, CaseIterable {
        case all = "All"
        case deposits = "Deposits"
        case withdrawals = "Withdrawals"
    }

    private var manualTransactions: [Transaction] {
        (asset.transactions ?? []).filter { $0.source == .manual }
    }

    private var filteredTransactions: [Transaction] {
        var transactions = manualTransactions
        if asset.isCrypto {
            transactions += (asset.transactions ?? []).filter(\.isVerifiedOnChainMovement)
        }
        
        // Apply filter
        switch filterType {
        case .deposits:
            transactions = transactions.filter { $0.amount > 0 }
        case .withdrawals:
            transactions = transactions.filter { $0.amount < 0 }
        case .all:
            break
        }
        
        // Apply search
        if !searchText.isEmpty {
            transactions = transactions.filter { transaction in
                if let comment = transaction.comment {
                    return comment.localizedCaseInsensitiveContains(searchText)
                }
                return formatAmount(transaction.amount).contains(searchText)
            }
        }
        
        // Apply sort
        switch sortOrder {
        case .dateDescending:
            transactions.sort { $0.date > $1.date }
        case .dateAscending:
            transactions.sort { $0.date < $1.date }
        case .amountDescending:
            transactions.sort { abs($0.amount) > abs($1.amount) }
        case .amountAscending:
            transactions.sort { abs($0.amount) < abs($1.amount) }
        }
        
        return transactions
    }
    
    @ViewBuilder
    private var headerBalance: some View {
        #if REVOLUT_SANDBOX
        if asset.revolutEnrollmentCurrency != nil {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                Text(RevolutBoundary.projection(for: asset, now: tick.date).map {
                    RevolutWireMoney($0.balance, $0.currency).label
                } ?? "Balance unknown")
            }
        } else { Text(!trackedBalanceIsKnown ? "Balance unknown" : formatAmount(totalBalance)) }
        #else
        Text(!trackedBalanceIsKnown ? "Balance unknown" : formatAmount(totalBalance))
        #endif
    }

    private var totalBalance: Double { asset.isCrypto ? asset.currentAmount : asset.manualBalance }
    private var trackedBalanceIsKnown: Bool {
        guard let chain = asset.chainId, !chain.isEmpty, let address = asset.address, !address.isEmpty else {
            return asset.isManuallyTracked
        }
        return BalanceCacheManager.shared.getCachedBalance(
            for: BalanceCacheManager.balanceCacheKey(chainId: chain, address: address, symbol: asset.currency)
        ) != nil
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Summary Header
            summaryHeader
            
            // Filters
            filterSection
            
            // Transaction List
            if filteredTransactions.isEmpty {
                emptyState
            } else {
                transactionList
            }
        }
        .navigationTitle("Transaction History")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(text: $searchText, prompt: "Search transactions")
        .sheet(isPresented: $showingAddTransaction) {
            AddTransactionView(asset: asset)
        }
        .sheet(item: $cashRoute) { CashFlowSheet(route: $0) }
        .sheet(item: $transferSource) { OwnCashTransferSheet(outgoing: $0) }
        .toolbar {
            if asset.isCrypto {
                ToolbarItem {
                    Button("Record exchange") { cashRoute = .exchange(assetID: asset.id) }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddTransaction = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert(
            "Transaction Not Deleted",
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
    
    private func formatAmount(_ amount: Double) -> String {
        CurrencyFormatter.assetNumber(CashFlowMath.decimal(amount), currency: asset.currency, locale: locale)
    }

    private var summaryHeader: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text("Total Balance")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    headerBalance
                        .font(.title)
                        .fontWeight(.bold)
                    
                    Text(asset.currency)
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
            }
            
            HStack(spacing: 20) {
                VStack(spacing: 4) {
                    Text(asset.isCrypto ? "Manual deposits" : "Deposits")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    Text(formatAmount(manualTransactions.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }))
                        .font(.callout)
                        .fontWeight(.medium)
                        .foregroundColor(VisualComponentTokens.statusSuccess)
                }
                
                Divider()
                    .frame(height: 30)
                
                VStack(spacing: 4) {
                    Text(asset.isCrypto ? "Manual withdrawals" : "Withdrawals")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    Text(formatAmount(abs(manualTransactions.filter { $0.amount < 0 }.reduce(0) { $0 + $1.amount })))
                        .font(.callout)
                        .fontWeight(.medium)
                        .foregroundColor(VisualComponentTokens.statusError)
                }
                
                Divider()
                    .frame(height: 30)
                
                VStack(spacing: 4) {
                    Text(asset.isCrypto ? "Manual count" : "Count")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    Text("\(manualTransactions.count)")
                        .font(.callout)
                        .fontWeight(.medium)
                }
            }
        }
        .padding()
        #if os(iOS)
        .background(SystemBackgrounds.muted)
        #else
        .background(Color.gray.opacity(0.1))
        #endif
    }
    
    private var filterSection: some View {
        VStack(spacing: 12) {
            Picker("Filter", selection: $filterType) {
                ForEach(FilterType.allCases, id: \.self) { type in
                    Text(type.rawValue).tag(type)
                }
            }
            .pickerStyle(.segmented)
            
            HStack {
                Text("Sort by:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                Picker("Sort", selection: $sortOrder) {
                    ForEach(SortOrder.allCases, id: \.self) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .pickerStyle(.menu)
                
                Spacer()
            }
        }
        .padding()
        .background(SystemBackgrounds.base)
    }
    
    private var transactionList: some View {
        List {
            ForEach(filteredTransactions) { transaction in
                HStack {
                    TransactionRow(transaction: transaction, currency: asset.currency)
                    if CashFlowService.isEligibleMovement(transaction, positive: transaction.amount > 0) {
                        Menu("Cash actions", systemImage: "ellipsis.circle") {
                            if transaction.amount > 0 {
                                Button("Allocate salary") {
                                    cashRoute = .salary(assetID: asset.id, transactionID: transaction.id)
                                }
                            } else {
                                Button("Record exchange") {
                                    cashRoute = .exchange(assetID: asset.id, transactionID: transaction.id)
                                }
                                Button("Link own transfer") { transferSource = transaction }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .platformTouchTarget()
                        .accessibilityLabel("Cash actions")
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if transaction.source == .manual {
                        Button(role: .destructive) {
                            deleteTransaction(transaction)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }
    
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            
            Text("No transactions found")
                .font(.headline)
            
            Text("Try adjusting your filters or search terms")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
    
    private func deleteTransaction(_ transaction: Transaction) {
        Task { @MainActor in
            var retryState = mutationRetryState
            _ = await retryState.performAdmitted(.delete(transaction)) {
                try executeMutation(.delete(transaction))
            }
            mutationRetryState = retryState
        }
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

    private func executeMutation(_ action: MutationAction) throws {
        switch action {
        case .delete(let transaction):
            try withAnimation {
                try DIContainer.shared.makeTransactionMutationService(modelContext: modelContext)
                    .deleteTransaction(transaction)
            }
        }
    }
}

struct TransactionRow: View {
    @Environment(\.locale) private var locale
    let transaction: Transaction
    let currency: String
    
    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: transaction.amount > 0 ? "arrow.down.circle" : "arrow.up.circle")
                        .foregroundColor(transaction.amount > 0 ? VisualComponentTokens.statusSuccess : VisualComponentTokens.statusError)
                        .font(.caption)
                    
                    Text(CurrencyFormatter.assetNumber(
                        CashFlowMath.decimal(abs(transaction.amount)), currency: currency, locale: locale
                    ))
                        .font(.callout)
                        .fontWeight(.medium)
                    
                    Text(currency)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Text(dateFormatter.string(from: transaction.date))
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                if let comment = transaction.comment, !comment.isEmpty {
                    Text(comment)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }
            
            Spacer()
            
            Text(transaction.amount > 0 ? "+" : "")
                .foregroundColor(transaction.amount > 0 ? VisualComponentTokens.statusSuccess : VisualComponentTokens.statusError) +
            Text(CurrencyFormatter.assetNumber(
                CashFlowMath.decimal(transaction.amount), currency: currency, locale: locale
            ))
                .foregroundColor(transaction.amount > 0 ? VisualComponentTokens.statusSuccess : VisualComponentTokens.statusError)
                .fontWeight(.medium)
        }
        .padding(.vertical, 4)
    }
}
