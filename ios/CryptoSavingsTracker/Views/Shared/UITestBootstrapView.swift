//
//  UITestBootstrapView.swift
//  CryptoSavingsTracker
//
//  Ensures UITEST_RESET_DATA / UITEST_* seeding completes before showing UI,
//  preventing cross-test contamination and race conditions during app launch.
//

import SwiftUI
import SwiftData

#if DEBUG
struct UITestBootstrapView<Content: View>: View {
    @Environment(\.modelContext) private var modelContext
    private let content: () -> Content
    private let plan: AppBootstrapPlan.TestHarnessPlan

    @State private var isReady: Bool

    init(
        plan: AppBootstrapPlan.TestHarnessPlan,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.plan = plan
        self.content = content
        self._isReady = State(initialValue: !plan.blocksRootContent)
    }

    var body: some View {
        Group {
            if isReady {
                content()
            } else {
                ProgressView("Preparing test data…")
            }
        }
        .task {
            guard plan.blocksRootContent, !isReady else { return }

            if plan.shouldResetData {
                await CryptoSavingsTrackerApp.runUITestResetIfNeeded(context: modelContext)
            }

            if plan.shouldSeedGoals || plan.shouldSeedManyGoals {
                await CryptoSavingsTrackerApp.runUITestSeedIfNeeded(context: modelContext)
            }

            if UITestRevolutAllocationFixture.isEnabled {
                await UITestRevolutAllocationFixture.seed(context: modelContext)
            }

            if let familyShareScenario = UITestFlags.familyShareScenario {
                await DIContainer.shared.familyShareAcceptanceCoordinator.seedUITestScenario(familyShareScenario)
            }

            if let localBridgeScenario = UITestFlags.localBridgeScenario {
                LocalBridgeSyncController.shared.seedUITestScenario(localBridgeScenario)
            }

            isReady = true
        }
    }
}

@MainActor
enum UITestRevolutAllocationFixture {
    nonisolated static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("UITEST_SEED_REVOLUT_GBP_ALLOCATION")
    }

    private static var balance: RevolutCloudBalance?
    private static var failedBankRead = false
    private static var isReader: Bool {
        ProcessInfo.processInfo.arguments.contains("UITEST_REVOLUT_STALE_READER")
    }

    static func seed(context: ModelContext) async {
        let now = Date()
        let goal = Goal(name: "Holidays in UK", currency: "EUR", targetAmount: 500,
                        deadline: now.addingTimeInterval(30 * 86_400))
        let asset = Asset(currency: "GBP")
        asset.balanceSource = "revolut"
        context.insert(goal)
        context.insert(asset)
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 0))
        do {
            try context.save()
        } catch {
            AppLog.error("Could not seed the Revolut allocation UI test: \(error)", category: .ui)
            return
        }
        let isStale = isReader || ProcessInfo.processInfo.arguments.contains("UITEST_REVOLUT_STALE_WRITER")
        let observedAt = isStale ? now.addingTimeInterval(-40 * 60) : now
        failedBankRead = false
        balance = RevolutCloudBalance(assetID: asset.id, sourceID: UUID(), sourceLabel: "Test iPhone",
                                     generation: UUID(), currency: "GBP", minorUnits: 45_977, observedAt: observedAt,
                                     consentExpiresAt: now.addingTimeInterval(3600), fundingQualified: true,
                                     assignments: [:], changeTag: "initial")
        await RevolutAssetBalances.shared.reload(assetID: asset.id)
    }

    static func read(_ id: UUID) -> (RevolutCloudBalance?, Bool, Bool) {
        guard let balance, balance.assetID == id else { return (nil, false, false) }
        return (balance, !isReader, false)
    }

    static func refreshFromBank(_ id: UUID) -> String? {
        guard let current = balance, current.assetID == id else { return "The test source changed." }
        guard !isReader else {
            balance = nil
            return "A reader called the test bank."
        }
        if !failedBankRead {
            failedBankRead = true
            return "The test bank did not respond."
        }
        balance = RevolutCloudBalance(
            assetID: id, sourceID: current.sourceID, sourceLabel: current.sourceLabel,
            generation: current.generation, currency: current.currency, minorUnits: 31_977, observedAt: Date(),
            consentExpiresAt: current.consentExpiresAt, fundingQualified: true, assignments: current.assignments,
            changeTag: "refreshed"
        )
        return nil
    }

    static func commit(_ expected: RevolutCloudBalance, _ previous: [UUID: Int64], _ proposed: [UUID: Int64]) throws {
        guard !isReader, var current = balance, current == expected, current.assignments == previous else {
            throw RevolutCloudBalanceError.allocationsChanged
        }
        current.assignments = proposed.filter { $0.value != 0 }
        current.changeTag = UUID().uuidString
        balance = current
    }
}
#endif
