import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct GoalEditInputTests {
    private final class OwnerGuard: FamilyShareAccessChecking {
        func isSharedGoalID(_ goalID: UUID) -> Bool { false }
        func assertOwnerWritable(goalID: UUID) throws {}
        func assertOwnerWritable(goal: Goal) throws {}
        func assertOwnerWritable(asset: Asset) throws {}
        func assertOwnerWritable(transaction: Transaction) throws {}
        func assertOwnerWritable(plan: MonthlyPlan) throws {}
        func assertOwnerWritable(plans: [MonthlyPlan]) throws {}
        func assertOwnerWritable(goals: [Goal]) throws {}
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = PersistenceStackFactory.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @Test("Editor preserves amount characters and leaves an unchanged existing deadline alone")
    func localizedDraftAndExistingDeadline() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let goal = Goal(name: "Trip", currency: "GBP", targetAmount: 2400,
                        deadline: Date().addingTimeInterval(86_400))
        context.insert(goal)
        let editor = GoalEditViewModel(goal: goal, modelContext: context, locale: Locale(identifier: "de_DE"))

        #expect(editor.fieldErrors[.deadline] == nil)
        editor.setTargetAmountDraft("")
        #expect(editor.targetAmountDraft.isEmpty)
        #expect(editor.fieldErrors[.targetAmount] != nil)
        #expect(editor.isDirty)
        editor.setTargetAmountDraft("2")
        editor.setTargetAmountDraft("25")
        editor.setTargetAmountDraft("25,")
        #expect(editor.targetAmountDraft == "25,")
        editor.setTargetAmountDraft("25,50")
        #expect(editor.fieldErrors[.targetAmount] == nil)
        #expect(goal.targetAmount == 25.5)
        editor.setTargetAmountDraft("25,501")
        #expect(editor.fieldErrors[.targetAmount] != nil)
        editor.cancel()
        #expect(editor.targetAmountDraft == "2400")
        #expect(goal.targetAmount == 2400)
        #expect(!editor.isDirty)

        goal.deadline = Date().addingTimeInterval(2 * 86_400)
        editor.validate()
        #expect(editor.fieldErrors[.deadline] != nil)
    }

    @Test("Empty goal can change currency without conversion or mutation prior to save")
    func unfundedCurrencyChange() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let goal = Goal(name: "Trip", currency: "GBP", targetAmount: 2400,
                        deadline: Date().addingTimeInterval(86_400 * 30))
        context.insert(goal)
        try context.save()
        let service = GoalMutationService(modelContext: context, accessGuard: OwnerGuard())
        let editor = GoalEditViewModel(goal: goal, modelContext: context, goalMutationService: service,
                                       locale: Locale(identifier: "en_GB"))

        #expect(editor.currencyLockReason == nil)
        editor.selectCurrency("EUR")
        #expect(editor.selectedCurrency == "EUR")
        #expect(goal.currency == "GBP")
        #expect(goal.targetAmount == 2400)
        #expect(editor.isDirty)
        try await editor.save()

        let freshContext = ModelContext(container)
        let saved = try #require(freshContext.fetch(FetchDescriptor<Goal>()).first)
        #expect(saved.currency == "EUR")
        #expect(saved.targetAmount == 2400)
    }

    @Test("Editing the monthly minimum protects the goal only after saving")
    func protectedMinimumEditTakesEffectOnlyAfterSave() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let goal = Goal(name: "Trip", currency: "EUR", targetAmount: 2400,
                        deadline: Date().addingTimeInterval(86_400 * 30))
        context.insert(goal)
        try context.save()
        var failNextSave = true
        let service = GoalMutationService(
            modelContext: context,
            accessGuard: OwnerGuard(),
            saveChanges: {
                if failNextSave {
                    failNextSave = false
                    throw CocoaError(.fileWriteUnknown)
                }
                try context.save()
            }
        )
        let editor = GoalEditViewModel(goal: goal, modelContext: context, goalMutationService: service)

        #expect(!editor.protectsMonthlyMinimum)
        editor.setProtectsMonthlyMinimum(true)
        #expect(editor.isDirty)
        #expect(!goal.protectsMonthlyMinimum)
        editor.cancel()
        #expect(!editor.protectsMonthlyMinimum)
        #expect(!editor.isDirty)

        editor.setProtectsMonthlyMinimum(true)
        await #expect(throws: PersistenceMutationError.self) {
            try await editor.save()
        }
        #expect(editor.protectsMonthlyMinimum)
        #expect(!goal.protectsMonthlyMinimum)

        try await editor.save()

        let freshContext = ModelContext(container)
        let savedGoal = try #require(freshContext.fetch(FetchDescriptor<Goal>()).first)
        #expect(savedGoal.protectsMonthlyMinimum)

        let freshService = GoalMutationService(modelContext: freshContext, accessGuard: OwnerGuard())
        let reopenedEditor = GoalEditViewModel(goal: savedGoal, modelContext: freshContext,
                                               goalMutationService: freshService)
        #expect(reopenedEditor.protectsMonthlyMinimum)
        reopenedEditor.setProtectsMonthlyMinimum(false)
        try await reopenedEditor.save()

        let finalContext = ModelContext(container)
        let finalGoal = try #require(finalContext.fetch(FetchDescriptor<Goal>()).first)
        #expect(!finalGoal.protectsMonthlyMinimum)
    }

    @Test("A monthly plan locks currency while allowing amount edits")
    func plannedGoalCurrencyLock() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let goal = Goal(name: "Trip", currency: "GBP", targetAmount: 2400,
                        deadline: Date().addingTimeInterval(86_400 * 30))
        context.insert(goal)
        context.insert(MonthlyPlan(goalId: goal.id, monthLabel: "2026-11",
                                   requiredMonthly: 100, remainingAmount: 2400, monthsRemaining: 24,
                                   currency: "GBP", status: .attention, state: .draft))
        try context.save()
        let editor = GoalEditViewModel(goal: goal, modelContext: context, locale: Locale(identifier: "en_GB"))

        #expect(editor.currencyLockReason?.contains("monthly plan") == true)
        editor.selectCurrency("EUR")
        #expect(editor.selectedCurrency == "GBP")
        editor.setTargetAmountDraft("2500")
        #expect(goal.targetAmount == 2500)
        #expect(editor.canSave)
    }

    @Test("A goal with withdrawn contributions retains its currency lock")
    func withdrawnContributionHistoryStillLocksCurrency() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let goal = Goal(name: "Trip", currency: "GBP", targetAmount: 2400,
                        deadline: Date().addingTimeInterval(86_400 * 30))
        let asset = Asset(currency: "GBP")
        context.insert(goal)
        context.insert(asset)
        context.insert(AllocationHistory(asset: asset, goal: goal, amount: 0))
        try context.save()

        let editor = GoalEditViewModel(goal: goal, modelContext: context)
        #expect(goal.allocatedAssets.isEmpty)
        #expect(editor.currencyLockReason?.contains("allocation history") == true)
        editor.selectCurrency("EUR")
        #expect(editor.selectedCurrency == "GBP")
    }
}
