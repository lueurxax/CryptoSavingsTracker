import SwiftUI

struct ProtectedDraftConflictReviewSheet: View {
    let review: ProtectedDraftConflictResolution.Review
    let onResolve: (UUID?, Int?, [UUID: UUID]) throws -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var selectedBudget: UUID?
    @State private var selectedPaymentDay: Int?
    @State private var selectedEdits: [UUID: UUID] = [:]
    @State private var errorMessage: String?

    init(
        review: ProtectedDraftConflictResolution.Review,
        onResolve: @escaping (UUID?, Int?, [UUID: UUID]) throws -> Void
    ) {
        self.review = review
        self.onResolve = onResolve
        _selectedPaymentDay = State(initialValue: review.suggestedPaymentDay(at: .now))
    }

    private var hasRequiredChoices: Bool {
        let validDay = selectedPaymentDay.map { review.paymentDays(at: .now)?.contains($0) == true } ?? false
        return (review.budgetChoices.count <= 1 || selectedBudget != nil)
            && (review.budgets.isEmpty || validDay)
            && review.goals.allSatisfy { $0.edits.count <= 1 || selectedEdits[$0.id] != nil }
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
                         ? "Keep the existing goal edits and use each goal’s current minimum setting with the selected payment schedule."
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
            Section("Monthly Budget") {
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
                paymentDayPicker
            }
        }
    }

    private var paymentDayPicker: some View {
        let now = Date()
        let dayFormat = Date.FormatStyle(
            calendar: PlanningMonthContract.storageCalendar,
            timeZone: PlanningMonthContract.storageTimeZone
        ).month(.abbreviated).day()
        return Picker("Payment day", selection: $selectedPaymentDay) {
            Text("Choose a day").tag(nil as Int?)
            if let days = review.paymentDays(at: now) {
                ForEach(days, id: \.self) { day in
                    if let date = try? PlanningMonthContract.nextPaymentDate(in: review.month, paymentDay: day, now: now) {
                        Text(date, format: dayFormat)
                            .tag(Optional(day))
                    }
                }
            }
        }
        .accessibilityIdentifier("protectedDraftPaymentDayPicker")
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
    }

    private var replaceDraftsButton: some View {
        Button(review.preservesExistingRows ? "Resolve Draft" : "Replace Drafts") {
            do {
                try onResolve(selectedBudget, selectedPaymentDay, selectedEdits)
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
