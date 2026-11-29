import Foundation
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutAssetLinkTests {
    @Test("Revolut balance setup is offered for a manual EUR asset")
    func onlyManualEURAssetsCanConnect() {
        #expect(RevolutAssetLink.supports(currency: "eur", isManuallyTracked: true))
        #expect(!RevolutAssetLink.supports(currency: "GBP", isManuallyTracked: true))
        #expect(!RevolutAssetLink.supports(currency: "EUR", isManuallyTracked: false))
    }

    @Test("Bank balance view preserves EUR cents, including zero and negative balances")
    func rawBalanceUsesExactCents() {
        #expect(RevolutAssetLink.displayAmount(minorUnits: 65_237) == Decimal(string: "652.37"))
        #expect(RevolutAssetLink.displayAmount(minorUnits: 0) == .zero)
        #expect(RevolutAssetLink.displayAmount(minorUnits: -125) == Decimal(string: "-1.25"))
    }
}
