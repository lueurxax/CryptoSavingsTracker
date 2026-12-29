//
//  MonthlyPlanningContainer.swift
//  CryptoSavingsTracker
//
//  Created for v2.1 - Monthly Planning Execution & Tracking
//  Container that switches between planning and execution views
//

import SwiftUI
import SwiftData
import Combine

/// Container view that shows either planning or execution view based on state
struct MonthlyPlanningContainer: View {
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        #if DEBUG
        MonthlyPlanningContainerContent(modelContext: modelContext, now: UITestFlags.monthlyDraftReferenceDate)
        #else
        MonthlyPlanningContainerContent(modelContext: modelContext)
        #endif
    }
}

/// Shared coordinator for execution state between Container and ExecutionView
@MainActor
class ExecutionStateCoordinator: ObservableObject {
    @Published var isExecuting: Bool = false

    /// Callback to reload state after completion (set by Container)
    var onCompletionReload: (() async -> Void)?

    /// Request the Container to reload execution state
    @Published var reloadRequested: Bool = false
}

/// Implementation detail that binds the container to a single `ModelContext`.
private struct MonthlyPlanningContainerContent: View {
    let modelContext: ModelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var executionRecord: MonthlyExecutionRecord?
    @State private var isLoading = true
    @State private var isStarting = false
    @State private var showStartTrackingConfirmation = false
    @State private var startConfirmationMonth: String?
    @State private var showReturnToPlanningConfirmation = false
    @State private var showFinishMonthConfirmation = false
    @State private var showActionErrorAlert = false
    @State private var actionErrorMessage = ""
    @State private var showingCashPlan = false
    @State private var showingPlanHistory = false
    @State private var draftConflictReview: ProtectedDraftConflictResolution.Review?
    @State private var legacyDraft: LegacyMonthlyDraft?
    @State private var draftReviewMessage = ""
    @State private var draftBudget = ""
    @State private var reviewingMonth: String?
    @State private var deferredReviewMonth: String?
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]
    @State private var showingAddGoal = false
    @State private var hasInitiallyLoaded = false
    @State private var isExecuting = false  // Local @State synced from coordinator
    @State private var cycleState: UiCycleState = .planning(
        month: MonthlyExecutionRecord.monthLabel(from: Date()),
        source: .currentMonth
    )
    @State private var dockPhase: DockPhase = .expanded
    @StateObject private var executionCoordinator = ExecutionStateCoordinator()
    @StateObject private var planningViewModel: MonthlyPlanningViewModel

    private let now: () -> Date

    init(modelContext: ModelContext, now: @escaping () -> Date = Date.init) {
        self.modelContext = modelContext
        self.now = now
        _planningViewModel = StateObject(wrappedValue: MonthlyPlanningViewModel(
            modelContext: modelContext, now: now, configureObservers: true
        ))
    }

    private var planningContent: some View {
        VStack(spacing: 0) {
            if isLoading {
                ProgressView("Loading...")
            } else if let review = pendingMonthReview {
                monthReview(current: review.current, upcoming: review.upcoming)
            } else {
                stateIndicatorBanner(cycleState: cycleState)
                if isExecuting && executionCoordinator.isExecuting {
                    MonthlyExecutionView(modelContext: modelContext, coordinator: executionCoordinator)
                } else if case .conflict(_, .protectedDraftConflict) = cycleState {
                    Spacer()
                } else {
                    planningViewWithStartButton
                }
            }
        }
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .navigationTitle("Monthly Planning")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DesignSystemColors.canvas(colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(colorScheme == .dark ? .dark : .light, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if isExecuting && horizontalSizeClass == .compact {
                    Menu {
                        addGoalButton
                    } label: {
                        Label("Planning Actions", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("planningExecutionMenu")
                    .platformTouchTarget()
                } else {
                    addGoalButton.labelStyle(.iconOnly)
                }
            }
        }
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingCashPlan = true
                } label: {
                    Label("Cash plan", systemImage: "banknote")
                }
                .accessibilityIdentifier("monthlyCashPlan")
                .platformTouchTarget()

                Button {
                    showingPlanHistory = true
                } label: {
                    Label("Plan History", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("openPlanHistory")
                .platformTouchTarget()
            }
        }
        .sheet(isPresented: $showingCashPlan) {
            CashSpendingSheet()
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingPlanHistory) {
            PlanHistoryView()
        }
        .sheet(item: $draftConflictReview) { review in
            ProtectedDraftConflictReviewSheet(review: review) { budgetID, paymentDay, edits in
                try ProtectedDraftConflictResolution.resolve(
                    review, budgetID: budgetID, confirmingPaymentDay: paymentDay, edits: edits, in: modelContext
                )
                switchMonth(to: review.month)
            }
        }
    }

    var body: some View {
        planningContent
        .onChange(of: Set(cashFlowRevisions.map(\.revisionID))) { _, _ in
            guard pendingMonthReview == nil else { return }
            Task { await planningViewModel.loadMonthlyRequirements() }
        }
        .onChange(of: planningViewModel.planningMonthLabel) { _, newMonth in
            guard case .planning(let currentMonth, _) = cycleState, currentMonth != newMonth else { return }
            Task { await loadExecutionRecord() }
        }
        .onChange(of: planningViewModel.error is ProtectedPlanningContext.DraftError) { _, hasConflict in
            guard hasConflict, case .planning = cycleState else { return }
            Task { await loadExecutionRecord() }
        }
        .onChange(of: executionCoordinator.isExecuting) { _, newValue in
            // Sync local @State from coordinator changes
            isExecuting = newValue
        }
        .onChange(of: executionCoordinator.reloadRequested) { _, newValue in
            // When MonthlyExecutionView requests reload after completion
            // Immediately set states to switch view, then reload in background
            if newValue {
                executionCoordinator.reloadRequested = false
                // Set states immediately (synchronously) to trigger view switch
                isExecuting = false
                executionCoordinator.isExecuting = false
                // Then reload from database to get updated record/labels
                Task {
                    await loadExecutionRecord()
                    await planningViewModel.loadMonthlyRequirements()
                }
            }
        }
        .task {
            // Set up the completion callback for the coordinator
            executionCoordinator.onCompletionReload = { [self] in
                await loadExecutionRecord()
                await planningViewModel.loadMonthlyRequirements()
            }

            // Ensure UI test seed (if requested) completes before loading execution/planning state
            #if DEBUG
            await CryptoSavingsTrackerApp.runUITestSeedIfNeeded(context: modelContext)
            #endif
            await loadExecutionRecord()
            // Leave the upcoming draft alone until the user actually opens it.
            if pendingMonthReview == nil { await planningViewModel.loadMonthlyRequirements() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .monthlyExecutionAutoStarted).merge(
            with: NotificationCenter.default.publisher(for: .protectedDraftRecovered, object: modelContext.container)
        )) { _ in
            Task {
                await loadExecutionRecord()
                await planningViewModel.loadMonthlyRequirements()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .monthlyExecutionCompleted)) { notification in
            // When execution is completed, immediately set states to trigger view switch
            isExecuting = false
            executionCoordinator.isExecuting = false

            // Update record from notification object for banner update
            if let record = notification.object as? MonthlyExecutionRecord {
                executionRecord = record
            }

            // Also reload from database to ensure consistent state
            Task {
                await loadExecutionRecord()
                await planningViewModel.loadMonthlyRequirements()
            }
        }
        .alert("Back to Planning \(formattedActionMonth())?", isPresented: $showReturnToPlanningConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Back to Planning \(formattedActionMonth())") {
                Task {
                    await returnToPlanning()
                }
            }
        } message: {
            Text("This will return \(formattedActionMonth()) to planning mode and stop execution tracking.")
        }
        .alert("Finish \(formattedActionMonth())?", isPresented: $showFinishMonthConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Finish \(formattedActionMonth())") {
                Task {
                    await finishMonth()
                }
            }
        } message: {
            Text("This will close \(formattedActionMonth()) and open planning for the next month.")
        }
        .alert("Review \(formatMonthLabel(reviewingMonth ?? ""))", isPresented: Binding(
            get: { reviewingMonth != nil }, set: { if !$0 { reviewingMonth = nil } }
        ), presenting: reviewingMonth) { month in
            Button("Cancel", role: .cancel) {}
            if let legacyDraft {
                let currency = legacyDraft.proposed.currency
                TextField("Monthly budget (\(currency))", text: $draftBudget)
                    .designSystemDecimalKeyboard()
                Button("Recalculate \(formatMonthLabel(month))") {
                    let input = draftBudget
                    Task { await recalculate(legacyDraft, input: input) }
                }
            } else {
                Button("Refresh") { switchMonth(to: month) }
            }
        } message: { _ in
            Text(draftReviewMessage)
        }
        .alert("Action unavailable", isPresented: $showActionErrorAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            actionUnavailableAlertMessage
        }
        .navigationDestination(isPresented: $showingAddGoal) {
            AddGoalView()
        }
    }

    #if os(iOS)
    private var addGoalButton: some View {
        Button {
            showingAddGoal = true
        } label: {
            Label("Add goal", systemImage: "plus")
        }
        .accessibilityIdentifier("addGoalButton")
        .platformTouchTarget()
    }
    #endif

    private var actionUnavailableAlertMessage: some View {
        Text(actionErrorMessage)
    }

    private var planningViewWithStartButton: some View {
        PlanningView(viewModel: planningViewModel, onAddGoal: {
            showingAddGoal = true
        })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(DockPhasePreferenceKey.self) { newPhase in
                dockPhase = newPhase
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if allowsStartTracking {
                    CommitDock(
                        phase: dockPhase,
                        showConfirmation: Binding(
                            get: { showStartTrackingConfirmation },
                            set: { isPresented in
                                if isPresented { startConfirmationMonth = planningMonthLabelForStartTracking() }
                                showStartTrackingConfirmation = isPresented
                            }
                        ),
                        planningMonthLabel: planningMonthLabelForStartTracking()
                    )
                }
            }
        .alert("Start Tracking \(formattedStartConfirmationMonth)?", isPresented: $showStartTrackingConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Start Tracking \(formattedStartConfirmationMonth)") {
                let month = startConfirmationMonth ?? planningMonthLabelForStartTracking()
                Task {
                    await startTracking(confirmedMonth: month)
                }
            }
        } message: {
            if case .planning(let month, _) = cycleState,
               month > PlanningMonthContract.storageLabel(for: Date()),
               let current = planningViewModel.alternativePlanningMonth(for: cycleState) {
                Text("""
                You can’t track \(formatMonthLabel(current)) while \(formattedStartConfirmationMonth) is active. \
                You can undo within \(MonthlyPlanningSettings.shared.undoWindowString).
                """)
            } else {
                Text("This starts tracking for \(formattedStartConfirmationMonth). You can undo within \(MonthlyPlanningSettings.shared.undoWindowString).")
            }
        }
        .disabled(isStarting)
    }
}

// MARK: - State Indicator Banner
extension MonthlyPlanningContainerContent {

    private var allowsStartTracking: Bool {
        if case .planning = cycleState {
            return true
        }
        return false
    }

    @ViewBuilder
    private func stateIndicatorBanner(cycleState: UiCycleState) -> some View {
        let alternative = planningViewModel.alternativePlanningMonth(for: cycleState)
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: iconName(for: cycleState))
                    .font(.title3)
                    .foregroundColor(iconColor(for: cycleState))

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText(for: cycleState))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .accessibilityIdentifier("executionStatusLabel")

                    Text(subtitleText(for: cycleState))
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("planningMonthLabel")
                }
                .padding(alternative == nil ? [] : .vertical)
                .layoutPriority(alternative == nil ? 0 : 1)

                Spacer(minLength: 0)

                if let alternative {
                    Button {
                        if case .planning(_, .nextPaymentMonth) = cycleState {
                            reviewCurrentMonth(alternative)
                        } else {
                            switchMonth(to: alternative)
                        }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label(formatMonthLabel(alternative), systemImage: "calendar")
                            Text(formatMonthLabel(alternative))
                            Image(systemName: "calendar")
                        }
                        .font(.subheadline)
                    }
                    .designSystemSecondaryButton()
                    .accessibilityLabel("Plan for \(formatMonthLabel(alternative))")
                    .accessibilityIdentifier("planningSwitchMonth")
                    .disabled(planningViewModel.isLoading || isStarting)
                }

                if case .conflict(_, .protectedDraftConflict) = cycleState {
                    Button {
                        Task {
                            await loadExecutionRecord()
                            await planningViewModel.loadMonthlyRequirements()
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .designSystemSecondaryButton()
                }
            }

            if case .executing(let month, _, let canUndoStart) = cycleState {
                ExecutionStateActions(
                    monthTitle: formatMonthLabel(month),
                    canUndoStart: canUndoStart,
                    onFinish: requestFinishMonth,
                    onReturnToPlanning: { showReturnToPlanningConfirmation = true }
                )
            } else if case .closed(let month, let canUndoCompletion) = cycleState, canUndoCompletion {
                Button {
                    Task {
                        await undoCompletion()
                    }
                } label: {
                    Label("Undo Finish \(formatMonthLabel(month))", systemImage: "arrow.uturn.backward.circle")
                        .frame(maxWidth: .infinity)
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("undoFinishButton")
            } else if case .conflict(let month?, .protectedDraftConflict) = cycleState,
                      ProtectedMonthlyMinimumAvailability.canEnable(in: modelContext) {
                Button {
                    do {
                        draftConflictReview = try ProtectedDraftConflictResolution.review(for: month, in: modelContext)
                    } catch {
                        showActionError(error.localizedDescription)
                    }
                } label: {
                    Label("Review Drafts", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("reviewProtectedDraftConflict")
            }
        }
        .padding(alternative == nil ? .all : .horizontal)
        .background(backgroundColor(for: cycleState))
    }

    // A safe fallback month for the data layer is not a request to start it.
    private var pendingMonthReview: (current: String, upcoming: String)? {
        guard case .planning(let upcoming, .nextPaymentMonth) = cycleState,
              let current = planningViewModel.alternativePlanningMonth(for: cycleState),
              deferredReviewMonth != current else { return nil }
        return (current, upcoming)
    }

    private func monthReview(current: String, upcoming: String) -> some View {
        VStack(spacing: 16) {
            Label(formatMonthLabel(current), systemImage: "calendar")
                .font(.title2.bold())
                .accessibilityIdentifier("planningMonthLabel")
            Text("The regular payment day has passed. Review this draft to make a contribution this month.")
                .multilineTextAlignment(.center)
            Button("Review \(formatMonthLabel(current))") { reviewCurrentMonth(current) }
                .buttonStyle(DesignSystemPrimaryButtonStyle())
                .accessibilityIdentifier("reviewCurrentMonth")
            Button("Plan for \(formatMonthLabel(upcoming))") {
                deferredReviewMonth = current
                switchMonth(to: upcoming)
            }
            .designSystemSecondaryButton()
            .accessibilityIdentifier("planningSwitchMonth")
        }
        .disabled(isStarting)
        .designSystemCard()
        .frame(maxWidth: 500)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func switchMonth(to month: String) {
        planningViewModel.selectPlanningMonth(month)
        Task {
            await loadExecutionRecord()
            if pendingMonthReview == nil { await planningViewModel.loadMonthlyRequirements() }
        }
    }

    private func reviewCurrentMonth(_ month: String) {
        let date = now()
        if let review = try? ProtectedDraftConflictResolution.review(for: month, in: modelContext, at: date) {
            draftConflictReview = review
            return
        }
        legacyDraft = nil
        do {
            let draft = try LegacyMonthlyDraft.review(
                for: month, in: modelContext, settings: planningViewModel.planningSettings, at: date
            )
            let proposal = draft.proposed
            let units = MoneyQuantizer.minorUnits(for: proposal.currency)
            draftBudget = proposal.budget?.formatted(
                .number.grouping(.never).precision(.fractionLength(0...units))
            ) ?? ""
            let hint = proposal.budget == nil ? " Leave blank for no limit." : ""
            draftReviewMessage = """
            Recalculate this month’s amounts to include the minimums for \(draft.minimumGoalNames.joined(separator: ", ")).

            Check the monthly budget in \(proposal.currency).\(hint)
            Pay today, then on day \(proposal.paymentDay) of each month.

            Recalculating replaces this draft’s planned amounts, including manual amounts and zeros. \
            Recorded contributions, Flex settings, skipped goals and other months stay unchanged. \
            Tracking won’t start automatically.
            """
            legacyDraft = draft
        } catch ProtectedDraftConflictResolution.RecoveryError.unavailable {
            draftReviewMessage = """
            This draft is incomplete or conflicts with your current settings. Refresh after syncing to check again. \
            Your saved plan is unchanged.
            """
        } catch {
            draftReviewMessage = error.localizedDescription
        }
        reviewingMonth = month
    }

    private func recalculate(_ draft: LegacyMonthlyDraft, input: String) async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let parsed = MoneyInputParser.parse(rawText: input, currency: draft.proposed.currency)
            if let failure = parsed.failure, !input.isEmpty || draft.proposed.budget != nil {
                showActionError(failure.message)
                return
            }
            let revision = try await draft.recalculate(
                in: modelContext, settings: planningViewModel.planningSettings, now: now, budget: parsed.amount
            )
            planningViewModel.selectPlanningMonth(draft.proposed.month)
            await loadExecutionRecord()
            await planningViewModel.loadMonthlyRequirements()
            planningViewModel.markReviewedBudgetApplied(revision)
        } catch {
            showActionError(error.localizedDescription)
        }
    }

    private func requestFinishMonth() {
        #if DEBUG
        if UITestFlags.isEnabled {
            Task { await finishMonth() }
            return
        }
        #endif
        showFinishMonthConfirmation = true
    }

    private func formatMonthLabel(_ label: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM"
        if let date = formatter.date(from: label) {
            formatter.dateFormat = "MMMM yyyy"
            return formatter.string(from: date)
        }
        return label
    }

    private func titleText(for state: UiCycleState) -> String {
        switch state {
        case .planning:
            return "Planning Mode"
        case .executing:
            return "Tracking Mode"
        case .closed:
            return "Month Complete"
        case .conflict:
            return "State Conflict"
        }
    }

    private func subtitleText(for state: UiCycleState) -> String {
        switch state {
        case .planning(let month, _):
            return "Planning for \(formatMonthLabel(month))"
        case .executing(let month, _, _):
            return "Recording contributions for \(formatMonthLabel(month))"
        case .closed(let month, let canUndo):
            if canUndo {
                return "Undo available for \(formatMonthLabel(month))"
            }
            return "\(formatMonthLabel(month)) is completed"
        case .conflict(let month?, .protectedDraftConflict):
            return "Conflicting drafts for \(formatMonthLabel(month)) were preserved."
        case .conflict(let month, _):
            if let month {
                return "Monthly state conflict for \(formatMonthLabel(month)). Refresh required."
            }
            return "Monthly state conflict. Refresh required."
        }
    }

    private func iconName(for state: UiCycleState) -> String {
        switch state {
        case .planning:
            return "doc.text"
        case .executing:
            return "chart.line.uptrend.xyaxis"
        case .closed:
            return "checkmark.circle.fill"
        case .conflict:
            return "exclamationmark.triangle.fill"
        }
    }

    private func iconColor(for state: UiCycleState) -> Color {
        switch state {
        case .planning:
            return DesignSystemColors.secondaryText(colorScheme)
        case .executing:
            return DesignSystemColors.info(colorScheme)
        case .closed:
            return DesignSystemColors.success(colorScheme)
        case .conflict:
            return DesignSystemColors.warning(colorScheme)
        }
    }

    private func backgroundColor(for state: UiCycleState) -> Color {
        switch state {
        case .planning:
            return DesignSystemColors.card(colorScheme)
        case .executing, .closed, .conflict:
            return iconColor(for: state).opacity(colorScheme == .dark ? 0.18 : 0.10)
        }
    }
}

// MARK: - Monthly cycle actions
extension MonthlyPlanningContainerContent {
    private func loadExecutionRecord() async {
        isLoading = true
        dockPhase = .expanded
        // Only reset on initial load in UI tests, not on reloads after state changes
        #if DEBUG
        if UITestFlags.isEnabled && !hasInitiallyLoaded {
            executionRecord = nil
            isExecuting = false
            executionCoordinator.isExecuting = false
            hasInitiallyLoaded = true
        }
        #endif

        do {
            let executionService = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            let allRecords = try executionService.getAllRecords()
            let currentStorageMonth = MonthlyExecutionRecord.monthLabel(from: Date())
            let goals = try modelContext.fetch(GoalListQuery.activeDescriptor())
            cycleState = try planningViewModel.resolveCycleState(records: allRecords, goals: goals)

            switch cycleState {
            case .planning(let month, _):
                planningViewModel.planningMonthLabel = month
                executionRecord = allRecords
                    .filter { $0.monthLabel == month }
                    .sorted(by: { ($0.createdAt) > ($1.createdAt) })
                    .first
                isExecuting = false
                executionCoordinator.isExecuting = false
            case .executing(let month, _, _):
                executionRecord = allRecords.first(where: { $0.monthLabel == month && $0.status == .executing })
                planningViewModel.planningMonthLabel = month
                isExecuting = true
                executionCoordinator.isExecuting = true
            case .closed(let month, _):
                executionRecord = allRecords
                    .filter { $0.monthLabel == month && $0.status == .closed }
                    .sorted(by: { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) })
                    .first
                planningViewModel.planningMonthLabel = currentStorageMonth
                isExecuting = false
                executionCoordinator.isExecuting = false
            case .conflict(let month, let reason):
                executionRecord = nil
                planningViewModel.planningMonthLabel = reason == .protectedDraftConflict
                    ? month ?? currentStorageMonth : currentStorageMonth
                isExecuting = false
                executionCoordinator.isExecuting = false
            }
        } catch {
            AppLog.error(
                "Failed to load execution record: \(error.localizedDescription)",
                category: .monthlyPlanning
            )
            isExecuting = false
            executionCoordinator.isExecuting = false
        }
        isLoading = false
    }

    private func startTracking(confirmedMonth: String) async {
        guard !isStarting, canPerform(.startTracking) else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            AppLog.info("startTracking: Step 1 - Fetching active goals", category: .executionTracking)
            // 1. Fetch active goals
            let goals = try modelContext.fetch(GoalListQuery.activeDescriptor())
            AppLog.info("startTracking: Found \(goals.count) active goals", category: .executionTracking)

            let executionService = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            let upcoming = try planningViewModel.resolveCycleState(records: executionService.getAllRecords(), goals: goals)
            guard case .planning(let monthLabel, _) = upcoming, monthLabel == confirmedMonth else {
                await loadExecutionRecord()
                await planningViewModel.loadMonthlyRequirements()
                showActionError("The planning month changed. Review the current draft before starting tracking.")
                return
            }
            let planService = DIContainer.shared.makeMonthlyPlanService(modelContext: modelContext)
            planningViewModel.planningMonthLabel = monthLabel

            AppLog.info("startTracking: Step 3 - Getting/creating plans for \(monthLabel)", category: .executionTracking)
            let needsProtectedValidation = goals.contains(where: \.protectsMonthlyMinimum)
            let plans: [MonthlyPlan]
            if needsProtectedValidation {
                let activeGoalIDs = Set(goals.map(\.id))
                plans = try planService.fetchPlans(for: monthLabel, state: nil)
                    .filter { activeGoalIDs.contains($0.goalId) }
            } else {
                plans = try await planService.getOrCreatePlans(for: monthLabel, goals: goals)
            }

            if plans.isEmpty {
                showActionError(MonthlyCycleCopyCatalog.startBlockedMissingPlan())
                return
            }

            // Note: We do NOT call applyBulkFlexAdjustment here.
            // The plans already have their correct customAmount values from:
            // - Budget Calculator allocations
            // - User's flex slider adjustments (applied when slider changes)
            // Calling it again would overwrite user's budget with calculated requiredMonthly values.

            AppLog.info("startTracking: Step 5 - Validating plans", category: .executionTracking)
            // 5. Validate plans before transition
            if !needsProtectedValidation,
               !plans.contains(where: { $0.protectedPlanningContextData != nil }) {
                try planService.validatePlansForExecution(plans)
            }

            AppLog.info("startTracking: Step 6 - Starting atomic execution", category: .executionTracking)
            // Transition plans and create the execution record in one save.
            let record = try await executionService.startValidatedTracking(
                for: monthLabel,
                from: plans,
                goals: goals
            )

            executionRecord = record
            cycleState = .executing(
                month: monthLabel,
                canFinish: true,
                canUndoStart: true
            )
            isExecuting = true
            executionCoordinator.isExecuting = true
            AppLog.info("startTracking: Successfully started tracking for \(monthLabel)", category: .executionTracking)

        } catch {
            AppLog.error(
                "Failed to start tracking: \(error.localizedDescription)",
                category: .executionTracking
            )
            showActionError(error.localizedDescription)
        }
    }

    /// Return from execution mode to planning by undoing tracking and resetting plan state.
    private func returnToPlanning() async {
        guard canPerform(.undoStart) else { return }
        guard let record = executionRecord else {
            showActionError(MonthlyCycleCopyCatalog.recordConflict())
            return
        }
        guard record.status == .executing else {
            showActionError(MonthlyCycleCopyCatalog.undoStartExpired(month: formatMonthLabel(record.monthLabel)))
            return
        }
        isLoading = true

        do {
            // Undo record and plan transitions in one persistence operation.
            let executionService = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            try executionService.undoStartTracking(record)
            cycleState = .planning(
                month: record.monthLabel,
                source: .currentMonth
            )

            // Refresh state and planning data
            executionRecord = record
            await loadExecutionRecord()
            await planningViewModel.loadMonthlyRequirements()
        } catch {
            AppLog.error(
                "Failed to return to planning: \(error.localizedDescription)",
                category: .executionTracking
            )
            if let executionError = error as? ExecutionTrackingService.ExecutionError,
               case .undoPeriodExpired = executionError {
                showActionError(MonthlyCycleCopyCatalog.undoStartExpired(month: formatMonthLabel(record.monthLabel)))
            } else {
                showActionError(error.localizedDescription)
            }
        }

        isLoading = false
    }

    /// Complete the current month and transition to planning for next month.
    private func finishMonth() async {
        guard canPerform(.finishMonth) else { return }
        guard let record = executionRecord else {
            showActionError(MonthlyCycleCopyCatalog.recordConflict())
            return
        }
        guard record.status == .executing else {
            showActionError(MonthlyCycleCopyCatalog.finishBlockedNoExecuting())
            return
        }

        // Set states FIRST to immediately switch view (before async work)
        isExecuting = false
        executionCoordinator.isExecuting = false

        do {
            let executionService = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            try await executionService.markComplete(record)
            let nextMonth = nextMonthLabel(after: record.monthLabel) ?? MonthlyExecutionRecord.monthLabel(from: Date())
            cycleState = .planning(
                month: nextMonth,
                source: .nextMonthAfterClosed
            )

            // Update record and reload state
            executionRecord = record
            await loadExecutionRecord()
            await planningViewModel.loadMonthlyRequirements()
        } catch {
            // If completion fails, restore executing state
            isExecuting = true
            executionCoordinator.isExecuting = true
            showActionError(error.localizedDescription)
        }
    }

    private func undoCompletion() async {
        guard canPerform(.undoCompletion) else { return }
        guard let record = executionRecord else {
            showActionError(MonthlyCycleCopyCatalog.recordConflict())
            return
        }
        isLoading = true

        do {
            let executionService = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            try executionService.undoCompletion(record)
            cycleState = .executing(
                month: record.monthLabel,
                canFinish: true,
                canUndoStart: record.canUndo
            )
            await loadExecutionRecord()
            await planningViewModel.loadMonthlyRequirements()
        } catch {
            AppLog.error(
                "Failed to undo completion: \(error.localizedDescription)",
                category: .executionTracking
            )
            if let executionError = error as? ExecutionTrackingService.ExecutionError,
               case .undoPeriodExpired = executionError {
                showActionError(MonthlyCycleCopyCatalog.undoCompletionExpired(month: formatMonthLabel(record.monthLabel)))
            } else {
                showActionError(error.localizedDescription)
            }
        }

        isLoading = false
    }

    private var formattedStartConfirmationMonth: String {
        formatMonthLabel(startConfirmationMonth ?? planningMonthLabelForStartTracking())
    }

    private func planningMonthLabelForStartTracking() -> String {
        if case .planning(let month, _) = cycleState {
            return month
        }
        if !planningViewModel.planningMonthLabel.isEmpty {
            return planningViewModel.planningMonthLabel
        }
        return MonthlyExecutionRecord.monthLabel(from: Date())
    }

    private func formattedActionMonth() -> String {
        switch cycleState {
        case .executing(let month, _, _):
            return formatMonthLabel(month)
        case .closed(let month, _):
            return formatMonthLabel(month)
        case .planning(let month, _):
            return formatMonthLabel(month)
        case .conflict:
            return formatMonthLabel(MonthlyExecutionRecord.monthLabel(from: Date()))
        }
    }

    private func showActionError(_ message: String) {
        actionErrorMessage = message
        showActionErrorAlert = true
    }

    private func canPerform(_ action: MonthlyCycleAction) -> Bool {
        let decision = MonthlyCycleActionGate.evaluate(state: cycleState, action: action)
        guard !decision.allowed else { return true }
        showActionError(blockedActionMessage(for: decision, state: cycleState))
        return false
    }

    private func blockedActionMessage(for decision: MonthlyCycleActionDecision, state: UiCycleState) -> String {
        let monthDisplay = displayMonth(for: state)
        switch decision.blockedCopyKey {
        case .startBlockedAlreadyExecuting:
            return MonthlyCycleCopyCatalog.startBlockedAlreadyExecuting(month: monthDisplay)
        case .startBlockedClosedMonth:
            return MonthlyCycleCopyCatalog.startBlockedClosedMonth()
        case .finishBlockedNoExecuting:
            return MonthlyCycleCopyCatalog.finishBlockedNoExecuting()
        case .undoStartExpired:
            return MonthlyCycleCopyCatalog.undoStartExpired(month: monthDisplay)
        case .undoCompletionExpired:
            return MonthlyCycleCopyCatalog.undoCompletionExpired(month: monthDisplay)
        case .recordConflict:
            return MonthlyCycleCopyCatalog.recordConflict()
        case nil:
            return decision.blockedMessage ?? MonthlyCycleCopyCatalog.recordConflict()
        }
    }

    private func displayMonth(for state: UiCycleState) -> String {
        switch state {
        case .planning(let month, _):
            return formatMonthLabel(month)
        case .executing(let month, _, _):
            return formatMonthLabel(month)
        case .closed(let month, _):
            return formatMonthLabel(month)
        case .conflict(let month, _):
            if let month {
                return formatMonthLabel(month)
            }
            return formatMonthLabel(MonthlyExecutionRecord.monthLabel(from: Date()))
        }
    }

    private func nextMonthLabel(after monthLabel: String) -> String? {
        try? PlanningMonthContract.nextLabel(after: monthLabel)
    }
}
