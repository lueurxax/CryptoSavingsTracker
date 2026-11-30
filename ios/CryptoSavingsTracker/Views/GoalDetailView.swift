//
//  GoalDetailView.swift
//  CryptoSavingsTracker
//
//  Created by user on 26/07/2025.
//

import SwiftUI
import SwiftData
import Foundation

private extension View {
    @ViewBuilder
    func goalDetailListSurface(_ scheme: ColorScheme) -> some View {
        self
            #if os(macOS)
            .listStyle(.inset)
            #else
            .listStyle(.insetGrouped)
            #endif
            .scrollContentBackground(.hidden)
            .background(DesignSystemColors.canvas(scheme))
    }

    func goalDetailRowSurface(_ scheme: ColorScheme) -> some View {
        listRowBackground(DesignSystemColors.card(scheme))
    }
}

enum GoalDetailDestructiveAction: Equatable {
    case delete
    case cancel
    case finish
}

enum GoalDetailDestructiveActionPolicy {
    static func actions(for lifecycleStatus: GoalLifecycleStatus) -> [GoalDetailDestructiveAction] {
        lifecycleStatus == .active ? [.delete, .cancel, .finish] : [.delete]
    }
}

struct GoalDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    let goal: Goal

    @State private var editingGoal: Goal?
    @State private var showingDeleteConfirmation = false
    @State private var hasStartedDestructiveJourney = false
    @State private var goalPendingCompletion: Goal?
    @State private var lifecycleErrorMessage: String?

    private var fundingBranch: GoalDetailFundingBranch {
        GoalDetailFundingBranch.make(
            lifecycleStatus: goal.lifecycleStatus,
            snapshot: goal.completionSnapshot
        )
    }

    private var destructiveActions: [GoalDetailDestructiveAction] {
        GoalDetailDestructiveActionPolicy.actions(for: goal.lifecycleStatus)
    }

    private var destructiveDialogMessage: String {
        if destructiveActions.contains(.finish) {
            return "Finish records how this goal was funded. Wallet-tracked balances are released automatically; mixed balances may need one choice."
        }
        return "Delete permanently removes this goal and frees any remaining allocations."
    }

    private var goalActionsMenu: some View {
        Menu {
            Button { editingGoal = goal } label: {
                Label("Edit Goal", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) { showingDeleteConfirmation = true } label: {
                Label("Delete Goal", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Goal actions")
        .accessibilityHint("Tap to edit or delete this goal")
    }

    @ToolbarContentBuilder
    private var goalToolbarContent: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .navigationBarTrailing) { goalActionsMenu }
        #else
        ToolbarItem(placement: .primaryAction) {
            Button { editingGoal = goal } label: {
                Label("Edit", systemImage: "pencil")
                    .labelStyle(.titleAndIcon)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button(role: .destructive) { showingDeleteConfirmation = true } label: {
                Label("Delete goal", systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
            .help("Delete goal")
        }
        #endif
    }

    @ViewBuilder
    private var detailContent: some View {
        switch fundingBranch {
        case .active:
            ActiveGoalDetailContent(goal: goal)
        case .finished(let content):
            finishedDetailContent(content: content)
        }
    }

    private func finishedDetailContent(content: FinishedGoalFundingContent) -> some View {
        List {
            finishedGoalSummarySection(content: content)
            FinishedGoalFundingSection(content: content)
            if let description = goal.goalDescription, !description.isEmpty {
                descriptionSection
            }
            if let linkString = goal.link, !linkString.isEmpty {
                linkSection
            }
        }
        .goalDetailListSurface(colorScheme)
        .tint(DesignSystemColors.link(colorScheme))
        .navigationTitle(goal.name)
    }

    private func finishedGoalSummarySection(content: FinishedGoalFundingContent) -> some View {
        Section("Goal Summary") {
            VStack(alignment: .leading, spacing: DesignSystemSpacing.row) {
                summaryRow(label: "Target", value: currencyAmount(goal.targetAmount), highlightsAmount: true)
                summaryRow(label: "Status", value: "Finished")
                switch content {
                case .snapshot(let presentation):
                    summaryRow(
                        label: "Completed",
                        value: presentation.completedAt.formatted(date: .abbreviated, time: .omitted)
                    )
                case .pendingReview:
                    summaryRow(label: "Completed", value: "Pending funding history review")
                }
            }
            .designSystemCard(.featured)
            .listRowBackground(Color.clear)
        }
    }

    private var descriptionSection: some View {
        Section("Notes") {
            Text(goal.goalDescription ?? "")
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .goalDetailRowSurface(colorScheme)
        }
    }

    private var linkSection: some View {
        Section("Link") {
            if let linkString = goal.link,
               let url = URL(string: linkString.contains("://") ? linkString : "https://\(linkString)") {
                Link(destination: url) {
                    Label(url.host ?? linkString, systemImage: "link")
                }
                .foregroundStyle(DesignSystemColors.link(colorScheme))
                .goalDetailRowSurface(colorScheme)
            }
        }
    }

    var body: some View {
        detailContent
            .toolbar { goalToolbarContent }
            // NAV-MOD: MOD-04
            .confirmationDialog(
                "Delete Goal?",
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Goal", role: .destructive) { deleteGoal() }
                if destructiveActions.contains(.cancel) {
                    Button("Cancel Goal (free allocations)", role: .destructive) { cancelGoal() }
                }
                if destructiveActions.contains(.finish) {
                    Button("Finish Goal") { goalPendingCompletion = goal }
                }
                Button("Cancel", role: .cancel) {
                    DIContainer.shared.navigationTelemetryTracker.cancelled(
                        journeyID: NavigationJourney.destructiveDeleteConfirmation,
                        isDirty: false,
                        cancelStage: "destructive_dialog_cancel"
                    )
                }
            } message: {
                Text(destructiveDialogMessage)
            }
            // NAV-MOD: MOD-01
            .sheet(item: $editingGoal) { goal in
                EditGoalView(goal: goal, modelContext: modelContext)
                    .presentationDetents([.large])
            }
            .onChange(of: showingDeleteConfirmation) { _, isPresented in
                if isPresented {
                    hasStartedDestructiveJourney = true
                    DIContainer.shared.navigationTelemetryTracker.flowStarted(
                        journeyID: NavigationJourney.destructiveDeleteConfirmation,
                        entryPoint: "goal_detail_menu"
                    )
                }
            }
            .goalCompletionFlow(request: $goalPendingCompletion) { finishedGoal in
                NotificationCenter.default.post(name: .goalProgressRefreshed, object: finishedGoal)
                if hasStartedDestructiveJourney {
                    DIContainer.shared.navigationTelemetryTracker.flowCompleted(
                        journeyID: NavigationJourney.destructiveDeleteConfirmation,
                        result: "finish_goal"
                    )
                    hasStartedDestructiveJourney = false
                }
            }
            .alert(
                "Goal Not Updated",
                isPresented: Binding(
                    get: { lifecycleErrorMessage != nil },
                    set: { if !$0 { lifecycleErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { lifecycleErrorMessage = nil }
            } message: {
                Text(lifecycleErrorMessage ?? "Unable to update this goal right now.")
            }
    }

    private func currencyAmount(_ amount: Double) -> String {
        "\(String(format: "%.2f", amount)) \(goal.currency)"
    }

    @ViewBuilder
    private func summaryRow(label: String, value: String, highlightsAmount: Bool = false) -> some View {
        AdaptiveSummaryRow(label: label, value: value, highlightsAmount: highlightsAmount)
    }

    private func deleteGoal() {
        Task { @MainActor in
            do {
                try await GoalLifecycleService(modelContext: modelContext).deleteGoal(goal)
                completeDestructiveJourney(result: "delete_goal")
            } catch {
                failLifecycleAction(message: "Unable to delete this goal. Please try again.")
            }
        }
    }

    private func cancelGoal() {
        Task { @MainActor in
            do {
                try await GoalLifecycleService(modelContext: modelContext).cancelGoal(goal)
                completeDestructiveJourney(result: "cancel_goal")
            } catch {
                failLifecycleAction(message: "Unable to cancel this goal. Please try again.")
            }
        }
    }

    private func completeDestructiveJourney(result: String) {
        if hasStartedDestructiveJourney {
            DIContainer.shared.navigationTelemetryTracker.flowCompleted(
                journeyID: NavigationJourney.destructiveDeleteConfirmation,
                result: result
            )
            hasStartedDestructiveJourney = false
        }
    }

    private func failLifecycleAction(message: String) {
        hasStartedDestructiveJourney = false
        lifecycleErrorMessage = message
    }

}

private struct ActiveGoalDetailContent: View {
    #if os(macOS)
    private struct RefreshInputs: Equatable {
        let goalID: UUID
        let goalModificationDate: Date
        let assetIDs: Set<UUID>
        let transactionIDs: Set<UUID>
        let revision: Int
        let refreshRevolut: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    private static let refreshOriginKey = "activeGoalDetail.refreshOrigin"
    @State private var refreshOrigin = UUID()
    @State private var refreshRevision = 0
    #endif

    private enum AssetMutationAction {
        case deleteSingle(Asset)
        case deleteMultiple([Asset])

        var assetIDs: [UUID] {
            switch self {
            case .deleteSingle(let asset):
                return [asset.id]
            case .deleteMultiple(let assets):
                return assets.map(\.id)
            }
        }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    let goal: Goal

    @Query private var allAssets: [Asset]
    @Query(sort: \Transaction.date, order: .reverse) private var allTransactions: [Transaction]
    @State private var showingAddAsset = false
    @State private var editingAsset: AssetBalanceSourceDraft?
    @State private var cashRoute: CashFlowRoute?
    @State private var paymentAsset: Asset?
    @State private var historyAsset: Asset?
    @State private var showsCashHistory = false
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]
    @State private var showingTransactionAssetPicker = false
    @State private var selectedAssetForAddTransaction: Asset?
    @State private var expandedAssets: Set<UUID> = []
    @StateObject private var goalViewModel: GoalViewModel
    @State private var lastRefresh: Date?
    @State private var assetMutationRetryState =
        PersistenceMutationRetryPresentationState<AssetMutationAction>()

    init(goal: Goal) {
        self.goal = goal
        // #Predicate cannot traverse optional to-many arrays, so fetch all assets
        // and filter in the computed property instead.
        self._allAssets = Query(sort: \Asset.currency)
        self._goalViewModel = StateObject(wrappedValue: GoalViewModel(goal: goal))
    }

    private var goalAssets: [Asset] {
        goalAssets(in: CashFlowLedger.projected(in: modelContext))
    }

    private func goalAssets(in ledger: CashFlowLedgerState) -> [Asset] {
        allAssets.filter { asset in
            if ledger.hasProjectedAllocations(for: asset.id) {
                return ledger.allocations(for: asset)[goal.id] != nil
            }
            return hasStoredAllocation(asset)
        }
    }

    private func hasStoredAllocation(_ asset: Asset) -> Bool {
        (asset.allocations ?? []).contains { $0.goal?.id == goal.id }
    }

    private func goalTransactions(assets: [Asset]) -> [Transaction] {
        let goalAssetIDs = Set(assets.map(\.id)).union(allAssets.lazy.filter(hasStoredAllocation).map(\.id))
        return allTransactions.filter { transaction in
            guard let assetID = transaction.asset?.id else { return false }
            return goalAssetIDs.contains(assetID)
        }
    }

    private var goalSummarySection: some View {
        Section("Goal Summary") {
            VStack(alignment: .leading, spacing: DesignSystemSpacing.row) {
                summaryRow(label: "Target", value: currencyAmount(goal.targetAmount))
                summaryRow(label: "Current", value: currencyAmount(goalViewModel.currentTotal), highlightsAmount: true)
                summaryRow(
                    label: "Progress",
                    value: "\(Int((goalViewModel.progress * 100).rounded()))%"
                )
                .accessibilityIdentifier("goalSummaryProgress")
                DesignSystemLinearProgress(progress: goalViewModel.progress, accessibilityLabel: Text("Goal progress"))
                    .accessibilityHidden(true)
                summaryRow(
                    label: "Deadline",
                    value: "\(goal.deadline.formatted(date: .abbreviated, time: .omitted))"
                        + " (\(goal.daysRemaining) days remaining)"
                )
                summaryRow(label: "Suggested daily deposit", value: currencyAmount(goalViewModel.suggestedDeposit))

                VStack(alignment: .leading, spacing: 4) {
                    Button { Task { await refreshBalances() } } label: {
                        Label(goalViewModel.isLoading ? "Refreshing balances…" : "Refresh balances",
                              systemImage: "arrow.clockwise")
                    }
                    .disabled(goalViewModel.isLoading)
                    .buttonStyle(.borderless)
                    .tint(DesignSystemColors.link(colorScheme))
                    .platformTouchTarget()

                    if let lastRefresh {
                        Text("Updated \(lastRefresh, format: .relative(presentation: .named))")
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
            }
            .designSystemCard(.featured)
            .listRowBackground(Color.clear)

            if let balanceRefreshError = goalViewModel.balanceRefreshError {
                ErrorBannerView(
                    error: balanceRefreshError,
                    onRetry: { await refreshBalances() },
                    onDismiss: { goalViewModel.balanceRefreshError = nil }
                )
                .goalDetailRowSurface(colorScheme)
            }
        }
    }

    private func activeAssetsSection(assets: [Asset], ledger: CashFlowLedgerState) -> some View {
        Section("Assets") {
            if assets.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No assets added").font(.headline)
                    Text("Add an asset to start tracking real progress toward this goal.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Button("Add Asset") { showingAddAsset = true }
                        .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                        .accessibilityIdentifier("addAssetButton")
                }
                .padding(.vertical, 8)
                .goalDetailRowSurface(colorScheme)
            } else {
                ForEach(assets) { asset in
                    VStack(alignment: .leading, spacing: 4) {
                        AssetRowView(
                            asset: asset,
                            goal: goal,
                            cashFlow: ledger,
                            isExpanded: expandedAssets.contains(asset.id),
                            onToggleExpanded: {
                                withAnimation(assetExpansionAnimation) {
                                    if expandedAssets.contains(asset.id) {
                                        expandedAssets.remove(asset.id)
                                    } else {
                                        expandedAssets.insert(asset.id)
                                    }
                                }
                            },
                            onEdit: { editingAsset = AssetBalanceSourceDraft(asset: asset) },
                            onDelete: {
                                performAssetMutation(.deleteSingle(asset))
                            }
                        )
                        if asset.isManualFiatCash, goal.lifecycleStatus == .active,
                           ledger.allocations(for: asset)[goal.id] != nil {
                            Menu {
                                Button("Replace goal cash") {
                                    cashRoute = .replacement(goalID: goal.id, cashAssetID: asset.id)
                                }
                                Button("Set aside cash for a payment") { paymentAsset = asset }
                            } label: {
                                Label("Manage cash", systemImage: "banknote")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.borderless)
                            .tint(DesignSystemColors.link(colorScheme))
                            .platformTouchTarget()
                            .accessibilityLabel("Manage cash for \(asset.currency.uppercased())")
                            .accessibilityIdentifier("goalCashActions-\(asset.currency.uppercased())")
                        } else if asset.isCrypto {
                            Button("\(asset.currency.uppercased()) transaction history") { historyAsset = asset }
                                .platformTouchTarget()
                                .goalDetailRowSurface(colorScheme)
                        }
                    }
                    .goalDetailRowSurface(colorScheme)
                }
                .onDelete(perform: deleteAssets)
                #if !os(macOS)
                .animation(.default, value: assets.count)
                #endif

                Button("Add Asset") { showingAddAsset = true }
                    .accessibilityIdentifier("addAssetButton")
                    .goalDetailRowSurface(colorScheme)
            }
        }
    }

    private func transactionsSection(transactions: [Transaction], hasAssets: Bool, canAdd: Bool) -> some View {
        Section("Transactions") {
            if transactions.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No transactions yet").font(.headline)
                    Text("Record a deposit when you add funds toward this goal.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Button { presentAddTransaction() } label: {
                        Label(hasAssets ? "Add Transaction" : "Add Asset First", systemImage: "plus.circle")
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("goalDetailAddTransactionButton")
                }
                .padding(.vertical, 8)
                .accessibilityIdentifier("goalDetailZeroTransactions")
                .goalDetailRowSurface(colorScheme)
            } else {
                ForEach(transactions) { transaction in
                    transactionRow(transaction)
                        .goalDetailRowSurface(colorScheme)
                }
                if canAdd {
                    Button { presentAddTransaction() } label: {
                        Label("Add Transaction", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("goalDetailAddTransactionButton")
                    .goalDetailRowSurface(colorScheme)
                }
            }
        }
    }

    private var descriptionSection: some View {
        Section("Notes") {
            Text(goal.goalDescription ?? "")
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .goalDetailRowSurface(colorScheme)
        }
    }

    private var linkSection: some View {
        Section("Link") {
            if let linkString = goal.link,
               let url = URL(string: linkString.contains("://") ? linkString : "https://\(linkString)") {
                Link(destination: url) {
                    Label(url.host ?? linkString, systemImage: "link")
                }
                .foregroundStyle(DesignSystemColors.link(colorScheme))
                .goalDetailRowSurface(colorScheme)
            }
        }
    }

    var body: some View {
        detailWithSheets
            .onReceive(NotificationCenter.default.publisher(for: .goalProgressRefreshed), perform: goalProgressRefreshed)
            .onReceive(NotificationCenter.default.publisher(for: .goalUpdated)) { notification in
                guard (notification.userInfo?["goalIds"] as? [UUID])?.contains(goal.id) == true else { return }
                goalProgressRefreshed(notification)
            }
            .alert("Asset Not Deleted", isPresented: assetMutationAlert) {
                Button("Retry") { retryAssetMutation() }
                Button("Cancel", role: .cancel) { assetMutationRetryState.cancel() }
            } message: {
                Text(assetMutationRetryState.errorMessage ?? "Please try again.")
            }
    }

    private var assetMutationAlert: Binding<Bool> {
        Binding(
            get: { assetMutationRetryState.isPresented },
            set: { isPresented in
                if !isPresented { assetMutationRetryState.presentationDismissed() }
            }
        )
    }
}

extension ActiveGoalDetailContent {
    private var detailWithSheets: some View {
        refreshingDetail
            // NAV-MOD: MOD-01
            .sheet(isPresented: $showingAddAsset) {
                AddAssetView(goal: goal)
                #if os(iOS)
                    .presentationDetents([.large])
                #endif
            }
            // NAV-MOD: MOD-01
            .sheet(item: $editingAsset) { draft in
                AddAssetView(goal: goal, bankDraft: draft)
            }
            .onChange(of: Set(cashFlowRevisions.map(\.revisionID))) { _, _ in
                Task { await loadBalances() }
            }
            // NAV-MOD: MOD-01
            .sheet(isPresented: $showsCashHistory) { CashOperationHistorySheet() }
            // NAV-MOD: MOD-01
            .sheet(item: $cashRoute) { CashFlowSheet(route: $0).environment(\.modelContext, modelContext) }
            // NAV-MOD: MOD-01
            .sheet(item: $paymentAsset) {
                CashPaymentProtectionSheet(asset: $0, goal: goal)
            }
            // NAV-MOD: MOD-01
            .sheet(item: $historyAsset) { asset in
                TransactionHistorySheet(asset: asset)
            }
            // NAV-MOD: MOD-01
            .sheet(item: $selectedAssetForAddTransaction) { asset in
                AddTransactionView(asset: asset, suggestedGoalID: goal.id)
                #if os(iOS)
                    .presentationDetents([.large])
                #endif
            }
            // NAV-MOD: MOD-01
            .sheet(isPresented: $showingTransactionAssetPicker) {
                GoalTransactionAssetPicker(
                    assets: goalAssets.filter { !$0.isRevolutBacked },
                    onSelect: selectTransactionAsset,
                    onCancel: { showingTransactionAssetPicker = false }
                )
                #if os(macOS)
                    .frame(minWidth: 400, minHeight: 300)
                #endif
            }
    }

    private var refreshingDetail: some View {
        let ledger = CashFlowLedger.projected(in: modelContext)
        let assets = goalAssets(in: ledger)
        let transactions = goalTransactions(assets: assets)
        #if os(macOS)
        let bankAssets = assets.filter(\.isRevolutBacked)
        #endif
        return detailList(assets: assets, transactions: transactions, ledger: ledger)
        #if os(macOS)
            .task(id: RefreshInputs(
                goalID: goal.id,
                goalModificationDate: goal.lastModifiedDate,
                assetIDs: Set(assets.map(\.id)),
                transactionIDs: Set(transactions.map(\.id)),
                revision: refreshRevision,
                refreshRevolut: scenePhase == .active && !bankAssets.isEmpty
            )) {
                guard bankAssets.isEmpty || scenePhase == .active else { return }
                await loadBalances()
                if !bankAssets.isEmpty { await observeRevolutBalances(bankAssets) }
            }
        #else
            .onChange(of: goal.id) { _, _ in
                goalViewModel.updateGoal(goal)
                goalViewModel.setModelContext(modelContext)
                Task { await goalViewModel.refreshValues() }
            }
            .onChange(of: assets.count) { _, _ in
                Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    await goalViewModel.refreshValues()
                }
            }
            .onChange(of: allAssets.count) { _, _ in
                Task { await goalViewModel.refreshValues() }
            }
            .onChange(of: allTransactions.count) { _, _ in
                Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    await goalViewModel.refreshValues()
                }
            }
            .task(id: goal.id) {
                await loadBalances()
            }
        #endif
    }

    private func detailList(assets: [Asset], transactions: [Transaction], ledger: CashFlowLedgerState) -> some View {
        List {
            goalSummarySection
            if ledger.entries.contains(where: {
                $0.kind == .exchange && $0.status == .awaitingCash && $0.affectedGoalIDs.contains(goal.id)
            }) {
                Button {
                    showsCashHistory = true
                } label: {
                    Label("Exchange in progress", systemImage: "clock")
                }
                .platformTouchTarget()
                .goalDetailRowSurface(colorScheme)
            }
            activeAssetsSection(assets: assets, ledger: ledger)
            let canAddTransaction = assets.isEmpty || assets.contains(where: { !$0.isRevolutBacked })
            if !transactions.isEmpty || canAddTransaction {
                transactionsSection(transactions: transactions, hasAssets: !assets.isEmpty, canAdd: canAddTransaction)
            }
            if let description = goal.goalDescription, !description.isEmpty { descriptionSection }
            if let linkString = goal.link, !linkString.isEmpty { linkSection }
        }
        .goalDetailListSurface(colorScheme)
        .tint(DesignSystemColors.link(colorScheme))
        .navigationTitle(goal.name)
    }

    private func goalProgressRefreshed(_ notification: Notification) {
        if let changedGoal = notification.object as? Goal, changedGoal.id != goal.id {
            return
        }
        #if os(macOS)
        guard notification.userInfo?[Self.refreshOriginKey] as? UUID != refreshOrigin else { return }
        refreshRevision &+= 1
        #else
        Task { await goalViewModel.refreshValues() }
        #endif
    }

    private func selectTransactionAsset(_ asset: Asset) {
        showingTransactionAssetPicker = false
        DispatchQueue.main.async { selectedAssetForAddTransaction = asset }
    }

    private var assetExpansionAnimation: Animation? {
        #if os(macOS)
        nil
        #else
        .default
        #endif
    }

    #if os(macOS)
    private func observeRevolutBalances(_ assets: [Asset]) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            if await goalViewModel.refreshSyncedRevolutBalances(assets) {
                NotificationCenter.default.post(
                    name: .goalProgressRefreshed,
                    object: goal,
                    userInfo: [Self.refreshOriginKey: refreshOrigin]
                )
            }
        }
    }
    #endif

    private func loadBalances() async {
        goalViewModel.updateGoal(goal)
        goalViewModel.setModelContext(modelContext)
        await goalViewModel.refreshValues()
    }

    private func refreshBalances() async {
        BalanceCacheManager.shared.clearCache()
        for asset in goalAssets where asset.isRevolutBacked {
            _ = await RevolutAssetBalances.shared.refreshLinkedBalance(assetID: asset.id)
        }
        await goalViewModel.refreshValues()
        await MainActor.run {
            lastRefresh = Date()
            #if os(macOS)
            NotificationCenter.default.post(
                name: .goalProgressRefreshed,
                object: goal,
                userInfo: [Self.refreshOriginKey: refreshOrigin]
            )
            #else
            NotificationCenter.default.post(name: .goalProgressRefreshed, object: goal)
            #endif
        }
    }

    private func currencyAmount(_ amount: Double) -> String {
        "\(String(format: "%.2f", amount)) \(goal.currency)"
    }

    @ViewBuilder
    private func summaryRow(label: String, value: String, highlightsAmount: Bool = false) -> some View {
        AdaptiveSummaryRow(label: label, value: value, highlightsAmount: highlightsAmount)
    }

    private func transactionRow(_ transaction: Transaction) -> some View {
        let details = VStack(alignment: .leading, spacing: 4) {
            Text(transaction.comment?.isEmpty == false ? transaction.comment ?? "Transaction" : "Transaction")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(transaction.date, format: .dateTime.day().month(.abbreviated).year())
                .font(.footnote)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
        let currency = transaction.asset?.currency ?? goal.currency
        let number = CurrencyFormatter.assetNumber(
            CashFlowMath.decimal(transaction.amount), currency: currency, locale: locale
        )
        let amount = Text("\(number) \(currency)")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(transaction.amount >= 0
                ? DesignSystemColors.success(colorScheme)
                : DesignSystemColors.error(colorScheme))

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                details
                Spacer(minLength: 0)
                amount.fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                details
                amount
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("goalDetailTransactionRow")
    }

    private func presentAddTransaction() {
        let eligible = goalAssets.filter { !$0.isRevolutBacked }
        switch eligible.count {
        case 0:
            showingAddAsset = true
        case 1:
            selectedAssetForAddTransaction = eligible[0]
        default:
            showingTransactionAssetPicker = true
        }
    }

    private func deleteAssets(offsets: IndexSet) {
        let assetsToDelete = offsets.map { goalAssets[$0] }
        performAssetMutation(.deleteMultiple(assetsToDelete))
    }

    private func performAssetMutation(_ action: AssetMutationAction) {
        var retryState = assetMutationRetryState
        let didSucceed = retryState.perform(action) {
            try executeAssetMutation(action)
        }
        assetMutationRetryState = retryState
        if didSucceed {
            removeExpandedAssetIDs(action.assetIDs)
        }
    }

    private func retryAssetMutation() {
        Task { @MainActor in
            var retryState = assetMutationRetryState
            let action = retryState.action
            let didSucceed = await retryState.retryAfterDismissal { action in
                try executeAssetMutation(action)
            }
            assetMutationRetryState = retryState
            if didSucceed, let action {
                removeExpandedAssetIDs(action.assetIDs)
            }
        }
    }

    private func executeAssetMutation(_ action: AssetMutationAction) throws {
        let service = DIContainer.shared.makeAssetMutationService(modelContext: modelContext)
        switch action {
        case .deleteSingle(let asset):
            try service.deleteAsset(asset)
        case .deleteMultiple(let assets):
            try service.deleteAssets(assets)
        }
    }

    private func removeExpandedAssetIDs(_ assetIDs: [UUID]) {
        withAnimation(assetExpansionAnimation) {
            for assetID in assetIDs {
                expandedAssets.remove(assetID)
            }
        }
    }
}

private struct GoalTransactionAssetPicker: View {
    @Environment(\.colorScheme) private var colorScheme

    let assets: [Asset]
    let onSelect: (Asset) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List(assets) { asset in
                Button {
                    onSelect(asset)
                } label: {
                    HStack {
                        Label(asset.currency, systemImage: "bitcoinsign.circle")
                        Spacer()
                        Text("\((asset.transactions ?? []).count) transactions")
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                .accessibilityIdentifier("goalDetailTransactionAsset-\(asset.currency)")
                .goalDetailRowSurface(colorScheme)
            }
            .goalDetailListSurface(colorScheme)
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Choose Asset")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }
}
