//
//  MonthlyPlan.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 09/08/2025.
//

import Foundation
import SwiftData

/// SwiftData model for persisting monthly planning calculations and user preferences
@Model
final class MonthlyPlan {
    
    // MARK: - Primary Properties
    var id: UUID = UUID()
    var goalId: UUID = UUID()
    var monthLabel: String = "" // "yyyy-MM" format (e.g., "2025-11")
    var requiredMonthly: Double = 0.0
    var remainingAmount: Double = 0.0
    var monthsRemaining: Int = 0
    var currency: String = ""
    var statusRawValue: String = RequirementStatus.onTrack.rawValue
    var lastCalculated: Date = Date()

    // MARK: - Lifecycle State
    var stateRawValue: String = "draft" // draft, executing, completed
    // MARK: - Relationships

    @Relationship(deleteRule: .nullify)
    var executionRecord: MonthlyExecutionRecord?

    // MARK: - User Preferences
    var flexStateRawValue: String = "flexible"
    var customAmount: Double? // User override amount
    var budgetSuggestedAmount: Double?
    var protectedMonthlyMinimum: Double?
    var protectedMonthContribution: Double?
    var isBudgetCalculatedZero: Bool = false
    var protectedPlanningContextData: Data?
    var isProtected: Bool = false // Protected from flex adjustments
    var isSkipped: Bool = false // Temporarily skip this month

    // MARK: - Metadata
    var createdDate: Date = Date()
    var lastModifiedDate: Date = Date()
    // Initial-schema-only strategy: no legacy migration flags needed.
    
    // MARK: - Computed Properties
    
    /// Requirement status enum wrapper
    var status: RequirementStatus {
        get {
            RequirementStatus(rawValue: statusRawValue) ?? .onTrack
        }
        set {
            statusRawValue = newValue.rawValue
            lastModifiedDate = Date()
        }
    }

    /// Lifecycle state enum wrapper
    var state: PlanState {
        get {
            PlanState(rawValue: stateRawValue) ?? .draft
        }
        set {
            stateRawValue = newValue.rawValue
            lastModifiedDate = Date()
        }
    }

    /// Flex state enum wrapper
    var flexState: FlexState {
        get {
            FlexState(rawValue: flexStateRawValue) ?? .flexible
        }
        set {
            flexStateRawValue = newValue.rawValue
            lastModifiedDate = Date()
        }
    }
    
    /// Effective amount considering user preferences
    var effectiveAmount: Double {
        if isSkipped {
            return protectedPlanningContextData == nil ? 0 : protectedMonthContribution ?? 0
        }
        return customAmount ?? budgetSuggestedAmount ?? requiredMonthly
    }
    
    /// Whether this plan needs recalculation
    var needsRecalculation: Bool {
        let maxAge: TimeInterval = 3600 // 1 hour
        return Date().timeIntervalSince(lastCalculated) > maxAge
    }
    
    /// Human-readable description of flex state
    var flexStateDescription: String {
        switch flexState {
        case .protected:
            return "Protected from adjustments"
        case .flexible:
            return "Can be adjusted"
        case .skipped:
            return "Skipped this month"
        }
    }
    
    // MARK: - Initialization

    init(
        goalId: UUID,
        monthLabel: String,
        requiredMonthly: Double,
        remainingAmount: Double,
        monthsRemaining: Int,
        currency: String,
        status: RequirementStatus = .onTrack,
        flexState: FlexState = .flexible,
        state: PlanState = .draft
    ) {
        self.id = UUID()
        self.goalId = goalId
        self.monthLabel = monthLabel
        self.requiredMonthly = requiredMonthly
        self.remainingAmount = remainingAmount
        self.monthsRemaining = monthsRemaining
        self.currency = currency
        self.statusRawValue = status.rawValue
        self.lastCalculated = Date()
        self.flexStateRawValue = flexState.rawValue
        self.stateRawValue = state.rawValue
        self.createdDate = Date()
        self.lastModifiedDate = Date()
    }
    
    // MARK: - Business Logic
    
    /// Update calculation results while preserving user preferences
    func updateCalculation(
        requiredMonthly: Double,
        remainingAmount: Double,
        monthsRemaining: Int,
        status: RequirementStatus
    ) {
        self.requiredMonthly = requiredMonthly
        self.remainingAmount = remainingAmount
        self.monthsRemaining = monthsRemaining
        self.status = status
        self.lastCalculated = Date()
        self.lastModifiedDate = Date()
    }
    
    /// Set custom amount override
    func setCustomAmount(_ amount: Double?) {
        self.customAmount = amount
        self.lastModifiedDate = Date()
    }
    
    /// Toggle protection status
    func toggleProtection() {
        self.isProtected.toggle()
        if isProtected {
            self.isSkipped = false
        }
        self.flexState = isProtected ? .protected : .flexible
        self.lastModifiedDate = Date()
    }
    
    /// Skip this month's payment
    func skipThisMonth(_ skip: Bool = true) {
        self.isSkipped = skip
        if skip {
            self.isProtected = false
        }
        self.flexState = skip ? .skipped : .flexible
        self.lastModifiedDate = Date()
    }
    
    /// Reset to default state
    func resetToDefaults() {
        self.customAmount = nil
        self.isProtected = false
        self.isSkipped = false
        self.flexState = .flexible
        self.lastModifiedDate = Date()
    }
    
    /// Apply flex adjustment percentage
    func applyFlexAdjustment(_ percentage: Double) {
        guard flexState == .flexible else { return }
        
        let adjustedAmount = requiredMonthly * percentage
        setCustomAmount(adjustedAmount)
    }
    
    /// Check if plan is valid and actionable
    var isActionable: Bool {
        return !isSkipped && remainingAmount > 0 && effectiveAmount > 0
    }
    
    /// Format effective amount for display
    func formattedEffectiveAmount() -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: effectiveAmount)) ?? 
               "\(currency) \(String(format: "%.2f", effectiveAmount))"
    }
}

// MARK: - Plan State Enum

extension MonthlyPlan {
    enum PlanState: String, Codable, CaseIterable, Sendable {
        case draft = "draft"           // Planning phase, editable
        case executing = "executing"   // Tracking contributions
        case completed = "completed"   // Month closed

        var displayName: String {
            switch self {
            case .draft: return "Draft"
            case .executing: return "In Progress"
            case .completed: return "Completed"
            }
        }

        var systemImageName: String {
            switch self {
            case .draft: return "doc.text"
            case .executing: return "chart.line.uptrend.xyaxis"
            case .completed: return "checkmark.circle.fill"
            }
        }
    }
}

// MARK: - Flex State Enum

extension MonthlyPlan {
    enum FlexState: String, Codable, CaseIterable, Sendable {
        case protected = "protected"   // Cannot be reduced in flex adjustments
        case flexible = "flexible"     // Can be adjusted up or down
        case skipped = "skipped"      // Temporarily excluded from payments

        var displayName: String {
            switch self {
            case .protected: return "Protected"
            case .flexible: return "Flexible"
            case .skipped: return "Skipped"
            }
        }

        var systemImageName: String {
            switch self {
            case .protected: return "lock.fill"
            case .flexible: return "slider.horizontal.3"
            case .skipped: return "forward.fill"
            }
        }

        var color: String {
            switch self {
            case .protected: return "systemBlue"
            case .flexible: return "systemGray"
            case .skipped: return "systemGray2"
            }
        }

        /// Whether this state allows amount modifications
        var allowsModification: Bool {
            switch self {
            case .protected: return false
            case .flexible: return true
            case .skipped: return false
            }
        }
    }
}

// MARK: - Validation

extension MonthlyPlan {

    var hasProtectedDraftData: Bool {
        protectedPlanningContextData != nil || protectedMonthlyMinimum != nil
            || protectedMonthContribution != nil || isBudgetCalculatedZero || budgetSuggestedAmount != nil
    }

    /// An ordinary budget persists its first payment in customAmount, including a zero
    /// for each goal funded later. A missing override has no such meaning.
    static func executionValidationError(
        for plans: [MonthlyPlan], protectedDraftValidated: Bool = false
    ) -> String? {
        guard let month = plans.first?.monthLabel, (try? PlanningMonthContract.startDate(for: month)) != nil,
              plans.allSatisfy({ $0.monthLabel == month && $0.stateRawValue == PlanState.draft.rawValue }),
              Set(plans.map(\.goalId)).count == plans.count else {
            return "Refresh the plan before starting. Each goal needs one draft for this month."
        }
        if !protectedDraftValidated && plans.contains(where: \.hasProtectedDraftData) {
            return "Review the protected budget before starting tracking."
        }
        let hasFundedOverride = plans.contains { !$0.isSkipped && ($0.customAmount ?? 0) > 0 }
        for plan in plans {
            guard !plan.currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  plan.monthsRemaining > 0, plan.remainingAmount.isFinite, plan.remainingAmount >= 0,
                  plan.requiredMonthly.isFinite, plan.requiredMonthly >= 0,
                  plan.effectiveAmount.isFinite, plan.effectiveAmount >= 0 else {
                return "Review the contribution amounts and recalculate the plan before starting."
            }
            guard !plan.isSkipped, plan.effectiveAmount == 0 else { continue }
            let calculatedZero = protectedDraftValidated
                ? plan.isBudgetCalculatedZero
                : plan.customAmount == 0 && hasFundedOverride
            guard calculatedZero else {
                return "Set a contribution, apply a budget or skip goals with no planned amount."
            }
        }
        return nil
    }
    
    /// Validate the monthly plan data
    func validate() -> [String] {
        var errors: [String] = []
        
        if requiredMonthly < 0 {
            errors.append("Required monthly amount cannot be negative")
        }
        
        if remainingAmount < 0 {
            errors.append("Remaining amount cannot be negative")
        }
        
        if monthsRemaining <= 0 {
            errors.append("Months remaining must be greater than zero")
        }
        
        if currency.isEmpty {
            errors.append("Currency is required")
        }
        
        if let custom = customAmount, custom < 0 {
            errors.append("Custom amount cannot be negative")
        }
        
        // Validate that custom amount isn't impossibly high
        if let custom = customAmount, custom > requiredMonthly * 10 {
            errors.append("Custom amount seems unreasonably high")
        }
        
        return errors
    }
    
    /// Check if the plan is internally consistent
    var isConsistent: Bool {
        validate().isEmpty
    }
}

// MARK: - Queries and Predicates

extension MonthlyPlan {
    
    /// Predicate for plans that need recalculation
    static var needsRecalculationPredicate: Predicate<MonthlyPlan> {
        let oneHourAgo = Date().addingTimeInterval(-3600)
        return #Predicate<MonthlyPlan> { plan in
            plan.lastCalculated < oneHourAgo
        }
    }
    
    /// Predicate for actionable plans (not skipped, has remaining amount)
    static var actionablePredicate: Predicate<MonthlyPlan> {
        #Predicate<MonthlyPlan> { plan in
            !plan.isSkipped && plan.remainingAmount > 0
        }
    }
    
    /// Predicate for plans by goal ID
    static func planForGoal(_ goalId: UUID) -> Predicate<MonthlyPlan> {
        #Predicate<MonthlyPlan> { plan in
            plan.goalId == goalId
        }
    }
    
    /// Predicate for flexible plans (can be adjusted)
    static var flexiblePredicate: Predicate<MonthlyPlan> {
        #Predicate<MonthlyPlan> { plan in
            plan.flexStateRawValue == "flexible"
        }
    }
    
    /// Predicate for protected plans
    static var protectedPredicate: Predicate<MonthlyPlan> {
        #Predicate<MonthlyPlan> { plan in
            plan.flexStateRawValue == "protected"
        }
    }
}

// MARK: - Convenience Extensions

extension MonthlyPlan {
    
    /// Create a monthly plan from calculation results
    static func fromCalculation(
        goalId: UUID,
        targetAmount: Double,
        currentTotal: Double,
        deadline: Date,
        currency: String,
        monthLabel: String? = nil,
        now: Date = Date(),
        paymentDay: Int = 1
    ) -> MonthlyPlan {
        let remaining = max(0, targetAmount - currentTotal)
        let label = monthLabel ?? PlanningMonthContract.storageLabel(for: now)
        let monthsLeft = (
            try? PlanningMonthContract.paymentPeriodsRemaining(
                in: label,
                paymentDay: paymentDay,
                deadline: deadline,
                now: now
            )
        ) ?? 1
        let required = remaining / Double(monthsLeft)

        let status: RequirementStatus
        if remaining <= 0 {
            status = .completed
        } else if required > 10000 {
            status = .critical
        } else if required > 5000 || monthsLeft <= 1 {
            status = .attention
        } else {
            status = .onTrack
        }

        return MonthlyPlan(
            goalId: goalId,
            monthLabel: label,
            requiredMonthly: required,
            remainingAmount: remaining,
            monthsRemaining: monthsLeft,
            currency: currency,
            status: status
        )
    }
}
