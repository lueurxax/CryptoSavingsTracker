//
//  EditGoalView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import SwiftUI
import SwiftData
import Foundation

struct EditGoalView: View {
    @Environment(\.colorScheme) private var colorScheme

    @StateObject private var viewModel: GoalEditViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showingCurrencyPicker = false
    @State private var showingDeleteConfirmation = false
    @State private var showingArchiveConfirmation = false
    @State private var showingDiscardConfirmation = false
    @State private var hasStartedTelemetryFlow = false
    @State private var hasAttemptedSubmit = false
    @State private var saveErrorMessage: String?
    @State private var archiveErrorMessage: String?
    @State private var accessErrorMessage: String?
    @FocusState private var focusedField: GoalValidationField?

    struct PreviewState {
        var goalName: String? = nil
        var targetAmount: Double? = nil
        var deadline: Date? = nil
        var startDate: Date? = nil
        var hasAttemptedSubmit: Bool = false
        var saveErrorMessage: String? = nil
    }
    
    init(goal: Goal, modelContext: ModelContext, previewState: PreviewState = PreviewState()) {
        if let goalName = previewState.goalName {
            goal.name = goalName
        }
        if let targetAmount = previewState.targetAmount {
            goal.targetAmount = targetAmount
        }
        if let deadline = previewState.deadline {
            goal.deadline = deadline
        }
        if let startDate = previewState.startDate {
            goal.startDate = startDate
        }

        self._viewModel = StateObject(wrappedValue: GoalEditViewModel(goal: goal, modelContext: modelContext))
        self._hasAttemptedSubmit = State(initialValue: previewState.hasAttemptedSubmit)
        self._saveErrorMessage = State(initialValue: previewState.saveErrorMessage)
    }
    
    private var isCompact: Bool {
        horizontalSizeClass == .compact
    }

    private var cancelButtonPlacement: ToolbarItemPlacement {
#if os(iOS)
        .navigationBarLeading
#else
        .cancellationAction
#endif
    }
    
    private var saveButtonPlacement: ToolbarItemPlacement {
#if os(iOS)
        .navigationBarTrailing
#else
        .primaryAction
#endif
    }

    private var goalNameBinding: Binding<String> {
        Binding(
            get: { viewModel.goal.name },
            set: { newValue in
                viewModel.goal.name = newValue
                handleFormChange()
            }
        )
    }

    private var targetAmountBinding: Binding<String> {
        Binding(
            get: { viewModel.targetAmountDraft },
            set: { newValue in
                saveErrorMessage = nil
                viewModel.setTargetAmountDraft(newValue)
            }
        )
    }

    private var startDateBinding: Binding<Date> {
        Binding(
            get: { viewModel.goal.startDate },
            set: { newValue in
                viewModel.goal.startDate = newValue
                handleFormChange()
            }
        )
    }

    private var deadlineBinding: Binding<Date> {
        Binding(
            get: { viewModel.goal.deadline },
            set: { newValue in
                viewModel.goal.deadline = newValue
                handleFormChange()
            }
        )
    }

    private var shouldShowValidationFeedback: Bool {
        hasAttemptedSubmit || viewModel.hasValidationErrors
    }

    private var focusedFieldIdentifier: String? {
        focusedField?.rawValue
    }
}

extension EditGoalView {
    var body: some View {
        Group {
            if let accessErrorMessage {
                NavigationStack {
                    ContentUnavailableView(
                        "Read-Only Shared Goal",
                        systemImage: "hand.raised.fill",
                        description: Text(accessErrorMessage)
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", action: dismiss.callAsFunction)
                        }
                    }
                }
            } else {
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(spacing: 24, pinnedViews: []) {
                    // Impact Preview (if changes detected)
                    if viewModel.showingImpactPreview {
                        VStack(spacing: 16) {
                            ImpactPreviewCard(
                                impact: viewModel.impactSummary,
                                currency: viewModel.selectedCurrency
                            )
                            .padding(.horizontal)
                            
                            Divider()
                        }
                        .padding(.bottom, 8)
                    }
                    
                    // Basic Information Section
                    FormSection(
                        title: "Basic Information",
                        icon: "info.circle"
                    ) {
                        // Goal Name
                        FormField(label: "Goal Name") {
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Enter goal name", text: goalNameBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityLabel("Goal name")
                                    .accessibilityHint("Enter a descriptive name for your savings goal")
                                    .focused($focusedField, equals: .name)

                                if shouldShowValidationFeedback, let error = viewModel.fieldErrors[.name] {
                                    GoalFormInlineError(message: error)
                                }
                            }
                            .id(GoalValidationField.name)
                        }
                        
                        // Target Amount
                        FormField(label: "Target Amount") {
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("0", text: targetAmountBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.body.monospacedDigit())
                                    .designSystemDecimalKeyboard()
                                    .accessibilityIdentifier("editGoalTargetAmountField")
                                    .accessibilityLabel("Target amount in \(viewModel.selectedCurrency)")
                                    .focused($focusedField, equals: .targetAmount)

                                if shouldShowValidationFeedback, let error = viewModel.fieldErrors[.targetAmount] {
                                    GoalFormInlineError(message: error)
                                }
                            }
                            .id(GoalValidationField.targetAmount)
                        }
                        FormField(label: "Currency") {
                            if let lockReason = viewModel.currencyLockReason {
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(viewModel.goal.currency, systemImage: "lock")
                                        .font(.body.monospacedDigit())
                                        .accessibilityIdentifier("editGoalLockedCurrency")
                                    Text(lockReason)
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                }
                            } else {
                                Button {
                                    focusedField = nil
                                    showingCurrencyPicker = true
                                } label: {
                                    HStack {
                                        Label(viewModel.selectedCurrency, systemImage: "banknote")
                                        Spacer()
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.caption)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .designSystemSecondaryButton()
                                .accessibilityLabel("Change goal currency")
                                .accessibilityValue(viewModel.selectedCurrency)
                                .accessibilityIdentifier("editGoalCurrencyButton")
                                Text("Changing currency does not convert the target amount.")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }
                    }
                    
                    // Visual & Metadata Section
                    CustomizationSection(viewModel: viewModel)
                        
                    // Timeline Section
                    FormSection(
                        title: "Timeline",
                        icon: "calendar"
                    ) {
                        // Start Date
                        FormField(label: "Start Date") {
                            VStack(spacing: 8) {
                                if !viewModel.goal.allocatedAssets.isEmpty {
                                    HStack {
                                        Image(systemName: "info.circle.fill")
                                            .foregroundColor(DesignSystemColors.warning(colorScheme))
                                            .font(.caption)
                                        Text("Cannot change start date when transactions exist")
                                            .font(.caption)
                                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                        Spacer()
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 8)
                                    .background(DesignSystemColors.warning(colorScheme).opacity(0.1))
                                    .cornerRadius(6)
                                }
                                
                                DatePicker(
                                    "Start Date",
                                    selection: startDateBinding,
                                    displayedComponents: .date
                                )
                                .datePickerStyle(.compact)
                                .disabled(!viewModel.goal.allocatedAssets.isEmpty)
                                .accessibilityLabel("Goal start date")
                                .accessibilityHint(!viewModel.goal.allocatedAssets.isEmpty ? "Cannot change start date when transactions exist" : "Select when you want to start this goal")

                                if shouldShowValidationFeedback, let error = viewModel.fieldErrors[.startDate] {
                                    GoalFormInlineError(message: error)
                                }
                            }
                            .id(GoalValidationField.startDate)
                        }
                        
                        // Deadline
                        FormField(label: "Target Date") {
                            VStack(alignment: .leading, spacing: 6) {
                                DatePicker(
                                    "Deadline",
                                    selection: deadlineBinding,
                                    in: viewModel.earliestSelectableDeadline...,
                                    displayedComponents: .date
                                )
                                .datePickerStyle(.compact)
                                .accessibilityLabel("Goal deadline")
                                .accessibilityHint("Select when you want to complete this goal")

                                if shouldShowValidationFeedback, let error = viewModel.fieldErrors[.deadline] {
                                    GoalFormInlineError(message: error)
                                }
                            }
                            .id(GoalValidationField.deadline)
                        }
                        
                        // Days Remaining Display
                        HStack {
                            Image(systemName: "clock")
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            Text("\(viewModel.goal.daysRemaining) days remaining")
                                .font(.callout)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            Spacer()
                        }
                        .padding(.top, 8)

                        if viewModel.goal.lifecycleStatus == .active,
                           viewModel.canEnableMonthlyMinimumProtection || viewModel.goal.protectsMonthlyMinimum {
                            monthlyMinimumConfiguration
                        }
                    }
                    if viewModel.goal.lifecycleStatus == .active {
                        FormSection(title: "Reminders", icon: "bell") {
                            reminderConfiguration
                        }
                    }
                    // Archive Section (if not archived)
                    if !viewModel.goal.isArchived {
                        ArchiveSection(onArchive: { showingArchiveConfirmation = true })
                    }
                    
                    // Bottom padding for safe area
                    Rectangle()
                        .fill(Color.clear)
                        .frame(height: 16)
                    }
                    .padding(.horizontal)
                    .padding(.top, 16)
                }
                .background(DesignSystemColors.canvas(colorScheme))
                .navigationTitle("Edit Goal")
                .sheet(isPresented: $showingCurrencyPicker) {
                    SearchableCurrencyPicker(
                        selectedCurrency: Binding(
                            get: { viewModel.selectedCurrency },
                            set: {
                                saveErrorMessage = nil
                                viewModel.selectCurrency($0)
                            }
                        ),
                        pickerType: .fiat,
                        titleOverride: "Goal Currency",
                        includeBankHoldings: true
                    )
                }
#if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
#endif
                .navigationBarBackButtonHidden(true)
                .toolbar {
                ToolbarItem(placement: cancelButtonPlacement) {
                    Button("Cancel") {
                        if viewModel.isDirty {
                            DIContainer.shared.navigationTelemetryTracker.cancelled(
                                journeyID: NavigationJourney.goalCreateEdit,
                                isDirty: true,
                                cancelStage: "toolbar_cancel"
                            )
                            showingDiscardConfirmation = true
                            return
                        }
                        if viewModel.isDirty {
                            viewModel.cancel()
                        }
                        DIContainer.shared.navigationTelemetryTracker.cancelled(
                            journeyID: NavigationJourney.goalCreateEdit,
                            isDirty: viewModel.isDirty,
                            cancelStage: "toolbar_cancel"
                        )
                        dismiss()
                    }
                }

#if !os(iOS)
                ToolbarItem(placement: saveButtonPlacement) {
                    Button("Save") {
                        Task {
                            do {
                                try await viewModel.save()
                                DIContainer.shared.navigationTelemetryTracker.flowCompleted(
                                    journeyID: NavigationJourney.goalCreateEdit,
                                    result: "saved"
                                )
                                dismiss()
                            } catch {
                                DIContainer.shared.navigationTelemetryTracker.recoveryCompleted(
                                    journeyID: NavigationJourney.goalCreateEdit,
                                    recoveryPath: "save_error",
                                    success: false
                                )
                            }
                        }
                    }
                    .disabled(!viewModel.canSave)
                    .fontWeight(viewModel.canSave ? .semibold : .regular)
                }
#endif
                }
#if os(iOS)
                .safeAreaInset(edge: .bottom) {
                    GoalFormBottomActionBar(
                        validationIssues: shouldShowValidationFeedback ? viewModel.validationErrors : [],
                        saveErrorMessage: saveErrorMessage,
                        isSaving: viewModel.isSaving,
                        primaryButtonTitle: saveErrorMessage == nil ? "Save Changes" : "Retry Save",
                        primaryButtonIdentifier: "saveGoalChangesButton",
                        focusedFieldIdentifier: focusedFieldIdentifier,
                        onRetry: saveErrorMessage == nil ? nil : { Task { await attemptSave(using: scrollProxy) } },
                        onPrimaryAction: { Task { await attemptSave(using: scrollProxy) } }
                    )
                }
#endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 400)
        #endif
        .tint(DesignSystemColors.link(colorScheme))
        .overlay(alignment: .topLeading) {
            GoalFormUITestHooks(focusedFieldIdentifier: focusedFieldIdentifier)
        }
        .interactiveDismissDisabled(viewModel.isDirty)
        .onAppear {
            validateWritableContext()
            guard !hasStartedTelemetryFlow else { return }
            hasStartedTelemetryFlow = true
            DIContainer.shared.navigationTelemetryTracker.flowStarted(
                journeyID: NavigationJourney.goalCreateEdit,
                entryPoint: "edit_goal_sheet"
            )
        }
        // NAV-MOD: MOD-02
        .confirmationDialog(
            "Discard Changes?",
            isPresented: $showingDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                DIContainer.shared.navigationTelemetryTracker.discardConfirmed(
                    journeyID: NavigationJourney.goalCreateEdit,
                    formType: "goal_edit"
                )
                viewModel.cancel()
                dismiss()
            }
            Button("Keep Editing", role: .cancel) { }
        } message: {
            Text("Unsaved goal changes will be lost.")
        }
        // NAV-MOD: MOD-04
        .confirmationDialog(
            "Archive Goal",
            isPresented: $showingArchiveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Archive", role: .destructive) {
                Task { await attemptArchive() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This goal will be moved to your archived goals. You can restore it anytime from the archived goals list.")
        }
        .alert(
            "Unable to Archive Goal",
            isPresented: Binding(
                get: { archiveErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        archiveErrorMessage = nil
                    }
                }
            )
        ) {
            Button("Retry Archive") {
                Task { await attemptArchive() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(archiveErrorMessage ?? "")
        }
            }
        }
    }
}

extension EditGoalView {
    private var monthlyMinimumConfiguration: some View {
        VStack(alignment: .leading, spacing: DesignSystemSpacing.compact) {
            Toggle(
                "Reserve a monthly minimum",
                isOn: Binding(
                    get: { viewModel.protectsMonthlyMinimum },
                    set: { enabled in
                        saveErrorMessage = nil
                        viewModel.setProtectsMonthlyMinimum(enabled)
                    }
                )
            )
            .toggleStyle(SwitchToggleStyle())
            .disabled(
                viewModel.isSaving
                    || (!viewModel.canEnableMonthlyMinimumProtection && !viewModel.protectsMonthlyMinimum)
            )
            .accessibilityIdentifier("editGoalMonthlyMinimumToggle")

            Text("Monthly Planning divides your remaining target across payment dates through the deadline.")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }

    private var reminderConfiguration: some View {
        ReminderConfigurationView(
            isEnabled: Binding(
                get: { viewModel.goal.isReminderEnabled },
                set: { enabled in
                    if enabled {
                        viewModel.goal.reminderFrequency = (viewModel.goal.frequency ?? .weekly).rawValue
                        viewModel.goal.reminderTime = viewModel.goal.reminderTime
                            ?? ReminderConfigurationView.defaultReminderTime
                    } else {
                        viewModel.goal.clearReminderConfiguration()
                    }
                    handleFormChange()
                }
            ),
            frequency: Binding(
                get: { viewModel.goal.frequency ?? .weekly },
                set: { frequency in
                    viewModel.goal.reminderFrequency = frequency.rawValue
                    handleFormChange()
                }
            ),
            reminderTime: Binding(
                get: { viewModel.goal.reminderTime },
                set: { time in
                    viewModel.goal.reminderTime = time
                    handleFormChange()
                }
            ),
            firstReminderDate: Binding(
                get: { viewModel.goal.firstReminderDate },
                set: { date in
                    viewModel.goal.firstReminderDate = date
                    handleFormChange()
                }
            ),
            startDate: viewModel.goal.startDate,
            deadline: viewModel.goal.deadline,
            showAdvancedOptions: true
        )
    }

    private func validateWritableContext() {
        do {
            try DIContainer.shared.familyShareAccessGuard.assertOwnerWritable(goal: viewModel.goal)
        } catch {
            accessErrorMessage = error.localizedDescription
        }
    }

    private func handleFormChange() {
        saveErrorMessage = nil
        viewModel.triggerChangeDetection()
    }

    @MainActor
    private func attemptArchive() async {
        archiveErrorMessage = nil
        do {
            try await viewModel.archiveGoal()
            dismiss()
        } catch {
            archiveErrorMessage = "Unable to archive this goal right now. Please try again."
        }
    }

    @MainActor
    private func attemptSave(using scrollProxy: ScrollViewProxy) async {
        hasAttemptedSubmit = true
        saveErrorMessage = nil
        viewModel.validate()

        if viewModel.hasValidationErrors {
            focusFirstInvalidField(using: scrollProxy)
            DIContainer.shared.navigationTelemetryTracker.recoveryCompleted(
                journeyID: NavigationJourney.goalCreateEdit,
                recoveryPath: "validation_error",
                success: false
            )
            return
        }

        if !viewModel.isDirty {
            dismiss()
            return
        }

        do {
            try await viewModel.save()
            DIContainer.shared.navigationTelemetryTracker.flowCompleted(
                journeyID: NavigationJourney.goalCreateEdit,
                result: "saved"
            )
            dismiss()
        } catch GoalEditError.validationFailed {
            focusFirstInvalidField(using: scrollProxy)
            DIContainer.shared.navigationTelemetryTracker.recoveryCompleted(
                journeyID: NavigationJourney.goalCreateEdit,
                recoveryPath: "validation_error",
                success: false
            )
        } catch {
            saveErrorMessage = PersistenceMutationErrorPresentation.message(
                for: error,
                fallback: "Unable to save this goal right now. Please try again."
            )
            DIContainer.shared.navigationTelemetryTracker.recoveryCompleted(
                journeyID: NavigationJourney.goalCreateEdit,
                recoveryPath: "save_error",
                success: false
            )
        }
    }

    private func focusFirstInvalidField(using scrollProxy: ScrollViewProxy) {
        guard let firstInvalidField = viewModel.firstInvalidField else { return }

        withAnimation(.easeInOut(duration: 0.2)) {
            scrollProxy.scrollTo(firstInvalidField, anchor: .center)
        }

        switch firstInvalidField {
        case .name:
            focusedField = .name
        case .targetAmount:
            focusedField = .targetAmount
        case .deadline, .startDate:
            focusedField = nil
        }
    }
    
}

// MARK: - Supporting Views
struct FormSection<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let icon: String
    let content: Content
    
    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Section Header
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(DesignSystemColors.info(colorScheme))
                    .font(.title3)
                    .frame(width: 20)
                
                Text(title)
                    .font(.headline)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityAddTraits(.isHeader)
                
                Spacer()
            }
            
            // Section Content
            VStack(alignment: .leading, spacing: 12) {
                content
            }
        }
        .designSystemCard(.groupedFields)
    }
}

struct FormField<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    let label: String
    let content: Content
    
    init(label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
            
            content
        }
    }
}

struct ValidationErrorsView: View {
    @Environment(\.colorScheme) private var colorScheme

    let errors: [String]
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(DesignSystemColors.error(colorScheme))
                    .font(.title3)
                
                Text("Please fix the following issues:")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(DesignSystemColors.error(colorScheme))
                
                Spacer()
            }
            
            VStack(alignment: .leading, spacing: 6) {
                ForEach(errors, id: \.self) { error in
                    HStack(alignment: .top) {
                        Image(systemName: "minus.circle.fill")
                            .foregroundColor(DesignSystemColors.error(colorScheme))
                            .font(.caption)
                            .padding(.top, 2)
                        
                        Text(error)
                            .font(.callout)
                            .foregroundColor(DesignSystemColors.error(colorScheme))
                            .multilineTextAlignment(.leading)
                        
                        Spacer()
                    }
                }
            }
        }
        .designSystemCard(.groupedFields)
    }
}

struct ArchiveSection: View {
    @Environment(\.colorScheme) private var colorScheme

    let onArchive: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "archivebox")
                    .foregroundColor(DesignSystemColors.warning(colorScheme))
                    .font(.title3)
                
                Text("Archive Goal")
                    .font(.headline)
                    .fontWeight(.semibold)
                
                Spacer()
            }
            
            Text("Archive this goal to remove it from your active goals list. You can restore it anytime from the archived goals section.")
                .font(.callout)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .multilineTextAlignment(.leading)
            
            Button("Archive Goal") {
                onArchive()
            }
            .designSystemSecondaryButton()
            .font(.callout.weight(.medium))
            .accessibilityLabel("Archive this goal")
            .accessibilityHint("Removes goal from active list but keeps all data")
        }
        .designSystemCard(.groupedFields)
    }
}
