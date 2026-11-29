import Foundation
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutLinkedAssetGuardTests {
    @Test func protectsOnlyTheLocallyLinkedAsset() throws {
        let linked = Asset(currency: "EUR")
        let other = Asset(currency: "EUR")
        #expect(throws: PersistenceMutationError.self) {
            try RevolutLinkedAssetGuard.requireDisconnected([other, linked], localConnection: { linked.id })
        }
        try RevolutLinkedAssetGuard.requireDisconnected([other], localConnection: { linked.id })
        try RevolutLinkedAssetGuard.requireDisconnected([linked], localConnection: { nil })
    }

    @Test func legacyIdentityChangeCannotOrphanTheBankConnection() {
        let changed = Asset(currency: "GBP")
        #expect(throws: PersistenceMutationError.self) {
            try RevolutLinkedAssetGuard.requireDisconnected([changed], localConnection: { changed.id })
        }
    }
}
