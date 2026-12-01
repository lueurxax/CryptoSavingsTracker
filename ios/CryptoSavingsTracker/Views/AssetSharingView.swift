//
//  AssetSharingView.swift
//  CryptoSavingsTracker
//

import SwiftUI
import SwiftData

struct AssetSharingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Goal.name)
    private var allGoals: [Goal]
    
    let asset: Asset
    let currentGoalId: UUID?
    private let prefillRemaining: Bool
    @State private var allocations: [UUID: Double] = [:]
    @State private var hasLoadedInitial = false
    @State private var fetchedOnChainBalance: Double? = nil
    @State private var isLoadingBalance: Bool = false
    @State private var isSaving: Bool = false
    @State private var bankReceipt: RevolutAllocationReceipt?
    @State private var isReloadingBank = false
    @State private var bankRefreshError: String?
    @State private var didPrefillRemaining = false
    @State private var saveError: String?
    @State private var legacyReviewCoordinator = LegacyFinishedAllocationReviewCoordinator()

    init(asset: Asset, currentGoalId: UUID? = nil, prefillRemaining: Bool = false) {
        self.asset = asset
        self.currentGoalId = currentGoalId
        self.prefillRemaining = prefillRemaining
    }

    private var hasOnChainAddress: Bool {
        guard
            let chainId = asset.chainId, !chainId.isEmpty,
            let address = asset.address, !address.isEmpty
        else { return false }
        return true
    }

    private var bestKnownBalance: Double {
        // Prefer a fresh fetch when available, otherwise fall back to cached on-chain + manual.
        let cached = asset.currentAmount
        guard let fetchedOnChainBalance else { return cached }
        return max(cached, asset.manualBalance + fetchedOnChainBalance)
    }
    
    private var activeGoals: [Goal] {
        allGoals.filter { $0.lifecycleStatus == .active }
    }

    private var existingAllocationEntries: [AssetAllocationEditorEntry] {
        (asset.allocations ?? []).compactMap { allocation in
            guard let goal = allocation.goal else { return nil }
            let finishedState = AssetAllocationEditorPolicy.finishedState(
                allocationID: allocation.id,
                goalID: goal.id,
                assetID: asset.id,
                amount: allocation.amountValue,
                goalStatus: goal.lifecycleStatus,
                hasCompletionSnapshotData: goal.completionSnapshotData != nil,
                snapshot: goal.completionSnapshot
            )
            return AssetAllocationEditorEntry(
                allocationID: allocation.id,
                assetID: asset.id,
                goalID: goal.id,
                goalName: goal.name,
                status: goal.lifecycleStatus,
                amount: allocation.amountValue,
                finishedState: finishedState
            )
        }
    }

    private var pendingReviewEntries: [AssetAllocationEditorEntry] {
        existingAllocationEntries
            .filter {
                $0.finishedState == .pendingReview
                    && AssetAllocationEditorPolicy.shouldPresentAllocation(amount: $0.amount)
            }
            .sorted { $0.goalName.localizedCaseInsensitiveCompare($1.goalName) == .orderedAscending }
    }

    private var reservedAsSpentEntries: [AssetAllocationEditorEntry] {
        existingAllocationEntries
            .filter {
                $0.finishedState == .reservedAsSpent
                    && AssetAllocationEditorPolicy.shouldPresentAllocation(amount: $0.amount)
            }
            .sorted { $0.goalName.localizedCaseInsensitiveCompare($1.goalName) == .orderedAscending }
    }

    private var invalidFinishedEntries: [AssetAllocationEditorEntry] {
        existingAllocationEntries.filter {
            $0.status == .finished
                && $0.finishedState == nil
                && AssetAllocationEditorPolicy.shouldPresentAllocation(amount: $0.amount)
        }
    }

    private var pendingReviewGoals: [Goal] {
        let goalIDs = Set(pendingReviewEntries.map(\.goalID))
        var seenGoalIDs = Set<UUID>()
        return (asset.allocations ?? []).compactMap { allocation in
            guard
                let goal = allocation.goal,
                goalIDs.contains(goal.id),
                seenGoalIDs.insert(goal.id).inserted
            else { return nil }
            return goal
        }
    }

    private var reviewGoalsByID: [UUID: Goal] {
        Dictionary(uniqueKeysWithValues: pendingReviewGoals.map { ($0.id, $0) })
    }

    private var presentationEntries: [AssetAllocationEditorEntry] {
        let activeEntries = activeGoals.compactMap { goal -> AssetAllocationEditorEntry? in
            let amount = allocations[goal.id] ?? 0
            guard AssetAllocationEditorPolicy.shouldPresentAllocation(amount: amount) else { return nil }
            let allocationID = (asset.allocations ?? [])
                .first(where: { $0.goal?.id == goal.id })?.id ?? goal.id
            return AssetAllocationEditorEntry(
                allocationID: allocationID,
                assetID: asset.id,
                goalID: goal.id,
                goalName: goal.name,
                status: .active,
                amount: amount,
                finishedState: nil
            )
        }
        return activeEntries + pendingReviewEntries + reservedAsSpentEntries
    }

    private var breakdown: AssetAllocationEditorBreakdown {
        AssetAllocationEditorPolicy.breakdown(
            balance: bestKnownBalance,
            entries: presentationEntries
        )
    }

    var totalAmount: Double {
        breakdown.activeAllocatedAmount
            + breakdown.pendingReviewAmount
            + breakdown.finishedReservedAmount
    }
    
    var remainingAmount: Double {
        breakdown.unallocatedAmount
    }
    
    var isOverAllocated: Bool {
        editorWarning != .none
    }

    private var editorWarning: AssetAllocationEditorWarning {
        AssetAllocationEditorPolicy.warning(
            balance: bestKnownBalance,
            entries: presentationEntries
        )
    }
    
    var allocationData: [(goal: Goal, amount: Double)] {
        orderedGoals.compactMap { goal in
            let amount = allocations[goal.id] ?? 0
            return amount > 0 ? (goal, amount) : nil
        }
    }
    
    private struct AllocationPieData {
        let allocations: [(goal: Goal, percentage: Double, chartPercentage: Double)]
        let pendingReview: Double
        let pendingReviewChart: Double
        let finishedReserved: Double
        let finishedReservedChart: Double
        let unallocated: Double
        let unallocatedChart: Double
    }

    private var pieData: AllocationPieData {
        let chartDenominator = max(bestKnownBalance, totalAmount)
        guard chartDenominator > 0 else {
            return AllocationPieData(
                allocations: [],
                pendingReview: 0,
                pendingReviewChart: 0,
                finishedReserved: 0,
                finishedReservedChart: 0,
                unallocated: 1,
                unallocatedChart: 1
            )
        }
        let displayDenominator = bestKnownBalance > AssetAllocationEditorPolicy.allocationEpsilon
            ? bestKnownBalance
            : chartDenominator
        let allocationsPercent = allocationData.map {
            (
                goal: $0.goal,
                percentage: max(0, $0.amount / displayDenominator),
                chartPercentage: max(0, $0.amount / chartDenominator)
            )
        }
        return AllocationPieData(
            allocations: allocationsPercent,
            pendingReview: breakdown.pendingReviewPercentage,
            pendingReviewChart: breakdown.pendingReviewChartPercentage,
            finishedReserved: breakdown.finishedReservedPercentage,
            finishedReservedChart: breakdown.finishedReservedChartPercentage,
            unallocated: breakdown.unallocatedPercentage,
            unallocatedChart: breakdown.unallocatedChartPercentage
        )
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if asset.isRevolutBacked {
                        bankStatus
                    }
                    if !asset.isRevolutBacked || asset.revolutFundingProjection != nil {
                        assetInfoCard
                        instructionsCard
                        goalsAllocationSection
                            .disabled(asset.isRevolutBacked && bankReceipt == nil)
                        quickActionsSection
                            .disabled(asset.isRevolutBacked && bankReceipt == nil)
                        if isOverAllocated {
                            overAllocationWarning
                        }
                        if !asset.isRevolutBacked { pendingReviewSection }
                        reservedAsSpentSection
                    }
                }
                .padding(DesignSystemLayout.contentInset)
            }
            .background(DesignSystemColors.canvas(colorScheme))
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Manage Allocations")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS) || os(iOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                DesignSystemSheetActions(allowsDefaultAction: false) {
                    cancelButton
                } primary: {
                    saveButton
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
                ToolbarItem(placement: .confirmationAction) {
                    saveButton
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 440)
        #endif
        .alert("Could not save allocations", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "Please try again.")
        }
        .sheet(isPresented: Binding(
            get: { legacyReviewCoordinator.isPresented },
            set: { if !$0 { legacyReviewCoordinator.later() } }
        )) {
            LegacyFinishedAllocationReviewSheet(
                coordinator: legacyReviewCoordinator,
                goalsByID: reviewGoalsByID,
                onApply: applyLegacyReview,
                onLater: legacyReviewCoordinator.later
            )
        }
        .onAppear {
            if !hasLoadedInitial {
                loadExistingAllocations()
                Task {
                    if asset.isRevolutBacked {
                        await reloadBankDraft()
                    } else {
                        await refreshOnChainBalanceIfNeeded()
                    }
                }
                hasLoadedInitial = true
            }
        }
    }
    
}

extension AssetSharingView {
    private func loadExistingAllocations() {
        // Load existing allocations for this asset
        allocations.removeAll()
        for allocation in (asset.allocations ?? []) {
            if let goal = allocation.goal {
                allocations[goal.id] = allocation.amountValue
            }
        }
    }

    private var bankStatus: some View {
        let balances = RevolutAssetBalances.shared
        let currency = asset.currency.uppercased()
        let source = balances.source(for: asset.id, currency: currency)
        let isReader = source?.isLocal == false
        let digits = RevolutCurrency.minorUnitDigits(for: currency) ?? 2
        let money = FloatingPointFormatStyle<Double>.Currency(code: currency).precision(.fractionLength(digits))
        return VStack(alignment: .leading, spacing: 8) {
            if isReloadingBank {
                ProgressView("Updating Revolut balance…")
            } else if let bankRefreshError {
                Text(bankRefreshError)
            } else if let balance = asset.confirmedBalanceAmount, let projection = asset.revolutFundingProjection {
                LabeledContent("Revolut balance", value: balance.formatted(money))
                if projection.shortfall > 0 {
                    LabeledContent("Funding shortfall", value: RevolutCurrency.amount(projection.shortfall, currency: currency)
                        .formatted(money))
                }
            } else if balances.allocationRevision(for: asset.id, currency: currency) != nil,
                      balances.assignments(for: asset.id, currency: currency) != nil {
                Text("The local allocations do not match the confirmed iCloud split.")
                Button("Restore Confirmed Allocations") {
                    Task {
                        do {
                            try await AllocationService(modelContext: modelContext).restoreRevolutAllocations(for: asset)
                            await reloadBankDraft()
                        } catch { saveError = error.localizedDescription }
                    }
                }
                .disabled(isSaving)
            } else if !isReader {
                Text("A fresh Revolut balance is required to allocate this asset.")
            }
            if let source, isReader {
                Text("Open CryptoSavingsTracker on \(source.label) to refresh the Revolut balance or change allocations.")
            }
            Button(isReader ? "Check iCloud" : "Refresh Revolut Balance and Allocations") {
                Task { await reloadBankDraft(isReader ? .iCloud : .bank) }
            }
            .disabled(isSaving || isReloadingBank)
        }
        .designSystemCard(.groupedFields)
    }

    private enum BankRefresh {
        case ifStale, bank, iCloud
    }

    private func reloadBankDraft(_ refresh: BankRefresh = .ifStale) async {
        guard !isReloadingBank, !isSaving else { return }
        isReloadingBank = true
        bankReceipt = nil
        bankRefreshError = nil
        defer { isReloadingBank = false }

        let balances = RevolutAssetBalances.shared
        await balances.reload(assetID: asset.id)
        if refresh != .iCloud, balances.source(for: asset.id, currency: asset.currency)?.isLocal != false,
           refresh == .bank || balances.allocationRevision(for: asset.id, currency: asset.currency) == nil {
            bankRefreshError = await balances.refreshLinkedBalance(assetID: asset.id)
        }
        loadExistingAllocations()
        guard bankRefreshError == nil else { return }
        bankReceipt = RevolutAllocationReceipt(asset)
        if prefillRemaining, !didPrefillRemaining, bankReceipt != nil,
           let goal = activeGoals.first(where: { $0.id == currentGoalId }) {
            didPrefillRemaining = true
            allocateRemaining(to: goal)
        }
    }

    private var assetInfoCard: some View {
        VStack(spacing: 12) {
            Text(asset.currency)
                .font(.largeTitle)
                .fontWeight(.bold)

            if let address = asset.address {
                Text(address)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .monospaced()
            }

            SimplePieChart(
                allocations: pieData.allocations,
                pendingReviewPercentage: pieData.pendingReview,
                pendingReviewChartPercentage: pieData.pendingReviewChart,
                finishedReservedPercentage: pieData.finishedReserved,
                finishedReservedChartPercentage: pieData.finishedReservedChart,
                unallocatedPercentage: pieData.unallocated,
                unallocatedChartPercentage: pieData.unallocatedChart
            )
        }
        .frame(maxWidth: .infinity)
        .designSystemCard(.featured)
    }

    private var instructionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("How to allocate this asset:", systemImage: "info.circle.fill")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.info(colorScheme))

            Text(
                "Assign fixed amounts in \(asset.currency) to each active goal. "
                    + "The total cannot exceed the available balance."
            )
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
        .designSystemCard(.groupedFields)
    }

    private var goalsAllocationSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Allocate to Goals")
                .font(.headline)

            if orderedGoals.isEmpty {
                Text("No goals available. Create a goal first to allocate this asset.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .italic()
                    .designSystemCard()
            } else {
                ForEach(orderedGoals) { goal in
                    GoalAllocationCard(
                        goal: goal,
                        allocation: allocationBinding(for: goal),
                        assetCurrency: asset.currency,
                        assetBalance: bestKnownBalance,
                        remainingAmount: remainingAmount,
                        onAllocateRemaining: { allocateRemaining(to: goal) },
                        amountFractionDigits: asset.isRevolutBacked
                            ? RevolutCurrency.minorUnitDigits(for: asset.currency.uppercased()) : nil
                    )
                }
            }
        }
    }

    private var quickActionsSection: some View {
        VStack(spacing: 12) {
            Button(role: .destructive, action: clearAll) {
                Label("Clear Active Allocations", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(DesignSystemColors.error(colorScheme))
        }
    }

    private var overAllocationWarning: some View {
        Label(overAllocationWarningText, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(DesignSystemColors.error(colorScheme))
            .designSystemCard(.groupedFields)
        }

    private var overAllocationWarningText: String {
        switch editorWarning {
        case .reviewFinishedAllocations:
            return "Finished allocations need review before the available balance can be calculated correctly."
        case .reduceActiveAllocations:
            return "Allocated amount exceeds balance. Please reduce allocations."
        case .reservedAllocationDataConflict:
            return "Reserved finished allocations exceed the recorded balance. Active allocations cannot "
                + "resolve this data conflict; restore the completion data before saving."
        case .none:
            return ""
        }
    }

    @ViewBuilder
    private var pendingReviewSection: some View {
        if pendingReviewEntries.isEmpty == false {
            VStack(alignment: .leading, spacing: 12) {
                Label("Pending review", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.error(colorScheme))

                Text(
                    "\(formattedAllocationAmount(breakdown.pendingReviewAmount)) "
                        + "\(asset.currency) affected"
                )
                    .designSystemAmount(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                Text(
                    "These legacy finished allocations remain unavailable until every allocation "
                        + "of each affected goal has been reviewed."
                )
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: reviewFinishedAllocations) {
                    Label("Review finished allocations", systemImage: "checklist")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(DesignSystemPrimaryButtonStyle())
                .accessibilityIdentifier("reviewFinishedAllocations")

                VStack(spacing: 8) {
                    ForEach(pendingReviewEntries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(entry.goalName, systemImage: "clock.badge.exclamationmark")
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(formattedAllocationAmount(entry.amount)) \(asset.currency)")
                                .designSystemAmount(.subheadline.weight(.semibold))
                            Text("Finished · Decision required")
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                        .designSystemCard()
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(
                            "pendingReviewAllocation-\(entry.goalID.uuidString)-"
                                + entry.allocationID.uuidString
                        )
                    }
                }
            }
            .designSystemCard(.groupedFields)
                .accessibilityIdentifier("pendingReviewAllocationsSection")
        }
    }

    @ViewBuilder
    private var reservedAsSpentSection: some View {
        if reservedAsSpentEntries.isEmpty == false {
            VStack(alignment: .leading, spacing: 12) {
                Label("Reserved as spent", systemImage: "lock.fill")
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.warning(colorScheme))

                Text(
                    "\(formattedAllocationAmount(breakdown.finishedReservedAmount)) "
                        + "\(asset.currency) reserved"
                )
                    .designSystemAmount(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                Text(
                    "These finished allocations were confirmed as spent. They are read-only and "
                        + "remain unavailable for new allocations."
                )
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 8) {
                    ForEach(reservedAsSpentEntries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(entry.goalName, systemImage: "checkmark.circle.fill")
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(formattedAllocationAmount(entry.amount)) \(asset.currency)")
                                .designSystemAmount(.subheadline.weight(.semibold))
                            Text("Finished · Read-only")
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                        .designSystemCard()
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(
                            "reservedAsSpentAllocation-\(entry.goalID.uuidString)-"
                                + entry.allocationID.uuidString
                        )
                    }
                }
            }
            .designSystemCard(.groupedFields)
                .accessibilityIdentifier("reservedAsSpentAllocationsSection")
        }
    }

    private var orderedGoals: [Goal] {
        guard let currentGoalId else { return activeGoals }
        if let currentGoal = activeGoals.first(where: { $0.id == currentGoalId }) {
            let remaining = activeGoals.filter { $0.id != currentGoalId }
            return [currentGoal] + remaining
        }
        return activeGoals
    }
    
    private func clearAll() {
        allocations = AssetAllocationEditorPolicy.clearingActiveAllocations(
            in: allocations,
            activeGoalIDs: activeGoals.map(\.id)
        )
    }

    private func reviewFinishedAllocations() {
        let service = GoalCompletionSettlementService(modelContext: modelContext)
        do {
            try legacyReviewCoordinator.load(goals: pendingReviewGoals) {
                try service.prepareLegacyReview(for: $0)
            }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func applyLegacyReview() {
        let service = GoalCompletionSettlementService(modelContext: modelContext)
        Task { @MainActor in
            do {
                try await legacyReviewCoordinator.apply {
                    try await service.applyBatch($0)
                }
            } catch {
                // The coordinator keeps the sheet open and exposes the retryable message.
            }
        }
    }

    private func allocationBinding(for goal: Goal) -> Binding<Double> {
        Binding(
            get: { allocations[goal.id] ?? 0 },
            set: { allocations[goal.id] = $0 }
        )
    }

    private func allocateRemaining(to goal: Goal) {
        if asset.isRevolutBacked {
            guard let bankReceipt, bankReceipt == RevolutAllocationReceipt(asset),
                  let balance = RevolutAssetBalances.shared.minorUnits(for: asset.id, currency: asset.currency) else {
                saveError = AllocationError.bankSourceChanged.localizedDescription
                return
            }
            var free = max(balance, 0)
            for entry in presentationEntries {
                guard let amount = RevolutCurrency.exactUnits(entry.amount, currency: asset.currency.uppercased()), amount >= 0, amount <= free else { return }
                free -= amount
            }
            guard free > 0, let current = RevolutCurrency.exactUnits(allocations[goal.id] ?? 0, currency: asset.currency.uppercased()) else { return }
            allocations[goal.id] = RevolutCurrency.amount(current + free, currency: asset.currency.uppercased())
            return
        }
        let remaining = remainingAmount
        guard AssetAllocationEditorPolicy.shouldPresentAllocation(amount: remaining) else { return }
        allocations[goal.id] = (allocations[goal.id] ?? 0) + remaining
    }

    private func formattedAllocationAmount(_ amount: Double) -> String {
        amount.formatted(.number.precision(.fractionLength(0...8)))
    }
    
    private var cancelButton: some View {
        Button("Cancel") { dismiss() }
    }

    private var saveButton: some View {
        Button("Save") {
            Task { await saveAllocations() }
        }
        .disabled(isOverAllocated || isSaving || (asset.isRevolutBacked && bankReceipt == nil))
        .accessibilityIdentifier("saveAllocationsButton")
        .fontWeight(.semibold)
    }

    private func saveAllocations() async {
        guard !isSaving else { return }
        guard invalidFinishedEntries.isEmpty else {
            saveError = "A finished allocation no longer matches its completion record. "
                + "Nothing was changed. Restore the data before saving."
            return
        }
        isSaving = true
        defer { isSaving = false }

        // Ensure the backing cache is updated so validation reflects the displayed balance.
        cacheFetchedBalanceIfNeeded()

        do {
            if asset.isRevolutBacked {
                await RevolutAssetBalances.shared.reload(assetID: asset.id)
                guard let bankReceipt, bankReceipt == RevolutAllocationReceipt(asset) else {
                    throw AllocationError.bankSourceChanged
                }
            }
            let service = AllocationService(modelContext: modelContext)
            let amounts = AssetAllocationEditorPolicy.amountsForSave(
                activeGoalIDs: activeGoals.map(\.id),
                draft: allocations,
                existingEntries: existingAllocationEntries
            )
            var goalsByID: [UUID: Goal] = [:]
            for goal in allGoals {
                goalsByID[goal.id] = goal
            }
            for allocation in (asset.allocations ?? []) {
                if let goal = allocation.goal {
                    goalsByID[goal.id] = goal
                }
            }
            let newAllocations: [(goal: Goal, amount: Double)] = amounts.compactMap { goalID, amount in
                guard let goal = goalsByID[goalID] else { return nil }
                return (goal, amount)
            }
            if let bankReceipt {
                try await service.updateRevolutAllocations(for: asset, newAllocations: newAllocations, receipt: bankReceipt)
            } else {
                try service.updateAllocations(for: asset, newAllocations: newAllocations)
            }
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func cacheFetchedBalanceIfNeeded() {
        guard hasOnChainAddress else { return }
        guard let fetchedOnChainBalance else { return }
        guard let chainId = asset.chainId, let address = asset.address else { return }
        let key = BalanceCacheManager.balanceCacheKey(chainId: chainId, address: address, symbol: asset.currency)
        BalanceCacheManager.shared.cacheBalance(fetchedOnChainBalance, for: key)
    }

    @MainActor
    private func refreshOnChainBalanceIfNeeded() async {
        guard hasOnChainAddress else { return }
        guard let chainId = asset.chainId, let address = asset.address else { return }
        guard !isLoadingBalance else { return }

        isLoadingBalance = true
        defer { isLoadingBalance = false }

        do {
            let balance = try await DIContainer.shared.balanceService.fetchBalance(
                chainId: chainId,
                address: address,
                symbol: asset.currency,
                forceRefresh: false
            )
            fetchedOnChainBalance = balance
            cacheFetchedBalanceIfNeeded()
        } catch {
            // Keep best-effort behavior: allocations UI should still work off cached values.
        }
    }
}
