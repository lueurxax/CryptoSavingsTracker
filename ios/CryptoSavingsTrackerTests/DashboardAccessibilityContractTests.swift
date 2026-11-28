//
//  DashboardAccessibilityContractTests.swift
//  CryptoSavingsTrackerTests
//

import Foundation
import Testing
@testable import CryptoSavingsTracker

struct DashboardAccessibilityContractTests {
    @Test("Dashboard accessibility copy explains asset selection and transaction recovery")
    func dashboardAccessibilityCopy() {
        #expect(DashboardAccessibilityCopy.assetSelectionLabel(currency: "USD", address: nil) == "USD asset")
        #expect(
            DashboardAccessibilityCopy.assetSelectionLabel(currency: "BTC", address: "wallet")
                == "BTC asset, address wallet"
        )
        #expect(
            DashboardAccessibilityCopy.assetSelectionHint(currency: "BTC")
                == "Double tap to continue with the BTC asset."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryPrimaryActionHint(hasAssets: false)
                == "Double tap to add an asset for this goal before recording a transaction."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryPrimaryActionHint(hasAssets: true)
                == "Double tap to choose the asset you want to use before recording this transaction."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryDismissHint(hasAssets: false)
                == "Double tap to close this message and continue reviewing the dashboard until you are ready to add an asset."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryDismissHint(hasAssets: true)
                == "Double tap to close this message and continue reviewing the dashboard until you are ready to choose an asset."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryFooter(hasAssets: false)
                == "You can come back after linking an asset to this goal."
        )
        #expect(
            DashboardAccessibilityCopy.transactionRecoveryFooter(hasAssets: true)
                == "You can come back after linking the right asset."
        )
        #expect(
            DashboardAccessibilityCopy.assetPickerDismissHint
                == "Double tap to close asset selection and return to the dashboard."
        )
    }

    @Test("Dashboard forecasts and asset choices expose readable labels and recovery guidance")
    func dashboardViewContracts() throws {
        let root = repositoryRoot()
        let goalDashboardScreen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")
        let recoverySheet = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/DashboardTransactionRecoverySheet.swift")

        #expect(!goalDashboardScreen.contains(".lineLimit(1)"))
        #expect(goalDashboardScreen.contains(".accessibilityLabel(accessibilityStatusLabel(for: status))"))
        #expect(goalDashboardScreen.contains("On track: current pace can reach deadline"))
        #expect(goalDashboardScreen.contains("At risk: current pace may miss deadline"))
        #expect(goalDashboardScreen.contains("Off track: current pace will miss deadline"))
        #expect(goalDashboardScreen.contains("DashboardAccessibilityCopy.assetSelectionLabel"))
        #expect(goalDashboardScreen.contains("DashboardAccessibilityCopy.assetSelectionHint"))
        #expect(goalDashboardScreen.contains("DashboardAccessibilityCopy.assetPickerDismissHint"))
        #expect(goalDashboardScreen.contains("dashboard.asset_picker.dismiss"))
        #expect(recoverySheet.contains(".multilineTextAlignment(.center)"))
        #expect(recoverySheet.contains("DashboardAccessibilityCopy.transactionRecoveryPrimaryActionHint"))
        #expect(recoverySheet.contains("DashboardAccessibilityCopy.transactionRecoveryDismissHint"))
    }

    private func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func readSource(_ root: URL, _ relativePath: String) throws -> String {
        let fileURL = root.appendingPathComponent(relativePath)
        return try String(contentsOf: fileURL, encoding: .utf8)
    }
}
