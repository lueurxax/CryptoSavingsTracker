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

    @Test("A local link only owns the matching device and CloudKit generation")
    func checksSourceBeforePublishingBankBalance() throws {
        let assetID = UUID()
        let sourceID = UUID()
        let generation = UUID()
        let account = RevolutAccount(id: UUID(), identity: "primary", currency: "EUR", label: "EUR")
        let link = RevolutAssetLink(assetID: assetID, appID: UUID(), sessionID: UUID(), expiresAt: .distantFuture,
                                    account: account, cloudGeneration: generation)
        let current = RevolutCloudBalance(assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: generation,
                                          minorUnits: 0, observedAt: .now, consentExpiresAt: .distantFuture)
        #expect(link.owns(current, deviceID: sourceID))
        #expect(!link.owns(current, deviceID: UUID()))
        #expect(!link.owns(nil, deviceID: sourceID))

        let previous = RevolutCloudBalance(assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: UUID(),
                                           minorUnits: 0, observedAt: .now, consentExpiresAt: .distantFuture)
        #expect(!link.owns(previous, deviceID: sourceID))

        let persisted = try JSONSerialization.jsonObject(with: JSONEncoder().encode(link)) as! [String: Any]
        let legacy = persisted.filter { $0.key != "cloudGeneration" }
        let restored = try JSONDecoder().decode(RevolutAssetLink.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(restored.cloudGeneration == nil)
        #expect(!restored.owns(current, deviceID: sourceID))
    }
}
