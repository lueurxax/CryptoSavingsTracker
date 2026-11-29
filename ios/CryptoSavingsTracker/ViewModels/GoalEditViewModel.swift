//
//  GoalEditViewModel.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import Foundation
import SwiftData
import SwiftUI
import Combine

@MainActor
class GoalEditViewModel: ObservableObject {
    // MARK: - Published Properties
    @Published var goal: Goal
    @Published private(set) var targetAmountDraft: String
    @Published private(set) var selectedCurrency: String
    @Published private(set) var currencyLockReason: String?
    @Published private(set) var protectsMonthlyMinimum: Bool
    @Published var isDirty: Bool = false
    @Published var validationErrors: [String] = []
    @Published var fieldErrors: [GoalValidationField: String] = [:]
    @Published var isSaving: Bool = false
    @Published var showingImpactPreview: Bool = false
    @Published var showingEmojiPicker: Bool = false
    
    // MARK: - Private Properties
    private let modelContext: ModelContext
    private let moneyLocale: Locale
    private let originalAmountDraft: String
    private let originalMonthlyMinimumProtection: Bool
    private let originalSnapshot: GoalSnapshot
    private let goalMutationService: GoalMutationServiceProtocol
    private var cancellables = Set<AnyCancellable>()
    
    // MARK: - Computed Properties
    var earliestSelectableDeadline: Date {
        min(originalSnapshot.deadline, Calendar.current.startOfDay(for: Date()))
    }

    var hasValidationErrors: Bool {
        !fieldErrors.isEmpty
    }
    
    var canSave: Bool {
        !hasValidationErrors && !isSaving
    }

    var canEnableMonthlyMinimumProtection: Bool {
        ProtectedMonthlyMinimumAvailability.canEnable(in: modelContext)
    }

    var firstInvalidField: GoalValidationField? {
        GoalValidationField.allCases.first { fieldErrors[$0] != nil }
    }
    
    var impactSummary: GoalImpact {
        goal.calculateImpact(from: originalSnapshot)
    }
    
    var hasSignificantChanges: Bool {
        impactSummary.significantChange
    }
    
    // MARK: - Initialization
    init(
        goal: Goal,
        modelContext: ModelContext,
        goalMutationService: GoalMutationServiceProtocol? = nil,
        locale: Locale = .current
    ) {
        self.goal = goal
        self.modelContext = modelContext
        self.moneyLocale = locale
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 16
        let initialAmount = formatter.string(from: NSNumber(value: goal.targetAmount)) ?? String(goal.targetAmount)
        self.originalAmountDraft = initialAmount
        self.targetAmountDraft = initialAmount
        self.selectedCurrency = goal.currency
        self.originalMonthlyMinimumProtection = goal.protectsMonthlyMinimum
        self.protectsMonthlyMinimum = goal.protectsMonthlyMinimum
        self.originalSnapshot = goal.createSnapshot()
        self.goalMutationService = goalMutationService
            ?? DIContainer.shared.makeGoalMutationService(modelContext: modelContext)
        
        currencyLockReason = lookupCurrencyLockReason()
        setupChangeDetection()
        validateImmediately()
    }
    
    // MARK: - Private Methods
    private func setupChangeDetection() {
        // Monitor goal changes to update dirty flag
        $goal
            .dropFirst() // Skip initial value
            .sink { [weak self] _ in
                self?.updateDirtyState()
                self?.validateWithDelay()
            }
            .store(in: &cancellables)
    }
    
    // Manual change detection trigger for SwiftData properties
    func triggerChangeDetection() {
        updateDirtyState()
        validateWithDelay()
    }
    
    private func updateDirtyState() {
        let wasDeep = isDirty
        isDirty = goal.hasChanges(from: originalSnapshot)
            || targetAmountDraft != originalAmountDraft
            || selectedCurrency != originalSnapshot.currency
            || protectsMonthlyMinimum != originalMonthlyMinimumProtection
        showingImpactPreview = isDirty && hasSignificantChanges
        
        if isDirty != wasDeep {
        }
    }
    
    private func validateWithDelay() {
        // Debounce validation to avoid constant validation during typing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.validate()
        }
    }
    
    private func validateImmediately() {
        validate()
    }
    
    // MARK: - Public Methods
    func setTargetAmountDraft(_ draft: String) {
        targetAmountDraft = draft
        updateAmountFromDraft()
        updateDirtyState()
        validate()
    }

    func selectCurrency(_ currency: String) {
        guard currencyLockReason == nil else { return }
        selectedCurrency = currency
        updateAmountFromDraft()
        updateDirtyState()
        validate()
    }

    func setProtectsMonthlyMinimum(_ enabled: Bool) {
        protectsMonthlyMinimum = enabled
        updateDirtyState()
    }

    private var parsedAmount: MoneyInputParseResult {
        MoneyInputParser.parse(rawText: targetAmountDraft, currency: selectedCurrency, locale: moneyLocale)
    }

    private func updateAmountFromDraft() {
        // Keep persisted precision if the user has not touched the original amount/currency.
        if targetAmountDraft == originalAmountDraft && selectedCurrency == originalSnapshot.currency {
            goal.targetAmount = originalSnapshot.targetAmount
        } else if let value = parsedAmount.amount?.doubleValue, value.isFinite, value > 0 {
            goal.targetAmount = value
        }
    }

    private func lookupCurrencyLockReason() -> String? {
        if !(goal.allocations ?? []).isEmpty || !goal.allocatedAssets.isEmpty || goal.currentTotal != 0 {
            return "Currency cannot change after savings have been allocated to this goal."
        }
        do {
            let goalID = goal.id
            let historicalID: UUID? = goalID
            var allocationHistory = FetchDescriptor<AllocationHistory>(predicate: #Predicate { $0.goalId == historicalID })
            allocationHistory.fetchLimit = 1
            if try !modelContext.fetch(allocationHistory).isEmpty {
                return "Currency cannot change because this goal has previous contribution or allocation history."
            }
            let legacyHistory = FetchDescriptor<AllocationHistory>(predicate: #Predicate { $0.goalId == nil })
            if try modelContext.fetch(legacyHistory).contains(where: { $0.goal?.id == goalID }) {
                return "Currency cannot change because this goal has previous contribution or allocation history."
            }
            let cashFlowHistory = try modelContext.fetch(FetchDescriptor<CashFlowRevisionRecord>())
            if try cashFlowHistory.contains(where: { try $0.decode().affectedGoalIDs.contains(goalID) }) {
                return "Currency cannot change because this goal has previous contribution or allocation history."
            }
            var plans = FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.goalId == goalID })
            plans.fetchLimit = 1
            if try !modelContext.fetch(plans).isEmpty {
                return "Currency cannot change after this goal has been included in a monthly plan."
            }
            let execution = try modelContext.fetch(FetchDescriptor<MonthlyExecutionRecord>())
            if execution.contains(where: { record in
                record.goalIds.contains(goalID)
                    || record.snapshot?.goalSnapshots.contains(where: { $0.goalId == goalID }) == true
                    || record.completedExecution?.goalSnapshots.contains(where: { $0.goalId == goalID }) == true
            }) {
                return "Currency cannot change after this goal has been included in tracking history."
            }
            return nil
        } catch {
            return "Currency cannot be changed right now because this goal’s history could not be checked."
        }
    }

    func validate() {
        var errors = goal.validationErrorsByField()
        // An existing goal naturally approaches or passes its deadline. Only a new date
        // must meet the date rule; editing another field must not silently reschedule it.
        if goal.deadline == originalSnapshot.deadline { errors.removeValue(forKey: .deadline) }
        if targetAmountDraft != originalAmountDraft || selectedCurrency != originalSnapshot.currency {
            let result = parsedAmount
            if let failure = result.failure, !targetAmountDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors[.targetAmount] = failure.message
            } else if let amount = result.amount?.doubleValue, amount.isFinite, amount > 0 {
                errors.removeValue(forKey: .targetAmount)
            } else {
                errors[.targetAmount] = "Target amount must be greater than zero"
            }
        }
        fieldErrors = errors
        validationErrors = GoalValidationField.allCases.compactMap { fieldErrors[$0] }
    }
    
    func save() async throws {
        guard !isSaving else {
            throw GoalEditError.cannotSave("Goal save is already in progress")
        }

        isSaving = true
        defer { isSaving = false }

        do {
            // Final validation
            validate()
            guard !hasValidationErrors else {
                throw GoalEditError.validationFailed(validationErrors)
            }

            if !isDirty {
                return
            }

            if protectsMonthlyMinimum, !goal.protectsMonthlyMinimum, !canEnableMonthlyMinimumProtection {
                throw GoalEditError.cannotSave("Monthly minimums are unavailable for this store.")
            }

            #if DEBUG
            if UITestFlags.consumeSimulatedGoalSaveFailureIfNeeded() {
                throw GoalEditError.cannotSave("Simulated UI test save failure")
            }
            #endif

            if goal.isReminderEnabled,
               originalSnapshot.reminderFrequency == nil || originalSnapshot.reminderTime == nil {
                _ = await NotificationManager.shared.requestPermission()
            }
            let previousCurrency = goal.currency
            if selectedCurrency != originalSnapshot.currency {
                currencyLockReason = lookupCurrencyLockReason()
                if let currencyLockReason {
                    selectedCurrency = originalSnapshot.currency
                    updateAmountFromDraft()
                    updateDirtyState()
                    validate()
                    throw GoalEditError.cannotSave(currencyLockReason)
                }
                goal.currency = selectedCurrency
            }
            let previousMonthlyMinimumProtection = goal.protectsMonthlyMinimum
            if protectsMonthlyMinimum != originalMonthlyMinimumProtection {
                goal.protectsMonthlyMinimum = protectsMonthlyMinimum
            }
            let monthlyMinimumChanged = goal.protectsMonthlyMinimum != previousMonthlyMinimumProtection
            do {
                try await goalMutationService.saveGoal(goal)
            } catch {
                goal.currency = previousCurrency
                if monthlyMinimumChanged {
                    goal.protectsMonthlyMinimum = previousMonthlyMinimumProtection
                }
                throw error
            }
            if monthlyMinimumChanged {
                NotificationCenter.default.post(
                    name: .monthlyPlanningGoalUpdated,
                    object: goal,
                    userInfo: ["goalIds": [goal.id]]
                )
            }

            // Verify data was saved by re-reading from context
            AppLog.info("✅ Goal '\(goal.name)' saved successfully", category: .goalEdit)

        } catch {
            AppLog.error("Failed to save goal: \(error)", category: .goalEdit)
            throw error
        }
    }
    
    func cancel() {
        // Revert all changes by copying values from snapshot
        goal.name = originalSnapshot.name
        goal.targetAmount = originalSnapshot.targetAmount
        targetAmountDraft = originalAmountDraft
        selectedCurrency = originalSnapshot.currency
        protectsMonthlyMinimum = originalMonthlyMinimumProtection
        goal.deadline = originalSnapshot.deadline
        goal.startDate = originalSnapshot.startDate
        goal.reminderFrequency = originalSnapshot.reminderFrequency
        goal.reminderTime = originalSnapshot.reminderTime
        goal.firstReminderDate = originalSnapshot.firstReminderDate
        goal.emoji = originalSnapshot.emoji
        goal.goalDescription = originalSnapshot.goalDescription
        goal.link = originalSnapshot.link
        
        // Reset state
        isDirty = false
        validate()
        showingImpactPreview = false
        
    }
    
    func resetToOriginal() {
        cancel() // Same behavior for now
    }
    
    // MARK: - URL Validation
    func isValidURL(_ urlString: String) -> Bool {
        guard !urlString.isEmpty else { return false }
        
        // Add https:// if no scheme is present
        var urlToValidate = urlString
        if !urlString.contains("://") {
            urlToValidate = "https://\(urlString)"
        }
        
        guard let url = URL(string: urlToValidate) else { return false }
        
        // Check if URL has valid scheme and host
        return url.scheme != nil && url.host != nil
    }
    
    // MARK: - Archive Operations
    func archiveGoal() async throws {
        guard !goal.isArchived else { return }
        
        isSaving = true
        defer { isSaving = false }
        
        do {
            #if DEBUG
            if UITestFlags.consumeSimulatedGoalArchiveFailureIfNeeded() {
                throw GoalEditError.archiveFailed("Simulated UI test archive failure")
            }
            #endif

            try await goalMutationService.archiveGoal(goal)
            
            AppLog.info("Goal '\(goal.name)' archived successfully", category: .goalEdit)
            
        } catch {
            AppLog.error("Failed to archive goal: \(error)", category: .goalEdit)
            throw GoalEditError.archiveFailed(error.localizedDescription)
        }
    }
    
    func restoreGoal() async throws {
        guard goal.isArchived else { return }
        
        isSaving = true
        defer { isSaving = false }
        
        do {
            try await goalMutationService.restoreGoal(goal)
            
            AppLog.info("Goal '\(goal.name)' restored successfully", category: .goalEdit)
            
        } catch {
            AppLog.error("Failed to restore goal: \(error)", category: .goalEdit)
            throw GoalEditError.restoreFailed(error.localizedDescription)
        }
    }
    
}

// MARK: - Goal Edit Errors
enum GoalEditError: LocalizedError {
    case cannotSave(String)
    case validationFailed([String])
    case archiveFailed(String)
    case restoreFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .cannotSave(let reason):
            return "Cannot save goal: \(reason)"
        case .validationFailed(let errors):
            return "Validation failed: \(errors.joined(separator: ", "))"
        case .archiveFailed(let reason):
            return "Failed to archive goal: \(reason)"
        case .restoreFailed(let reason):
            return "Failed to restore goal: \(reason)"
        }
    }
    
    var recoverySuggestion: String? {
        switch self {
        case .cannotSave:
            return "Please fix validation errors and try again"
        case .validationFailed:
            return "Correct the highlighted fields and try again"
        case .archiveFailed, .restoreFailed:
            return "Try again or contact support if the issue persists"
        }
    }
}
