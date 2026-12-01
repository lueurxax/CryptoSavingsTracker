import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct GoalDashboardActivityTests {
    @Test("Activity shows the latest five contributions and totals the whole month")
    func recentRowsAndMonthlyTotal() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let goal = TestDataFactory.createSampleGoal(currency: "USD")
        let asset = TestDataFactory.createSampleAsset(currency: "USD", goal: goal)
        let month = try #require(Calendar.current.dateInterval(of: .month, for: Date()))
        context.insert(goal)
        context.insert(asset)
        for amount in [4, 2, 6, 1, 5, 3] {
            context.insert(Transaction(
                amount: Double(amount),
                asset: asset,
                date: month.start.addingTimeInterval(TimeInterval(amount))
            ))
        }
        try context.saveWithRelationships()

        let viewModel = DashboardViewModel()
        await viewModel.loadData(for: goal, modelContext: context)
        let activity = GoalDashboardSceneAssembler().assemble(
            goal: goal,
            dashboardViewModel: viewModel,
            generatedAt: Date(),
            lastSuccessfulRefreshAt: viewModel.lastSuccessfulLoad
        ).contributionActivity

        #expect(activity.moduleState == .ready)
        #expect(activity.recentRows.map(\.amount) == [6, 5, 4, 3, 2])
        #expect(activity.monthContributionSum == 21)
    }
}
