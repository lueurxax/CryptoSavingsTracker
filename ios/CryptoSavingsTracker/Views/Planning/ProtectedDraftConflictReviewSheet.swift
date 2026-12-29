import SwiftUI

struct ProtectedDraftConflictReviewSheet: View {
    let review: ProtectedDraftConflictResolution.Review
    let onResolve: (UUID?, Int?, [UUID: UUID]) throws -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var selectedBudget: UUID?
    @ObservedObject private var planningSettings = MonthlyPlanningSettings.shared
    @State private var selectedEdits: [UUID: UUID] = [:]
    @State private var errorMessage: String?

    private var hasRequiredChoices: Bool {
        (review.budgetChoices.count <= 1 || selectedBudget != nil)
            && (review.budgets.isEmpty || paymentDate != nil)
            && review.goals.allSatisfy { $0.edits.count <= 1 || selectedEdits[$0.id] != nil }
    }

    private var paymentDate: Date? {
        guard let day = planningSettings.configuredPaymentDay else { return nil }
        return review.paymentDate(for: day, at: .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                budgetSection

                let editedGoals = review.goals.filter { !$0.edits.isEmpty }
                if !editedGoals.isEmpty {
                    Section("Goal Edits") {
                        ForEach(editedGoals) { goal in
                            let title = goal.isActive ? goal.name : "\(goal.name) (inactive)"
                            if goal.edits.count == 1, let edit = goal.edits.first {
                                LabeledContent(title, value: editLabel(edit, currency: goal.currency))
                            } else {
                                Picker(title, selection: editSelection(for: goal.id)) {
                                    Text("Choose an edit").tag(nil as UUID?)
                                    ForEach(goal.edits) { edit in
                                        Text(editLabel(edit, currency: goal.currency)).tag(Optional(edit.id))
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    Text(review.preservesExistingRows
                         ? "Keep the existing goal edits and use each goal’s current minimum setting with the payment day from Settings."
                         : "Replace the conflicting drafts with one draft using your current goals and the edits above.")
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(DesignSystemColors.error(colorScheme))
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Review Drafts")
            #if os(macOS) || os(iOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                DesignSystemSheetActions(allowsDefaultAction: false) {
                    cancelButton
                } primary: {
                    replaceDraftsButton
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
                ToolbarItem(placement: .confirmationAction) {
                    replaceDraftsButton
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var budgetSection: some View {
        let choices = review.budgetChoices
        if let first = choices.first {
            Section {
                if choices.count == 1 {
                    LabeledContent("Budget to keep", value: budgetLabel(first))
                } else {
                    Picker("Budget to keep", selection: $selectedBudget) {
                        Text("Choose a budget").tag(nil as UUID?)
                        ForEach(choices) { budget in
                            Text(budgetLabel(budget)).tag(Optional(budget.id))
                        }
                    }
                }
                paymentDayRow
            } header: {
                Text("Monthly Budget")
            } footer: {
                if let day = planningSettings.configuredPaymentDay {
                    if let paymentDate {
                        if PlanningMonthContract.storageCalendar.component(.day, from: paymentDate) != day {
                            Text("This month’s payment is due today. Payments resume on day \(day) next month.")
                        }
                    } else {
                        Text("The payment date is unavailable. Check Settings and reopen the review.")
                    }
                } else {
                    Text("Set a payment day in Settings → Monthly Planning to resolve this draft.")
                }
            }
        }
    }

    private var paymentDayRow: some View {
        LabeledContent("First Payment") {
            if let paymentDate {
                Text(paymentDate, format: Date.FormatStyle(
                    calendar: PlanningMonthContract.storageCalendar,
                    timeZone: PlanningMonthContract.storageTimeZone
                ).month(.abbreviated).day().year())
            } else {
                Text(planningSettings.configuredPaymentDay == nil ? "Not set" : "Unavailable")
            }
        }
        .accessibilityIdentifier("protectedDraftPaymentDay")
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
    }

    private var replaceDraftsButton: some View {
        let displayedDay = planningSettings.configuredPaymentDay
        return Button(review.preservesExistingRows ? "Resolve Draft" : "Replace Drafts") {
            do {
                try onResolve(selectedBudget, displayedDay, selectedEdits)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .disabled(!hasRequiredChoices)
        .accessibilityIdentifier("replaceConflictingDrafts")
    }

    private func editSelection(for goalID: UUID) -> Binding<UUID?> {
        Binding(get: { selectedEdits[goalID] }, set: { selectedEdits[goalID] = $0 })
    }

    private func budgetLabel(_ budget: ProtectedDraftConflictResolution.Budget) -> String {
        budget.amount.map { formattedAmount($0, currency: budget.currency) }
            ?? "No budget limit (\(budget.currency))"
    }

    private func editLabel(_ edit: ProtectedDraftConflictResolution.Edit, currency: String) -> String {
        var labels: [String] = []
        if let amount = edit.customAmount { labels.append(formattedAmount(amount, currency: currency)) }
        if edit.isSkipped { labels.append("Skipped") }
        if edit.isProtectedFromFlex { labels.append("Protected from Flex") }
        return labels.joined(separator: " · ")
    }

    private func formattedAmount(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(0...MoneyQuantizer.minorUnits(for: currency))))
    }
}
