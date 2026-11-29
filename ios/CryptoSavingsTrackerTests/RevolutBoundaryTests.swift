#if REVOLUT_SANDBOX
import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutBoundaryTests {
    @Test func unpairedRepositoryBulkDeleteDoesNotMutateAnyGoal() async throws {
        let container = try ModelContainer(
            for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self, Transaction.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let travel = Goal(name: "Travel", currency: "GBP", targetAmount: 700, deadline: .distantFuture)
        let emergency = Goal(name: "Emergency", currency: "GBP", targetAmount: 500, deadline: .distantFuture)
        context.insert(travel)
        context.insert(emergency)
        try context.save()
        do {
            try await GoalRepository(modelContext: context).deleteGoals(withIds: [travel.id, emergency.id])
            Issue.record("Deletion requires authoritative admission before changing either goal.")
        } catch {}
        #expect(try context.fetchCount(FetchDescriptor<Goal>()) == 2)
    }
    @Test func markerSurvivesInvalidationsAndRequiresMatchingOwnerRevision() throws {
        let container = try ModelContainer(
            for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self, Transaction.self,
            RevolutEnrollmentMarker.self, CashFlowRevisionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let asset = Asset(currency: "GBP")
        let travel = Goal(name: "Travel", currency: "GBP", targetAmount: 900, deadline: .distantFuture)
        context.insert(asset)
        context.insert(travel)
        try context.save()
        try RevolutBoundary.beginActivation(asset: asset, goals: [travel])
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [travel], currency: "GBP", splitRevision: 2)
        try context.save()
        RevolutBoundary.updateProjection(
            assetID: asset.id, currency: "GBP", splitRevision: 2, snapshotRevision: 3, expiresAt: .distantFuture,
            balance: 45_000, free: 0, shortfall: 5_000, funded: [travel.id: 27_000], assignments: [travel.id: 30_000]
        )
        #expect(RevolutBoundary.share(for: travel) == 27_000)
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [travel], currency: "GBP", splitRevision: 3)
        try context.save()
        #expect(RevolutBoundary.share(for: travel) == nil)
        RevolutBoundary.invalidateProjection(assetID: asset.id)
        RevolutBoundary.endActivation(assetID: asset.id)
        let reopened = ModelContext(container)
        let retained = try #require(reopened.fetch(FetchDescriptor<Asset>()).first)
        #expect(retained.revolutEnrollmentCurrency == "GBP")
        #expect(retained.revolutSplitRevision == 3)
        #expect(throws: RevolutBoundary.Error.unsupported) {
            try RevolutBoundary.assertLocalMutationAllowed(assets: [retained], goals: [])
        }
    }
    @Test func blockedLifecycleAndMixedDeletionKeepEveryObjectAndAssignment() async throws {
        let container = try ModelContainer(
            for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self, Transaction.self,
            RevolutEnrollmentMarker.self, CashFlowRevisionRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let travel = Goal(name: "Travel", currency: "EUR", targetAmount: 800, deadline: .distantFuture)
        let other = Goal(name: "Ordinary", currency: "EUR", targetAmount: 100, deadline: .distantFuture)
        let asset = Asset(currency: "EUR")
        context.insert(asset); context.insert(travel); context.insert(other)
        context.insert(AssetAllocation(asset: asset, goal: travel, amount: 300))
        try context.save()
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [travel], currency: "EUR", splitRevision: 1)
        try context.save()
        let service = GoalLifecycleService(modelContext: context)
        do { try await service.finishGoal(travel); Issue.record("Finish was accepted") }
        catch { #expect(error as? RevolutBoundary.Error == .unsupported) }
        do { try await service.cancelGoal(travel); Issue.record("Cancel was accepted") }
        catch { #expect(error as? RevolutBoundary.Error == .unsupported) }
        do { try await GoalRepository(modelContext: context).deleteGoals(withIds: [other.id, travel.id]); Issue.record("Mixed delete committed") }
        catch { #expect(error as? RevolutBoundary.Error == .unsupported) }
        #expect(throws: RevolutBoundary.Error.unsupported) {
            try AllocationService(modelContext: context).setAllocation(for: asset, to: travel, amount: 0)
        }
        travel.markFinished()
        #expect(travel.lifecycleStatus == .active)
        #expect(travel.completionSnapshotData == nil)
        #expect(try context.fetchCount(FetchDescriptor<Goal>()) == 2)
        #expect(try context.fetch(FetchDescriptor<AssetAllocation>()).map(\.amount) == [300])
        #expect(try context.fetchCount(FetchDescriptor<AllocationHistory>()) == 0)
    }

    @Test func unknownVisibilityRemovesStagedFamilyChildrenAndBankDates() throws {
        let namespace = FamilyShareNamespaceID(ownerID: "owner", shareID: "share")
        let sample = FamilyShareTestSeeder.makeSeed(for: .inviteeActive, namespaceID: namespace)
        let original = try #require(sample.projectionPayload)
        #expect(!original.goals.isEmpty)
        let staged = RevolutBoundary.familyPayload(original)
        let decoded = try JSONDecoder().decode(FamilyShareProjectionPayload.self, from: JSONEncoder().encode(staged))
        #expect(decoded.goals.isEmpty)
        #expect(decoded.ownerSections.allSatisfy { $0.goalCount == 0 })
        #expect(decoded.rateSnapshotTimestamp == nil)
        #expect(decoded.lastReconciledAt == nil)
        #expect(decoded.contentHash == nil)
    }
}
#endif
