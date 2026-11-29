//
//  TransactionHistoryView.swift
//  CryptoSavingsTracker
//
//  Created by Assistant on 11/08/2025.
//

import SwiftUI
import SwiftData

struct TransactionHistorySheet: View {
    @Environment(\.dismiss) private var dismiss

    let asset: Asset

    var body: some View {
        NavigationStack {
            TransactionHistoryView(asset: asset, onDone: dismiss.callAsFunction)
        }
        #if os(macOS)
        .frame(minWidth: 510, minHeight: 480)
        #endif
    }
}

struct TransactionHistoryView: View {
    private enum MutationAction {
        case delete(Transaction)
    }

    let asset: Asset
    private let onDone: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .dateDescending
    @State private var filterType: FilterType = .all
    @State private var showingAddTransaction = false
    @State private var cashRoute: CashFlowRoute?
    @State private var transferSource: Transaction?
    @State private var mutationRetryState = PersistenceMutationRetryPresentationState<MutationAction>()
    
    init(asset: Asset, onDone: (() -> Void)? = nil) {
        self.asset = asset
        self.onDone = onDone
    }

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
                if let projection = RevolutBoundary.projection(for: asset, now: tick.date) {
                    Text(RevolutWireMoney(projection.balance, projection.currency).label)
                        .designSystemAmount(.title2.bold())
                } else {
                    unknownBalance
                }
            }
        } else {
            ordinaryBalance
        }
        #else
        ordinaryBalance
        #endif
    }

    @ViewBuilder
    private var ordinaryBalance: some View {
        if trackedBalanceIsKnown {
            Text("\(formatAmount(totalBalance)) \(asset.currency)")
                .designSystemAmount(.title2.bold())
        } else {
            unknownBalance
        }
    }

    private var unknownBalance: some View {
        Group {
            Text("Balance unknown")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.warning(colorScheme))
            Text(asset.currency)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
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
            VStack(spacing: DesignSystemSpacing.row) {
                summaryHeader
                filterSection
            }
            .padding(DesignSystemLayout.contentInset)
            
            // Transaction List
            if filteredTransactions.isEmpty {
                emptyState
            } else {
                transactionList
            }
        }
        .background(DesignSystemColors.canvas(colorScheme))
        .tint(DesignSystemColors.link(colorScheme))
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
            if let onDone {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDone)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("transactionHistoryDone")
                }
            }
            if asset.isCrypto {
                ToolbarItem {
                    Button("Record exchange") { cashRoute = .exchange(assetID: asset.id) }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddTransaction = true
                } label: {
                    Label("Add Transaction", systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("historyAddTransaction")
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
        VStack(alignment: .leading, spacing: DesignSystemSpacing.row) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total Balance")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                headerBalance
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("transactionHistoryBalance")

            let deposits = manualTransactions.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }
            let withdrawals = manualTransactions.filter { $0.amount < 0 }.reduce(0) { $0 + $1.amount }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DesignSystemSpacing.section) {
                    historyStats(deposits: deposits, withdrawals: withdrawals)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: DesignSystemSpacing.compact) {
                    historyStats(deposits: deposits, withdrawals: withdrawals)
                }
            }
        }
        .designSystemCard(.featured)
    }

    @ViewBuilder
    private func historyStats(deposits: Double, withdrawals: Double) -> some View {
        historyStat(
            title: asset.isCrypto ? "Manual deposits" : "Deposits",
            value: formatAmount(deposits),
            valueColor: DesignSystemColors.success(colorScheme)
        )
        historyStat(
            title: asset.isCrypto ? "Manual withdrawals" : "Withdrawals",
            value: formatAmount(abs(withdrawals)),
            valueColor: DesignSystemColors.error(colorScheme)
        )
        historyStat(
            title: asset.isCrypto ? "Manual count" : "Count",
            value: "\(manualTransactions.count)",
            valueColor: DesignSystemColors.primaryText(colorScheme)
        )
    }

    private func historyStat(title: LocalizedStringKey, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Text(value)
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(valueColor)
        }
        .accessibilityElement(children: .combine)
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
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                
                Picker("Sort", selection: $sortOrder) {
                    ForEach(SortOrder.allCases, id: \.self) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .pickerStyle(.menu)
                
                Spacer()
            }
        }
        .designSystemCard(.groupedFields)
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
                .listRowBackground(DesignSystemColors.card(colorScheme))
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
        .scrollContentBackground(.hidden)
    }
    
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48))
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            
            Text("No transactions found")
                .font(.headline)
            
            Text("Try adjusting your filters or search terms")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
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
    @Environment(\.colorScheme) private var colorScheme
    let transaction: Transaction
    let currency: String
    
    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }
    
    private var amountColor: Color {
        transaction.amount > 0 ? DesignSystemColors.success(colorScheme) : DesignSystemColors.error(colorScheme)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                transactionDetails
                Spacer()
                signedAmount.fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                transactionDetails
                signedAmount
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    private var transactionDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: transaction.amount > 0 ? "arrow.down.circle" : "arrow.up.circle")
                    .foregroundStyle(amountColor)
                    .font(.caption)

                Text(CurrencyFormatter.assetNumber(
                    CashFlowMath.decimal(abs(transaction.amount)), currency: currency, locale: locale
                ))
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                Text(currency)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            Text(dateFormatter.string(from: transaction.date))
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            if let comment = transaction.comment, !comment.isEmpty {
                Text(comment)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .lineLimit(2)
            }
        }
    }

    private var signedAmount: some View {
        let sign = transaction.amount > 0 ? "+" : ""
        let formatted = CurrencyFormatter.assetNumber(
            CashFlowMath.decimal(transaction.amount), currency: currency, locale: locale
        )
        return Text("\(sign)\(formatted)")
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(amountColor)
    }
}
