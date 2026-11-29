//
//  BudgetCalculatorSheet.swift
//  CryptoSavingsTracker
//
//  Bottom sheet for budget calculator preview and apply.
//

import SwiftUI
import SwiftData

struct BudgetCalculatorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: MonthlyPlanningViewModel

    @State private var budgetText: String = ""
    @State private var currency: String = "USD"
    @State private var showingCurrencyPicker = false
    @State private var isApplying = false
    @State private var isApplyingSuggestion = false
    @State private var editingGoal: Goal?
    @State private var selectedGoalBlock: ScheduledGoalBlock?
    @State private var lastSubmittedMinorValue: Int64?
    @State private var lastSubmittedCurrency: String = "USD"
    @State private var initialBudgetFingerprint: String = ""
    @State private var showingDiscardConfirmation = false
    @State private var hasStartedTelemetryFlows = false
    #if os(macOS)
    @State private var previewBeforeApply: BudgetComputationResult?
    #endif
    @FocusState private var isAmountFieldFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    #if os(macOS)
                    LazyVStack(spacing: 16) {
                        formSections
                    }
                    #else
                    VStack(spacing: 24) {
                        formSections
                    }
                    #endif
                }
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .padding(DesignSystemLayout.contentInset)
            }
            .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Budget Plan")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                desktopActions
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
        .frame(width: 600, height: 540)
        #endif
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingCurrencyPicker) {
            SearchableCurrencyPicker(selectedCurrency: $currency, pickerType: .fiat)
        }
        // NAV-MOD: MOD-01
        .sheet(item: $editingGoal) { goal in
            EditGoalView(goal: goal, modelContext: goal.modelContext ?? modelContext)
        }
        // NAV-MOD: MOD-01
        .sheet(item: $selectedGoalBlock) { block in
            GoalPaymentScheduleSheet(
                block: block,
                plan: displayedPreviewPlan,
                currency: displayedPreviewCurrency
            )
        }
        .onAppear {
            #if os(macOS)
            guard !hasStartedTelemetryFlows else { return }
            #endif
            currency = viewModel.budgetCurrency
            lastSubmittedCurrency = currency.uppercased()
            if viewModel.hasBudget {
                let canonical = MoneyQuantizer.normalize(
                    Decimal(viewModel.budgetAmount),
                    currency: currency,
                    mode: .halfUp
                )
                budgetText = canonicalDecimalText(for: canonical)
            }
            #if !os(macOS)
            Task {
                await refreshPreview()
            }
            #endif
            if !hasStartedTelemetryFlows {
                hasStartedTelemetryFlows = true
                let tracker = DIContainer.shared.navigationTelemetryTracker
                tracker.flowStarted(
                    journeyID: NavigationJourney.monthlyBudgetAdjust,
                    entryPoint: "budget_calculator_sheet"
                )
                tracker.flowStarted(
                    journeyID: NavigationJourney.planningFlowCancelRecovery,
                    entryPoint: "budget_calculator_sheet"
                )
            }
            initialBudgetFingerprint = fingerprint(amount: parsedBudget, currency: currency)
        }
        #if os(macOS)
        .task(id: desktopPreviewInput) {
            guard desktopPreviewInput != nil else { return }
            await refreshPreview()
        }
        #else
        .onChange(of: budgetText) { _, _ in
            viewModel.invalidateBudgetPreviewForInputChange()
            lastSubmittedMinorValue = nil
            Task {
                await refreshPreview()
            }
        }
        .onChange(of: currency) { _, _ in
            viewModel.invalidateBudgetPreviewForInputChange()
            lastSubmittedMinorValue = nil
            lastSubmittedCurrency = currency.uppercased()
            Task {
                await refreshPreview(force: true)
            }
        }
        #endif
        .onChange(of: isAmountFieldFocused) { _, isFocused in
            if !isFocused {
                normalizeDisplayTextIfPossible()
            }
        }
        #if !os(macOS)
        .overlay {
            if viewModel.isBudgetPreviewLoading || isApplying {
                ProgressView(viewModel.isBudgetPreviewLoading ? "Calculating..." : "Applying...")
            }
        }
        #endif
        .interactiveDismissDisabled(isDirty || isApplying)
        // NAV-MOD: MOD-02
        .confirmationDialog(
            "Discard Budget Changes?",
            isPresented: $showingDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                DIContainer.shared.navigationTelemetryTracker.discardConfirmed(
                    journeyID: NavigationJourney.monthlyBudgetAdjust,
                    formType: "budget_plan"
                )
                dismiss()
            }
            Button("Keep Editing", role: .cancel) { }
        } message: {
            Text("Unsaved budget edits will be lost.")
        }
        #if !os(visionOS)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    isAmountFieldFocused = false
                    normalizeDisplayTextIfPossible()
                }
                .accessibilityIdentifier("budgetKeyboardDoneButton")
            }
        }
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) {
            trackCancel(stage: "toolbar_cancel")
            if isDirty {
                showingDiscardConfirmation = true
            } else {
                dismiss()
            }
        }
        .disabled(isApplying)
    }

    private var saveButton: some View {
        Button {
            applyBudget()
        } label: {
            Text("Save Budget Plan")
                .fontWeight(.semibold)
        }
        .accessibilityIdentifier("saveBudgetPlanButton")
        .disabled(!canApply)
    }

    #if os(macOS)
    private var desktopActions: some View {
        HStack(spacing: DesignSystemSpacing.row) {
            Spacer()
            cancelButton
                .designSystemSecondaryButton()
                .keyboardShortcut(.cancelAction)
            saveButton
                .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                .keyboardShortcut(.defaultAction)
        }
        .padding(DesignSystemLayout.contentInset)
        .background(DesignSystemColors.card(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(DesignSystemColors.surfaceStroke(colorScheme))
                .frame(height: 1)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
    #endif

    @ViewBuilder
    private var formSections: some View {
        budgetInputSection
        feasibilitySection
        previewSection
        timelineSection
        errorSection

        Label("Saving will update contribution amounts for all active goals.", systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            .designSystemCard()
    }

    #if os(macOS)
    private var desktopPreviewInput: String? {
        hasStartedTelemetryFlows ? "\(currency):\(budgetText)" : nil
    }

    private var displayedDesktopSnapshot: BudgetComputationResult? {
        isApplying ? previewBeforeApply : viewModel.budgetComputationResult
    }
    #endif

    private var displayedPreviewPlan: BudgetCalculatorPlan? {
        #if os(macOS)
        displayedDesktopSnapshot?.plan
        #else
        viewModel.budgetPreviewPlan
        #endif
    }

    private var displayedPreviewTimeline: [ScheduledGoalBlock] {
        #if os(macOS)
        displayedDesktopSnapshot?.timeline ?? []
        #else
        viewModel.budgetPreviewTimeline
        #endif
    }

    private var displayedPreviewCurrency: String {
        #if os(macOS)
        displayedDesktopSnapshot?.enteredBudgetCanonical.currency ?? currency
        #else
        currency
        #endif
    }

    private var displayedProtectedConflict: BudgetComputationResult? {
        let snapshot = viewModel.budgetComputationResult
        guard snapshot?.protectedConflictDescription != nil, isCurrentBudgetInfeasible else { return nil }
        return snapshot
    }

    private var isCurrentBudgetInfeasible: Bool {
        viewModel.budgetComputationResult?.state == .blockedInfeasible
            && !viewModel.isBudgetPreviewLoading && !isApplying && isSnapshotCurrent
    }

    private var parsedBudget: MoneyAmount? {
        parseResult.amount
    }

    private var parseResult: MoneyInputParseResult {
        MoneyInputParser.parse(
            rawText: budgetText,
            currency: currency,
            locale: locale,
            mode: .halfUp
        )
    }

    private var saveDisabledReason: String? {
        if let parseFailure = parseResult.failure {
            return parseFailure.message
        }
        if parsedBudget != nil, !isSnapshotCurrent {
            return "Calculating latest amount..."
        }
        if viewModel.isBudgetPreviewLoading {
            return "Calculating latest amount..."
        }
        return viewModel.budgetSaveDisabledReason
    }

    private var budgetAmountAccessibilityValue: String {
        if let parsedBudget {
            return CurrencyFormatter.accessibilityFormat(
                amount: parsedBudget.doubleValue,
                currency: parsedBudget.currency
            )
        }

        let trimmedText = budgetText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedText.isEmpty ? "No amount entered" : trimmedText
    }

    private var isSnapshotCurrent: Bool {
        guard let parsedBudget else { return false }
        return viewModel.isBudgetSnapshotCurrent(for: parsedBudget)
    }

    private var canApply: Bool {
        guard let parsedBudget else { return false }
        guard let snapshot = viewModel.budgetComputationResult, snapshot.state == .readyFeasible else { return false }
        guard isSnapshotCurrent else { return false }
        guard parsedBudget.currency == snapshot.minimumRequiredCanonical.currency else { return false }
        guard viewModel.isBudgetSnapshotFresh else { return false }
        guard MoneyQuantizer.compare(parsedBudget, snapshot.minimumRequiredCanonical) != .orderedAscending else { return false }
        return viewModel.budgetPreviewPlan != nil && !viewModel.isBudgetPreviewLoading && !isApplying
    }

    private var budgetInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Monthly Savings Budget")
                .font(.headline)

            HStack(spacing: 12) {
                Button {
                    showingCurrencyPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Text(currency)
                            .fontWeight(.semibold)
                        Image(systemName: "chevron.down")
                            .font(.caption)
                    }
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("budgetCurrencyButton")
                .accessibilityLabel("Budget currency")
                .accessibilityHint("Double tap to choose the currency used for this monthly budget plan.")
                .accessibilityValue(currency.uppercased())
                .disabled(isApplying)

                budgetAmountField

                #if !os(macOS)
                if isAmountFieldFocused {
                    Button("Done") {
                        isAmountFieldFocused = false
                        normalizeDisplayTextIfPossible()
                    }
                    .font(.subheadline.weight(.semibold))
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("budgetInlineDoneButton")
                    .accessibilityLabel("Finish editing monthly budget amount")
                    .accessibilityHint("Double tap to dismiss the keyboard and keep this budget amount.")
                }
                #endif
            }
        }
        .designSystemCard(.groupedFields)
    }

    private var budgetAmountField: some View {
        TextField("Amount", text: $budgetText)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .focused($isAmountFieldFocused)
            .accessibilityIdentifier("budgetAmountField")
            .accessibilityLabel("Monthly budget amount")
            .accessibilityHint("Enter the amount you can save each month for active goals.")
            .accessibilityValue(budgetAmountAccessibilityValue)
            .disabled(isApplying)
    }

    private var feasibilitySection: some View {
        let feasibility = viewModel.budgetFeasibility
        let state = viewModel.budgetComputationResult?.state

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                #if os(macOS)
                if isApplying || viewModel.isBudgetPreviewLoading {
                    ProgressView()
                        .controlSize(.small)
                    Text(isApplying ? "Applying…" : "Calculating…")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                } else {
                    feasibilityStatus(feasibility)
                }
                #else
                feasibilityStatus(feasibility)
                #endif
            }
            if !canApply, showsSaveDisabledReason, let reason = saveDisabledReason {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(DesignSystemColors.warning(colorScheme))
                    .accessibilityIdentifier("budgetShortfallSaveWarning")
            }

            if state == .blockedRates {
                Text("Rates unavailable for conversion. Refresh rates to validate this budget.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.warning(colorScheme))

                Button {
                    Task { await refreshPreview(force: true) }
                } label: {
                    Label("Refresh Rates", systemImage: "arrow.clockwise")
                }
                .designSystemSecondaryButton()
            }

            if !viewModel.isBudgetPreviewLoading, isSnapshotCurrent, !feasibility.isFeasible {
                let minimumCanonical = viewModel.budgetComputationResult?.minimumRequiredCanonical
                    ?? MoneyQuantizer.normalize(
                        Decimal(feasibility.minimumRequired),
                        currency: currency,
                        mode: .up
                    )
                let minimumFormatted = CurrencyFormatter.format(amount: minimumCanonical)
                let protectedConflict = viewModel.budgetComputationResult?.protectedConflictDescription
                let canIncreaseBudget = protectedConflict == nil
                    || (viewModel.budgetComputationResult?.shortfallCanonical.minorUnitValue ?? 0) > 0

                if canIncreaseBudget {
                    Text("Minimum required: \(minimumFormatted)")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("budgetMinimumRequiredText")

                    Button {
                        #if os(macOS)
                        let alreadySubmitted = parsedBudget == minimumCanonical
                        #endif
                        budgetText = canonicalDecimalText(for: minimumCanonical)
                        BudgetPlanAnalytics.log(.useMinimumTap)
                        #if os(macOS)
                        if alreadySubmitted {
                            Task { await refreshPreview(force: true) }
                        }
                        #else
                        Task {
                            await refreshPreview(force: true)
                        }
                        #endif
                    } label: {
                        Label("Use Minimum \(minimumFormatted)", systemImage: "arrow.up.circle.fill")
                    }
                    .accessibilityIdentifier("useMinimumBudgetButton")
                    .designSystemSecondaryButton()
                    .disabled(viewModel.isBudgetPreviewLoading || !isSnapshotCurrent)
                }

                if protectedConflict == nil, !feasibility.infeasibleGoals.isEmpty {
                    Divider()
                    Text("Budget Shortfall")
                        .font(.caption)
                        .fontWeight(.semibold)

                    ForEach(feasibility.infeasibleGoals) { goal in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(goal.goalName)
                                .font(.caption)
                                .fontWeight(.semibold)
                            Text("Needs \(goal.formattedRequired)/mo")
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            Text("Shortfall: \(goal.formattedShortfall)")
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                    }
                }

                if !feasibility.suggestions.isEmpty {
                    Divider()
                    Text("Quick fixes")
                        .font(.caption)
                        .fontWeight(.semibold)

                    ForEach(feasibility.suggestions) { suggestion in
                        Button {
                            applySuggestion(suggestion)
                        } label: {
                            Label(suggestion.title, systemImage: suggestion.icon)
                                .font(.caption)
                        }
                        .designSystemSecondaryButton()
                        .disabled(isApplyingSuggestion)
                    }
                }
            }
        }
        .frame(minHeight: 132 - 2 * DesignSystemLayout.contentInset, alignment: .topLeading)
        .designSystemCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(!canApply && saveDisabledReason != nil ? "budgetShortfallSaveWarning" : "budgetFeasibilityCard")
        .accessibilityLabel("Budget status")
        .accessibilityValue(feasibility.statusDescription)
        .accessibilityHint(canApply ? "Double tap to save budget plan." : "Resolve the issue before saving.")
        #if !os(macOS)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state)
        #endif
    }

    private var showsSaveDisabledReason: Bool {
        #if os(macOS)
        !isApplying && !viewModel.isBudgetPreviewLoading
        #else
        true
        #endif
    }

    @ViewBuilder
    private func feasibilityStatus(_ feasibility: FeasibilityResult) -> some View {
        Image(systemName: feasibility.statusLevel.iconName)
            .foregroundStyle(feasibilityColor)
        Text(feasibility.statusDescription)
            .font(.subheadline)
            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            .accessibilityIdentifier("budgetFeasibilityStatusText")
    }

    private var previewSection: some View {
        let conflict = displayedProtectedConflict
        let partialPayment = conflict?.protectedConflictFirstPayment
        let payment = displayedPreviewPlan?.schedule.first ?? partialPayment

        return VStack(alignment: .leading, spacing: 8) {
            if let partialPayment {
                Text("Draft Monthly Contributions")
                    .font(.headline)
                Text(partialPayment.paymentDate, format: .dateTime.month(.wide).year())
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .environment(\.timeZone, PlanningMonthContract.storageCalendar.timeZone)
                if partialPayment.contributions.contains(where: { ($0.creditedInGoalCurrency ?? 0) > 0 }) {
                    Text("Amounts include contributions already recorded.")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            } else {
                Text("This Month's Contribution")
                    .font(.headline)
            }

            if let payment, !payment.contributions.isEmpty {
                ForEach(payment.contributions, id: \.goalId) { contribution in
                    previewAmountRow(
                        name: contribution.goalName,
                        formattedAmount: CurrencyFormatter.format(
                            amount: contribution.amount,
                            currency: displayedPreviewCurrency,
                            maximumFractionDigits: 2
                        )
                    )
                }
            } else if let conflict, !conflict.protectedConflictOutstanding.isEmpty {
                Text("Remaining to reach affected goals")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                ForEach(conflict.protectedConflictOutstanding) { goal in
                    previewAmountRow(name: goal.name, formattedAmount: CurrencyFormatter.format(amount: goal.remaining))
                }
            } else if isCurrentBudgetInfeasible {
                Text("Contributions are unavailable until the budget conflict is resolved.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else if parsedBudget != nil {
                Text("No contributions to preview.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                Text("Enter a budget to preview contributions.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .designSystemCard()
    }

    private func previewAmountRow(name: String, formattedAmount: String) -> some View {
        HStack {
            Text(name)
                .font(.subheadline)
            Spacer()
            Text(formattedAmount)
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Upcoming Schedule")
                    .font(.headline)
                HelpTooltip(
                    title: "Allocation Order",
                    description: "Goals are funded in order of deadline. The earliest deadline receives contributions first, ensuring all targets can be met.",
                    icon: "questionmark.circle"
                )
            }

            if isCurrentBudgetInfeasible {
                Text("The full schedule is unavailable until the budget conflict is resolved.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else if displayedPreviewTimeline.isEmpty {
                Text("Timeline preview will appear here.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                BudgetTimelineBar(blocks: displayedPreviewTimeline, currency: displayedPreviewCurrency)

                ForEach(Array(displayedPreviewTimeline.enumerated()), id: \.element.goalId) { index, block in
                    Button {
                        selectedGoalBlock = block
                    } label: {
                        HStack(alignment: .top) {
                            Circle()
                                .fill(timelineColor(for: index))
                                .frame(width: 10, height: 10)
                                .padding(.top, 4)
                            if let emoji = block.emoji {
                                Text(emoji)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(block.goalName)
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                    if block.isComplete {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(DesignSystemColors.success(colorScheme))
                                    }
                                }
                                Text(block.dateRange)
                                    .font(.caption2)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                HStack(spacing: 12) {
                                    Text("Total: \(CurrencyFormatter.format(amount: block.totalAmount, currency: displayedPreviewCurrency))")
                                        .font(.caption2)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                                    if block.paymentCount > 0 {
                                        let monthlyAmount = block.totalAmount / Double(block.paymentCount)
                                        Label(
                                            "\(CurrencyFormatter.format(amount: monthlyAmount, currency: displayedPreviewCurrency))/mo",
                                            systemImage: "calendar"
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    }
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                Text("\(block.paymentCount) payments")
                                    .font(.caption2)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isBudgetPreviewLoading || isApplying)
                }
            }
        }
        .designSystemCard()
    }

    private var errorSection: some View {
        let conflict = viewModel.budgetComputationResult?.protectedConflictDescription
        let localizedConflict = conflict.map { MonthlyPlanningError.calculationFailed($0).localizedDescription }
        return Group {
            if let error = viewModel.budgetPreviewError,
               error != conflict, error != localizedConflict {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.error(colorScheme))
                    .designSystemCard()
            }
        }
    }

    private var feasibilityColor: Color {
        switch viewModel.budgetFeasibility.statusLevel {
        case .achievable: return DesignSystemColors.success(colorScheme)
        case .atRisk: return DesignSystemColors.warning(colorScheme)
        case .critical: return DesignSystemColors.error(colorScheme)
        }
    }

    private func timelineColor(for index: Int) -> Color {
        let palette = AccessibleColors.chartColors
        return palette[index % palette.count].opacity(0.6)
    }

    private func refreshPreview(force: Bool = false) async {
        guard let amount = parsedBudget else {
            // Reset submission fingerprint so returning to the same canonical value
            // after invalid input still triggers a fresh preview.
            lastSubmittedMinorValue = nil
            lastSubmittedCurrency = currency.uppercased()
            #if os(macOS)
            viewModel.invalidateBudgetPreviewForInputChange()
            #endif
            if let failure = parseResult.failure {
                BudgetPlanAnalytics.log(.parseFailure)
                BudgetPlanAnalytics.log(.parseFailureType, properties: ["type": failure.rawValue])
                DIContainer.shared.navigationTelemetryTracker.recoveryCompleted(
                    journeyID: NavigationJourney.planningFlowCancelRecovery,
                    recoveryPath: "budget_parse_failure_\\(failure.rawValue)",
                    success: false
                )
                viewModel.budgetSaveDisabledReason = failure.message
            }
            #if !os(macOS)
            viewModel.budgetPreviewPlan = nil
            viewModel.budgetPreviewTimeline = []
            viewModel.budgetPreviewError = nil
            viewModel.budgetComputationResult = nil
            viewModel.isBudgetPreviewLoading = false
            #endif
            return
        }

        let minorValue = amount.minorUnitValue
        if !force,
           minorValue == lastSubmittedMinorValue,
           lastSubmittedCurrency == currency.uppercased() {
            return
        }

        lastSubmittedMinorValue = minorValue
        lastSubmittedCurrency = currency.uppercased()
        await viewModel.previewBudget(
            amount: amount,
            currency: currency,
            forceRateRefresh: force
        )
    }

    private func applyBudget() {
        guard let amount = parsedBudget, let plan = viewModel.budgetPreviewPlan else { return }
        #if os(macOS)
        previewBeforeApply = viewModel.budgetComputationResult
        #endif
        isApplying = true
        Task {
            let applied = await viewModel.applyBudgetPlan(plan: plan, amount: amount.doubleValue, currency: currency)
            isApplying = false
            #if os(macOS)
            previewBeforeApply = nil
            #endif
            if applied {
                let tracker = DIContainer.shared.navigationTelemetryTracker
                tracker.flowCompleted(
                    journeyID: NavigationJourney.monthlyBudgetAdjust,
                    result: "saved"
                )
                tracker.flowCompleted(
                    journeyID: NavigationJourney.planningFlowCancelRecovery,
                    result: "saved"
                )
                tracker.recoveryCompleted(
                    journeyID: NavigationJourney.planningFlowCancelRecovery,
                    recoveryPath: "budget_apply",
                    success: true
                )
                dismiss()
            }
        }
    }

    private func applySuggestion(_ suggestion: FeasibilitySuggestion) {
        switch suggestion {
        case .increaseBudget(let to, _):
            let canonical = MoneyQuantizer.normalize(Decimal(to), currency: currency, mode: .halfUp)
            budgetText = canonicalDecimalText(for: canonical)
        case .editGoal(let goalId, _):
            editingGoal = viewModel.goals.first { $0.id == goalId }
        default:
            let amount = parsedBudget?.doubleValue ?? 0
            isApplyingSuggestion = true
            Task {
                _ = await viewModel.applyFeasibilitySuggestion(
                    suggestion,
                    currentBudget: amount,
                    currency: currency
                )
                isApplyingSuggestion = false
                await refreshPreview(force: true)
            }
        }
    }

    private func canonicalDecimalText(for amount: MoneyAmount) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.minimumFractionDigits = amount.minorUnits
        formatter.maximumFractionDigits = amount.minorUnits
        return formatter.string(from: NSDecimalNumber(decimal: amount.value))
            ?? NSDecimalNumber(decimal: amount.value).stringValue
    }

    private func normalizeDisplayTextIfPossible() {
        guard let amount = parsedBudget else { return }
        budgetText = canonicalDecimalText(for: amount)
    }

    private var isDirty: Bool {
        fingerprint(amount: parsedBudget, currency: currency) != initialBudgetFingerprint
    }

    private func fingerprint(amount: MoneyAmount?, currency: String) -> String {
        let minorValue = amount?.minorUnitValue ?? Int64.min
        return "\(currency.uppercased()):\(minorValue)"
    }

    private func trackCancel(stage: String) {
        let tracker = DIContainer.shared.navigationTelemetryTracker
        tracker.cancelled(
            journeyID: NavigationJourney.monthlyBudgetAdjust,
            isDirty: isDirty,
            cancelStage: stage
        )
        tracker.cancelled(
            journeyID: NavigationJourney.planningFlowCancelRecovery,
            isDirty: isDirty,
            cancelStage: stage
        )
    }
}

private struct BudgetTimelineBar: View {
    @Environment(\.colorScheme) private var colorScheme

    let blocks: [ScheduledGoalBlock]
    let currency: String
    @State private var selectedBlock: ScheduledGoalBlock?

    private var totalPayments: Double {
        let total = blocks.map(\.paymentCount).reduce(0, +)
        return max(1, Double(total))
    }

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 4
            let width = max(0, proxy.size.width - CGFloat(max(0, blocks.count - 1)) * spacing)
            HStack(spacing: spacing) {
                ForEach(Array(blocks.enumerated()), id: \.element.goalId) { index, block in
                    let fraction = Double(block.paymentCount) / totalPayments
                    RoundedRectangle(cornerRadius: 6)
                        .fill(color(for: index))
                        .frame(width: width * fraction, height: 10)
                        .onTapGesture {
                            selectedBlock = block
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 10)
        // NAV-MOD: MOD-01
        .popover(item: $selectedBlock) { block in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let emoji = block.emoji {
                        Text("\(emoji) \(block.goalName)")
                            .font(.headline)
                    } else {
                        Text(block.goalName)
                            .font(.headline)
                    }
                    if block.isComplete {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DesignSystemColors.success(colorScheme))
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Label(block.dateRange, systemImage: "calendar")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Label("\(block.paymentCount) monthly payments", systemImage: "repeat")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Text("Total: \(CurrencyFormatter.format(amount: block.totalAmount, currency: currency, maximumFractionDigits: 0))")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    if block.paymentCount > 0 {
                        let monthlyAmount = block.totalAmount / Double(block.paymentCount)
                        Label(
                            "\(CurrencyFormatter.format(amount: monthlyAmount, currency: currency, maximumFractionDigits: 0))/month",
                            systemImage: "creditcard"
                        )
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
            }
            .designSystemCard(.groupedFields)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func color(for index: Int) -> Color {
        let palette = AccessibleColors.chartColors
        return palette[index % palette.count].opacity(0.6)
    }
}

// MARK: - Goal Payment Schedule Sheet

private struct GoalPaymentScheduleSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    let block: ScheduledGoalBlock
    let plan: BudgetCalculatorPlan?
    let currency: String

    private var goalPayments: [(payment: ScheduledPayment, contribution: GoalContribution)] {
        guard let plan = plan else { return [] }
        var result: [(ScheduledPayment, GoalContribution)] = []
        for payment in plan.schedule {
            if let contribution = payment.contributions.first(where: { $0.goalId == block.goalId }) {
                result.append((payment, contribution))
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    summaryRow
                        .listRowBackground(DesignSystemColors.card(colorScheme))
                } header: {
                    Text("Summary")
                }

                Section {
                    ForEach(goalPayments, id: \.payment.id) { payment, contribution in
                        paymentRow(payment: payment, contribution: contribution)
                            .listRowBackground(DesignSystemColors.card(colorScheme))
                    }
                } header: {
                    Text("Payment Schedule")
                }
            }
            .scrollContentBackground(.hidden)
            .background(DesignSystemColors.canvas(colorScheme))
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle(block.goalName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var summaryRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let emoji = block.emoji {
                    Text(emoji)
                        .font(.title)
                }
                VStack(alignment: .leading) {
                    Text(block.goalName)
                        .font(.headline)
                    Text(block.dateRange)
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                Spacer()
                if block.isComplete {
                    Label("Completes", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.success(colorScheme))
                }
            }

            Divider()

            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Total")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(CurrencyFormatter.format(amount: block.totalAmount, currency: currency, maximumFractionDigits: 2))
                        .designSystemAmount(.subheadline.weight(.semibold))
                }

                Spacer()

                VStack(alignment: .leading) {
                    Text("Payments")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text("\(block.paymentCount)")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                }

                Spacer()

                if block.paymentCount > 0 {
                    VStack(alignment: .leading) {
                        Text("Per Month")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        let monthlyAmount = block.totalAmount / Double(block.paymentCount)
                        Text(CurrencyFormatter.format(amount: monthlyAmount, currency: currency, maximumFractionDigits: 2))
                            .designSystemAmount(.subheadline.weight(.semibold))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func paymentRow(payment: ScheduledPayment, contribution: GoalContribution) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.formattedDateFull)
                    .font(.subheadline)
                HStack(spacing: 8) {
                    Text("Payment #\(payment.paymentNumber)")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    if contribution.isGoalComplete {
                        Text("Complete")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DesignSystemColors.success(colorScheme).opacity(0.12))
                            .foregroundStyle(DesignSystemColors.success(colorScheme))
                            .clipShape(Capsule())
                    }
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(CurrencyFormatter.format(amount: contribution.amount, currency: currency, maximumFractionDigits: 2))
                    .designSystemAmount(.subheadline.weight(.medium))
                Text("Running: \(CurrencyFormatter.format(amount: contribution.runningTotal, currency: currency, maximumFractionDigits: 0))")
                    .font(.caption2)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .padding(.vertical, 2)
    }
}
